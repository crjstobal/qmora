import AppKit
import Foundation

/// Live state of one target: what QEMU is doing, its console, and what QNX reports.
@MainActor @Observable
final class TargetRuntime: ConsoleSink {
    enum State: Equatable {
        case off, building, booting, ready, stopping
        case failed(String)

        var title: String {
            switch self {
            case .off: "Off"
            case .building: "Building image"
            case .booting: "Booting"
            case .ready: "Running"
            case .stopping: "Stopping"
            case .failed: "Failed"
            }
        }

        var isRunning: Bool { self == .booting || self == .ready || self == .stopping }
        var isBusy: Bool { self == .building || isRunning }
    }

    struct Info: Equatable {
        var system = ""
        var processes = 0
        var threads = 0
        var cpus = 0
        var freeMB = 0
        var totalMB = 0
        var usedMB: Int { max(totalMB - freeMB, 0) }
    }

    var state: State = .off
    var bootedAt: Date?
    var bootSeconds: Double?
    var info: Info?
    var isRunningTest = false
    private(set) var console: [ConsoleLine] = []

    var qemuTask: Task<Void, Never>?
    var pollTask: Task<Void, Never>?

    func append(_ text: String, _ style: ConsoleLine.Style = .console) {
        let clean = text.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
        if batcher.add(clean, style) { ConsoleBatcher.scheduleFlush { [weak self] in self?.flushConsole() } }
    }

    @ObservationIgnored private var batcher = ConsoleBatcher()
    private func flushConsole() { batcher.flush(into: &console, limit: 3000) }

    func clearConsole() {
        batcher.discardPending()
        console.removeAll()
    }
}

/// All targets on this Mac. Lives for the whole app, so QEMU keeps running while the user is
/// in another section, and every QEMU it started is stopped when qMora quits.
@MainActor @Observable
final class TargetsModel {
    private(set) var targets: [TargetConfig] = []
    private var runtimes: [String: TargetRuntime] = [:]
    var selection: String?
    var message: String?

    static let firstPort = 2222

