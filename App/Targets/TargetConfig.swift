import Foundation

/// One QNX 8.0 machine emulated by QEMU. Each target has its own folder under ~/.qmora/targets
/// holding its settings (target.json) and its own disk image, so several can run side by side.
struct TargetConfig: Codable, Identifiable, Hashable, Sendable {
    /// Folder name and QNX hostname: lowercase letters, digits and dashes.
    var id: String
    var name: String
    var cpus: Int
    var memoryMB: Int
    /// Port on 127.0.0.1 forwarded to the target's SSH server.
    var sshPort: Int

    /// Port on every network interface of the Mac forwarded to the target's status server
    /// (qmora-status, port 8790 inside QNX), which qMora for iPhone reads. 8790 for the first target.
    var statusPort: Int { 8790 + sshPort - 2222 }

    /// Preferences → "Let qMora for iPhone see running targets". Off until the user turns it on:
    /// the status server has no password, so it stays on 127.0.0.1 unless asked.
    static var sharesWithPhone: Bool { UserDefaults.standard.bool(forKey: "shareWithIPhone") }

    var folder: URL { Paths.targets.appending(path: id, directoryHint: .isDirectory) }
    var output: URL { folder.appending(path: "output", directoryHint: .isDirectory) }
    var settingsFile: URL { folder.appending(path: "target.json") }
    var pidFile: URL { folder.appending(path: "qemu.pid") }
    /// Opens the shared connection in the background for `user` (a Lab page), unless one is
    /// already up: a second `ssh -M` would not share, it would stay as a stray session. It closes
    /// itself after two idle minutes. Its output goes nowhere: a background ssh holding a pipe
    /// would keep readers waiting forever.
    func openSharedConnection(for user: String) async {
        SharedConnections.add(user, to: controlPath)
        let check = ["-o", "ControlPath=\(controlPath)", "-O", "check", "root@127.0.0.1"]
        if await Self.runQuietly("/usr/bin/ssh", check) == 0 { return }
        let arguments = ["-M", "-N", "-f", "-o", "ControlPersist=120", "-o", "ServerAliveInterval=5",
                         "-o", "ServerAliveCountMax=3"] + sshArguments().filter { $0 != "root@127.0.0.1" }
            .replacingConnectTimeout() + ["-o", "ControlPath=\(controlPath)", "root@127.0.0.1"]
        await Self.runQuietly("/usr/bin/ssh", arguments)
    }

    /// `user` is done with the shared connection. It closes when nobody else uses it: closing
    /// ends every session on it, such as the other Lab page's measurements.
    func closeSharedConnection(for user: String, after delay: Duration = .zero) async {
        guard SharedConnections.remove(user, from: controlPath) else { return }
        // Someone may have started using it again while we waited.
        if delay > .zero {
            try? await Task.sleep(for: delay)
            guard SharedConnections.isUnused(controlPath) else { return }
        }
        await Self.runQuietly("/usr/bin/ssh", ["-o", "ControlPath=\(controlPath)", "-O", "exit", "root@127.0.0.1"])
    }

