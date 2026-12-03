import AppKit
import Foundation

/// Live state of one target: what QEMU is doing, its console, and what QNX reports.
@MainActor @Observable
final class TargetRuntime {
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

    struct Line: Identifiable {
        enum Style { case console, step, program, error }
        let id: Int
        let text: String
        let style: Style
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
    private(set) var console: [Line] = []
    private var nextLineID = 0

    var qemuTask: Task<Void, Never>?
    var pollTask: Task<Void, Never>?

    func append(_ text: String, _ style: Line.Style = .console) {
        let clean = text.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
        console.append(Line(id: nextLineID, text: clean, style: style))
        nextLineID += 1
        if console.count > 3000 { console.removeFirst(console.count - 3000) }
    }

    func clearConsole() { console.removeAll() }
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

    func create(name: String, preset: TargetPreset) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let config = TargetConfig(id: uniqueID(for: trimmed), name: trimmed.isEmpty ? "QNX" : trimmed,
                                  cpus: preset.cpus, memoryMB: preset.memoryMB, sshPort: freePort())
        do { try config.save() } catch {
            message = "Could not create the target: \(error.localizedDescription)"
            return
        }
        targets.append(config)
        selection = config.id
        build(config)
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

    private func freePort() -> Int {
        var port = Self.firstPort
        while targets.contains(where: { $0.sshPort == port }) { port += 1 }
        return port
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
                try await runInContainer(runtime, title: "Building a QNX 8.0 image for QEMU (aarch64le)", script: """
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
        guard let qemu = Paths.qemu else {
            runtime.state = .failed("QEMU is not installed. Install it in Setup.")
            return
        }
        guard target.hasImage else { build(target); return }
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
                        runtime.bootSeconds = Date().timeIntervalSince(started)
                        runtime.state = .ready
                        startPolling(target)
                    }
                case .exit(let status):
                    runtime.pollTask?.cancel()
                    runtime.info = nil
                    try? FileManager.default.removeItem(at: target.pidFile)
                    if runtime.state == .stopping || status == 0 {
                        runtime.append("QNX stopped.", .step)
                        runtime.state = .off
                    } else {
                        runtime.state = .failed("QEMU exited with code \(status). See the console.")
                    }
                }
            }
        }
    }

    func stop(_ target: TargetConfig) {
        let runtime = runtime(target)
        guard runtime.state.isRunning else { return }
        runtime.state = .stopping
        if let pid = Self.pid(of: target) {
            kill(pid, SIGTERM)
        } else {
            runtime.qemuTask?.cancel()
            runtime.state = .off
        }
    }

    /// Asks QNX for its vital signs every few seconds while the target runs.
    private func startPolling(_ target: TargetConfig) {
        let runtime = runtime(target)
        runtime.pollTask?.cancel()
        runtime.pollTask = Task {
            while !Task.isCancelled, runtime.state == .ready {
                let result = await Shell.run("/usr/bin/ssh", target.sshArguments("uname -a; pidin info"))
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
                try await runInContainer(runtime, title: "Compiling hello.c with qcc for aarch64le", script: """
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

    /// Makes sure the build container runs, then runs `script` in it, streaming to the console.
    private func runInContainer(_ runtime: TargetRuntime, title: String, script: String) async throws {
        guard let container = Paths.container else { throw InstallError.missingTool("Apple container") }
        for command in SDKContainer.prepareCommands(container: container) {
            let result = await Shell.run(command.executable, command.arguments)
            if !result.succeeded {
                runtime.append(result.output, .error)
                throw InstallError.commandFailed(command.title, result.status)
            }
        }
        runtime.append("$ \(title)", .step)
        let command = SDKContainer.exec(title, container: container, script: script)
        var status: Int32 = -1
        for await event in Shell.stream(command.executable, command.arguments) {
            switch event {
            case .line(let line): runtime.append(line)
            case .exit(let code): status = code
            }
        }
        if status != 0 { throw InstallError.commandFailed(title, status) }
    }

    nonisolated static func pid(of target: TargetConfig) -> pid_t? {
        guard let text = try? String(contentsOf: target.pidFile, encoding: .utf8),
              let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              kill(pid, 0) == 0 else { return nil }
        return pid
    }

    /// A QEMU left behind by a crash of qMora holds the SSH port and the disk: stop it.
    nonisolated private static func killStaleQEMU(_ target: TargetConfig) {
        guard let pid = pid(of: target) else { return }
        var name = [CChar](repeating: 0, count: 1024)
        proc_name(pid, &name, UInt32(name.count))
        if String(cString: name).hasPrefix("qemu") { kill(pid, SIGTERM) }
        try? FileManager.default.removeItem(at: target.pidFile)
    }

    nonisolated private static func killAllQEMU() {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Paths.targets,
                                                                    includingPropertiesForKeys: nil)) ?? []
        for folder in folders {
            let config = TargetConfig(id: folder.lastPathComponent, name: "", cpus: 1, memoryMB: 512, sshPort: 0)
            killStaleQEMU(config)
        }
    }
}
