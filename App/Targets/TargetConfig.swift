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

    var folder: URL { Paths.targets.appending(path: id, directoryHint: .isDirectory) }
    var output: URL { folder.appending(path: "output", directoryHint: .isDirectory) }
    var settingsFile: URL { folder.appending(path: "target.json") }
    var pidFile: URL { folder.appending(path: "qemu.pid") }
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

    /// QEMU command line. Runs the aarch64 image under emulation (TCG): Apple's hardware
    /// acceleration (hvf) only offers a GICv3 interrupt controller, and QNX's QEMU startup
    /// stops on it, so for now we emulate the GICv2 machine the image expects.
    var qemuArguments: [String] {
        [
            "-machine", "virt,gic-version=2", "-cpu", "cortex-a57",
            "-smp", "\(cpus)", "-m", "\(memoryMB)M",
            "-drive", "file=\(output.path)/disk-qemu.vmdk,if=none,id=drv0",
            "-device", "virtio-blk-device,drive=drv0",
            "-netdev", "user,id=net0,hostfwd=tcp:127.0.0.1:\(sshPort)-:22",
            "-device", "virtio-net-device,netdev=net0",
            "-object", "rng-random,filename=/dev/urandom,id=rng0",
            "-device", "virtio-rng-device,rng=rng0",
            "-kernel", "\(output.path)/ifs.bin",
            "-display", "none", "-serial", "stdio", "-monitor", "none",
            "-pidfile", pidFile.path,
        ]
    }

    /// Arguments for `/usr/bin/ssh` that run `command` as root on the target, with qMora's key.
    func sshArguments(_ command: String? = nil, interactive: Bool = false) -> [String] {
        var arguments = [
            "-i", Paths.sshKey.path, "-p", "\(sshPort)",
            "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
            "-o", "LogLevel=ERROR", "-o", "ConnectTimeout=5",
        ]
        if !interactive { arguments += ["-o", "BatchMode=yes"] }
        arguments.append("root@127.0.0.1")
        if let command { arguments.append(command) }
        return arguments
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