    @discardableResult
    private static func runQuietly(_ executable: String, _ arguments: [String]) async -> Int32 {
        await withCheckedContinuation { (done: CheckedContinuation<Int32, Never>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { done.resume(returning: -1) }
        }
    }

    /// Socket of the shared SSH connection (kept short: Unix socket paths are limited).
    var controlPath: String { Paths.ssh.appending(path: "cm-\(sshPort)").path }
    var hasImage: Bool { FileManager.default.fileExists(atPath: output.appending(path: "ifs.bin").path) }

    var summary: String {
        let memory = memoryMB >= 1024 ? "\(memoryMB / 1024) GB" : "\(memoryMB) MB"
        return "\(cpus) CPU\(cpus == 1 ? "" : "s") · \(memory)"
    }

    func save() throws {
        try Paths.ensure(folder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: settingsFile)
    }

    /// How the target's CPU runs. With qMora's patched QEMU (Patches/) it is a virtual machine
    /// on Apple's Hypervisor.framework (hvf), near native speed. QEMU's own GICv3 is used
    /// (`kernel-irqchip=off`): QNX's interrupt mask callout waits on a redistributor register
    /// that Apple's in-kernel GIC never clears. Without the patched QEMU the CPU is emulated
    /// (TCG) with the GICv2 machine, which stock QEMU can run but with poor timer accuracy.
    static var machineArguments: [String] {
        Paths.usesHardwareAcceleration
            ? ["-accel", "hvf,kernel-irqchip=off", "-machine", "virt,gic-version=3", "-cpu", "host"]
            : ["-machine", "virt,gic-version=2", "-cpu", "cortex-a57"]
    }

    /// Shown next to the target's name.
    static var machineSummary: String {
        Paths.usesHardwareAcceleration ? "QEMU aarch64le (hardware-accelerated)" : "QEMU aarch64le (emulated)"
    }

    /// The name qMora gives this target's QEMU (`-name`), to tell its own QEMUs from others.
    var qemuTag: String { "qmora-\(id)" }

    /// QEMU command line.
    /// The disk is the raw image mkqnximage writes (`disk-qemu`), not its `.vmdk` wrapper:
    /// QEMU appends a line to that 512-byte descriptor on every boot until the line pointing
    /// at the data no longer fits, and the target stops booting after a few dozen starts.
    var qemuArguments: [String] {
        Self.machineArguments + [
            "-smp", "\(cpus)", "-m", "\(memoryMB)M",
            "-drive", "file=\(output.path)/disk-qemu,format=raw,if=none,id=drv0",
            "-device", "virtio-blk-device,drive=drv0",
            "-netdev", "user,id=net0,hostfwd=tcp:127.0.0.1:\(sshPort)-:22,hostfwd=tcp:\(Self.sharesWithPhone ? "" : "127.0.0.1"):\(statusPort)-:8790",
            "-device", "virtio-net-device,netdev=net0",
            "-object", "rng-random,filename=/dev/urandom,id=rng0",
            "-device", "virtio-rng-device,rng=rng0",
            "-kernel", "\(output.path)/ifs.bin",
            "-display", "none", "-serial", "stdio", "-monitor", "none",
            "-pidfile", pidFile.path,
            // Marks the process as qMora's: qMora only ever stops QEMUs that carry this tag.
            "-name", qemuTag,
        ]
    }

    /// Arguments for `/usr/bin/ssh` that run `command` as root on the target, with qMora's key.
    /// With `shared`, commands reuse the connection opened by `openSharedConnection()` if it
    /// exists (SSH multiplexing): no new key exchange per command, which matters when the
    /// target's CPUs are saturated on purpose and a fresh handshake would take seconds.
    /// Without that connection they simply connect as usual.
    func sshArguments(_ command: String? = nil, interactive: Bool = false, shared: Bool = false) -> [String] {
        var arguments = [
            "-i", Paths.sshKey.path, "-p", "\(sshPort)",
            "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=\(shared ? 15 : 5)",
        ]
        if shared {
            arguments += ["-o", "ControlMaster=no", "-o", "ControlPath=\(controlPath)"]
        }
        if !interactive { arguments += ["-o", "BatchMode=yes"] }
        arguments.append("root@127.0.0.1")
        if let command { arguments.append(command) }
        return arguments
    }
}

/// Who is using each shared SSH connection (by control socket).
private enum SharedConnections {
    nonisolated(unsafe) private static var users: [String: Set<String>] = [:]
    private static let lock = NSLock()

    static func add(_ user: String, to path: String) {
        _ = lock.withLock { users[path, default: []].insert(user) }
    }

    static func isUnused(_ path: String) -> Bool { lock.withLock { users[path]?.isEmpty ?? true } }

    /// Returns whether the connection is now unused.
    static func remove(_ user: String, from path: String) -> Bool {
        lock.withLock {
            guard users[path]?.remove(user) != nil else { return false }
            return users[path]?.isEmpty ?? true
        }
    }
}

/// Starting points for a new target.
enum TargetPreset: String, CaseIterable, Identifiable {
    case small, standard, multicore

    var id: String { rawValue }

    var title: String {
        switch self {
        case .small: "Small"
        case .standard: "Standard"
        case .multicore: "Multicore"
        }
    }

    var cpus: Int {
        switch self {
        case .small: 1
        case .standard: 2
        case .multicore: 4
        }
    }

    var memoryMB: Int {
        switch self {
        case .small: 512
        case .standard: 1024
        case .multicore: 2048
        }
    }

    var purpose: String {
        switch self {
        case .small: "A single core, like a small controller. Light on your Mac."
        case .standard: "Good for building and running most programs."
        case .multicore: "Four cores to explore threads, priorities and CPU affinity."
        }
    }
}

private extension Array where Element == String {
    /// The shared connection may take longer to open on a busy target.
    func replacingConnectTimeout() -> [String] {
        map { $0.hasPrefix("ConnectTimeout=") ? "ConnectTimeout=15" : $0 }
    }
}