    init() {
        load()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: nil) { _ in
            TargetsModel.killAllQEMU()
            SDKContainer.stopInBackground()
        }
    }

    func runtime(_ target: TargetConfig) -> TargetRuntime {
        if let runtime = runtimes[target.id] { return runtime }
        let runtime = TargetRuntime()
        runtimes[target.id] = runtime
        return runtime
    }

    var sdkInstalled: Bool {
        FileManager.default.fileExists(atPath: Paths.sdp.appending(path: "qnxsdp-env.sh").path)
    }

    // MARK: Loading

    func load() {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: Paths.targets, includingPropertiesForKeys: nil)) ?? []
        var loaded: [TargetConfig] = []
        for folder in folders where folder.hasDirectoryPath {
            let file = folder.appending(path: "target.json")
            if let data = try? Data(contentsOf: file),
               let config = try? JSONDecoder().decode(TargetConfig.self, from: data) {
                loaded.append(config)
            } else if folder.lastPathComponent == "default",
                      fm.fileExists(atPath: folder.appending(path: "output/ifs.bin").path) {
                // The target Setup builds has no settings yet.
                let config = TargetConfig(id: "default", name: "Default", cpus: 2, memoryMB: 1024,
                                          sshPort: Self.firstPort)
                try? config.save()
                loaded.append(config)
            }
        }
        targets = loaded.sorted { $0.sshPort < $1.sshPort }
        for target in targets { Self.killStaleQEMU(target) }
        if selection == nil || !targets.contains(where: { $0.id == selection }) {
            selection = targets.first?.id
        }
    }

    // MARK: Creating and deleting

    func create(name: String, cpus: Int, memoryMB: Int) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let config = TargetConfig(id: uniqueID(for: trimmed), name: trimmed.isEmpty ? "QNX" : trimmed,
                                  cpus: cpus, memoryMB: memoryMB, sshPort: freePort())
        do { try config.save() } catch {
            message = "Could not create the target: \(error.localizedDescription)"
            return
        }
        targets.append(config)
        selection = config.id
        build(config)
    }

    /// Changes name, cores or memory. Cores and memory are QEMU settings: no rebuild needed.
    func update(_ target: TargetConfig, name: String, cpus: Int, memoryMB: Int) {
        guard let index = targets.firstIndex(where: { $0.id == target.id }) else { return }
        var config = targets[index]
        config.name = name.isEmpty ? config.name : name
        config.cpus = cpus
        config.memoryMB = memoryMB
        do {
            try config.save()
            targets[index] = config
        } catch {
            message = "Could not save the settings: \(error.localizedDescription)"
        }
    }

    func delete(_ target: TargetConfig) {
        let runtime = runtime(target)
        guard !runtime.state.isBusy else { return }
        try? FileManager.default.removeItem(at: target.folder)
        runtimes[target.id] = nil
        targets.removeAll { $0.id == target.id }
        if selection == target.id { selection = targets.first?.id }
    }

    private func uniqueID(for name: String) -> String {
        var base = name.lowercased()
            .replacing(/[^a-z0-9]+/, with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "qnx" }
        var id = base
        var n = 2
        while targets.contains(where: { $0.id == id })
                || FileManager.default.fileExists(atPath: Paths.targets.appending(path: id).path) {
            id = "\(base)-\(n)"
            n += 1
        }
        return id
    }

    /// The first SSH port no other target uses and nothing on this Mac listens on, with its
    /// status port free too.
    private func freePort() -> Int {
        var port = Self.firstPort
        while targets.contains(where: { $0.sshPort == port })
                || !Self.isPortFree(port) || !Self.isPortFree(8790 + port - Self.firstPort) { port += 1 }
        return port
    }

    /// Whether a TCP port can be listened on, here as QEMU would (127.0.0.1, or every interface).
    nonisolated static func isPortFree(_ port: Int, everywhere: Bool = false) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return true }
        defer { close(fd) }
        // A port in TIME_WAIT after the target's last run is free for QEMU too.
        var yes: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr.s_addr = everywhere ? INADDR_ANY : inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    // MARK: Building

    /// Builds (or rebuilds) the target's disk image with mkqnximage, with qMora's SSH key inside.
    func build(_ target: TargetConfig) {
        let runtime = runtime(target)
        guard !runtime.state.isBusy else { return }
        runtime.clearConsole()
        runtime.state = .building
        runtime.qemuTask = Task {
            do {
                try await ensureSSHKey(runtime)
                let output = Shell.quote(target.output.path)
                try await ContainerRunner.run(into: runtime, title: "Building a QNX 8.0 image for QEMU (aarch64le)", script: """
                    source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh
                    cd \(Shell.quote(target.folder.path))
                    rm -rf \(output)
                    # The folder also holds target.json, so mkqnximage needs --force.
                    mkqnximage --force --type=qemu --arch=aarch64le --hostname=\(target.id) \
                      --ssh-ident=\(Shell.quote(Paths.sshKey.path + ".pub"))
                    """)
                runtime.append("Image ready. Press Start to boot it.", .step)
                runtime.state = .off
            } catch {
                runtime.append(error.localizedDescription, .error)
                runtime.state = .failed("The image could not be built.")
            }
        }
    }

    // MARK: Running

    func start(_ target: TargetConfig) {
        let runtime = runtime(target)
        guard !runtime.state.isBusy else { return }
        guard let qemu = Paths.emulator else {
            runtime.state = .failed("QEMU is not installed. Install it in Setup.")
            return
        }
        guard target.hasImage else { build(target); return }
        // QEMU cannot forward a port another app holds, and then only says it exited.
        for (port, everywhere) in [(target.sshPort, false), (target.statusPort, TargetConfig.sharesWithPhone)]
        where !Self.isPortFree(port, everywhere: everywhere) {
            runtime.state = .failed("Port \(port) on this Mac is in use by another app (Vagrant and Docker often take 2222). Quit it, or create another target: it gets free ports.")
            return
        }
        runtime.clearConsole()
        runtime.info = nil
        runtime.bootSeconds = nil
        runtime.state = .booting
        let started = Date()
        runtime.bootedAt = started
        runtime.append("$ qemu-system-aarch64 \(target.qemuArguments.joined(separator: " "))", .step)
        runtime.qemuTask = Task {
            for await event in Shell.stream(qemu, target.qemuArguments, directory: target.folder) {
                switch event {
                case .line(let line):
                    runtime.append(line)
                    if runtime.state == .booting, line.contains("Startup complete") {
                        waitForSSH(target, started: started)
                    }
                case .exit(let status):
                    cleanUp(target)
                    if runtime.state == .stopping || status == 0 {
                        runtime.append("QNX stopped.", .step)
                        runtime.state = .off
                    } else {
                        runtime.state = .failed("QEMU exited with code \(status). See the console.")
                    }
                }
            }
            // Stopped before QEMU wrote its pid file: the stream was cancelled, no exit came.
            if runtime.state == .stopping {
                cleanUp(target)
                runtime.append("QNX stopped.", .step)
                runtime.state = .off
            }
        }
    }

    private func cleanUp(_ target: TargetConfig) {
        let runtime = runtime(target)
        runtime.pollTask?.cancel()
        PhoneLink.shared.targetStopped(target)
        runtime.info = nil
        try? FileManager.default.removeItem(at: target.pidFile)
        Task { await target.closeSharedConnection(for: "vitals") }
    }

    func stop(_ target: TargetConfig) {
        let runtime = runtime(target)
        guard runtime.state.isRunning else { return }
        runtime.state = .stopping
        if let pid = Self.pid(of: target) {
            kill(pid, SIGTERM)
        } else {
            // Still starting: cancelling stops QEMU; the task sets .off once it is gone.
            runtime.qemuTask?.cancel()
        }
    }

    /// QNX prints "Startup complete" a few seconds before sshd accepts connections. The target
    /// only counts as running (and usable by Projects) once SSH answers.
    private func waitForSSH(_ target: TargetConfig, started: Date) {
        let runtime = runtime(target)
        runtime.append("Waiting for SSH on port \(target.sshPort)…", .step)
        Task {
            for _ in 0..<60 {
                guard runtime.state == .booting else { return }
                if await Shell.run("/usr/bin/ssh", target.sshArguments("true")).succeeded {
                    runtime.bootSeconds = Date().timeIntervalSince(started)
                    runtime.state = .ready
                    runtime.append("Ready: SSH answers on port \(target.sshPort).", .step)
                    startPolling(target)
                    PhoneLink.shared.targetReady(target, runtime: runtime)
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
            if runtime.state == .booting { runtime.state = .failed("QNX booted but SSH does not answer.") }
        }
    }

    /// Asks QNX for its vital signs every few seconds while the target runs.
    private func startPolling(_ target: TargetConfig) {
        let runtime = runtime(target)
        runtime.pollTask?.cancel()
        runtime.pollTask = Task {
            // One connection kept open for the whole run, instead of a key exchange every 3 s.
            await target.openSharedConnection(for: "vitals")
            while !Task.isCancelled, runtime.state == .ready {
                let result = await Shell.run("/usr/bin/ssh", target.sshArguments("uname -a; pidin info", shared: true))
                if result.succeeded { runtime.info = Self.parseInfo(result.output) }
                try? await Task.sleep(for: .seconds(3))
            }
        }
    }

    nonisolated static func parseInfo(_ text: String) -> TargetRuntime.Info {
        var info = TargetRuntime.Info()
        info.system = text.split(separator: "\n").first.map(String.init) ?? ""
        if let m = text.firstMatch(of: /Processes:\s*(\d+),\s*Threads:\s*(\d+)/) {
            info.processes = Int(m.1) ?? 0
            info.threads = Int(m.2) ?? 0
        }
        if let m = text.firstMatch(of: /FreeMem:\s*(\d+)MB\/(\d+)MB/) {
            info.freeMB = Int(m.1) ?? 0
            info.totalMB = Int(m.2) ?? 0
        }
        info.cpus = text.matches(of: /Processor\d+:/).count
        return info
    }

    // MARK: Test program

    /// Compiles hello-qnx with qcc in the build container, copies it to the target and runs it.
    func runTestProgram(_ target: TargetConfig) {
        let runtime = runtime(target)
        guard runtime.state == .ready, !runtime.isRunningTest else { return }
        runtime.isRunningTest = true
        Task {
            defer { runtime.isRunningTest = false }
            do {
                try SampleProgram.write()
                try await ContainerRunner.run(into: runtime, title: "Compiling hello.c with qcc for aarch64le", script: """
                    source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
                    cd \(Shell.quote(SampleProgram.folder.path))
                    qcc -Vgcc_ntoaarch64le -Wall -O2 -o \(SampleProgram.name) hello.c
                    file \(SampleProgram.name)
                    """)
                runtime.append("$ copying \(SampleProgram.name) to \(target.name) and running it", .step)
                let remote = "cd && cat > \(SampleProgram.name) && chmod +x \(SampleProgram.name) && ./\(SampleProgram.name)"
                var status: Int32 = -1
                for await event in Shell.stream("/usr/bin/ssh", target.sshArguments(remote),
                                                input: SampleProgram.binary) {
                    switch event {
                    case .line(let line): runtime.append(line, .program)
                    case .exit(let code): status = code
                    }
                }
                if status != 0 { throw InstallError.commandFailed("Running the test program", status) }
                runtime.append("Test program finished on QNX.", .step)
            } catch {
                runtime.append(error.localizedDescription, .error)
            }
        }
    }

    // MARK: Terminal

    /// Opens Terminal.app with an SSH session on the target. A .command file needs no
    /// Automation permission, unlike scripting Terminal.
    func openTerminal(_ target: TargetConfig) {
        let folder = Paths.support.appending(path: "terminal", directoryHint: .isDirectory)
        let script = folder.appending(path: "\(target.id).command")
        let command = (["/usr/bin/ssh"] + target.sshArguments(interactive: true)).map(Shell.quote).joined(separator: " ")
        let text = "#!/bin/sh\nclear\necho 'qMora: connected to \(target.name) (QNX 8.0). Type exit to close.'\nexec \(command)\n"
        do {
            try Paths.ensure(folder)
            try Data(text.utf8).write(to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
            let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
            NSWorkspace.shared.open([script], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
        } catch {
            message = "Could not open Terminal: \(error.localizedDescription)"
        }
    }

    // MARK: Helpers

    private func ensureSSHKey(_ runtime: TargetRuntime) async throws {
        guard !FileManager.default.fileExists(atPath: Paths.sshKey.path) else { return }
        try Paths.ensure(Paths.ssh)
        runtime.append("$ creating qMora's SSH key", .step)
        let result = await Shell.run("/usr/bin/ssh-keygen",
                                     ["-q", "-t", "ed25519", "-N", "", "-C", "qmora", "-f", Paths.sshKey.path])
        if !result.succeeded { throw InstallError.commandFailed("Creating the SSH key", result.status) }
    }


    nonisolated static func pid(of target: TargetConfig) -> pid_t? {
        guard let text = try? String(contentsOf: target.pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              kill(pid, 0) == 0 else { return nil }
        return pid
    }

    /// A QEMU left behind by a crash of qMora holds the SSH port and the disk: stop it.
    /// Only a QEMU qMora started (tagged with `-name qmora-<id>`) whose qMora is gone (its parent
    /// is now launchd) counts as left behind. A QEMU another tool started on the same image, or
    /// one that a second copy of qMora is running, is left alone.
    nonisolated private static func killStaleQEMU(_ target: TargetConfig) {
        guard let pid = pid(of: target) else { return }
        guard let process = QEMUProcess(pid: pid), process.isTagged(target) else {
            // Someone else's QEMU: not ours to stop, and the pid file is not ours to delete.
            return
        }
        guard process.parent == 1 else { return }
        terminate(pid)
        try? FileManager.default.removeItem(at: target.pidFile)
    }

    /// On quit: stop the QEMUs this copy of qMora started, and nothing else.
    nonisolated private static func killAllQEMU() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Paths.targets,
                                                                    includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let target = TargetConfig(id: folder.lastPathComponent, name: "", cpus: 1, memoryMB: 512, sshPort: 0)
            guard let pid = pid(of: target), let process = QEMUProcess(pid: pid),
                  process.isTagged(target), process.parent == getpid() else { continue }
            terminate(pid)
            try? FileManager.default.removeItem(at: target.pidFile)
        }
    }

    /// SIGTERM, then wait for QEMU to let go of the disk image, or a new QEMU on it fails to start.
    nonisolated private static func terminate(_ pid: pid_t) {
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(3)
        while kill(pid, 0) == 0 && Date() < deadline { usleep(50_000) }
    }
}

/// What qMora needs to know about a running process before it stops it: its parent and its
/// command line (from the kernel, `sysctl KERN_PROCARGS2`).
struct QEMUProcess {
    let parent: pid_t
    let arguments: [String]

    init?(pid: pid_t) {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        parent = pid_t(info.pbi_ppid)

        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var length = 0
        guard sysctl(&mib, 3, nil, &length, nil, 0) == 0, length > 4 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        guard sysctl(&mib, 3, &buffer, &length, nil, 0) == 0 else { return nil }
        // argc, the executable path, padding NULs, then argc NUL-terminated arguments.
        let argc = Int(buffer.withUnsafeBytes { $0.load(as: Int32.self) })
        var index = 4
        while index < length && buffer[index] != 0 { index += 1 }
        while index < length && buffer[index] == 0 { index += 1 }
        var arguments: [String] = []
        while arguments.count < argc && index < length {
            let start = index
            while index < length && buffer[index] != 0 { index += 1 }
            arguments.append(String(decoding: buffer[start..<index], as: UTF8.self))
            index += 1
        }
        self.arguments = arguments
    }

    var isQEMU: Bool { arguments.first.map { URL(filePath: $0).lastPathComponent.hasPrefix("qemu") } ?? false }

    func isTagged(_ target: TargetConfig) -> Bool {
        guard isQEMU, let index = arguments.firstIndex(of: "-name"), index + 1 < arguments.count else { return false }
        return arguments[index + 1] == target.qemuTag
    }
}
