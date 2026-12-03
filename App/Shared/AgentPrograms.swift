import Foundation

/// qMora's own programs for the target (Agent/ in the app): the Real-time probe and the
/// Resilience demo. Built once with qcc in the container, then copied to ~/qmora/bin on a target.
@MainActor
enum AgentPrograms {
    static let all = ["qmora-rt", "qmora-load", "qmora-sensor", "qmora-reader", "qmora-guard", "qmora-status"]
    static var binaries: URL { Paths.agent.appending(path: "aarch64le", directoryHint: .isDirectory) }
    /// Where they live on the target (root's home is /data/home/root on QNX's QEMU images).
    static let remoteFolder = "qmora/bin"

    /// Copies the sources out of the app (the container only sees the home folder) and builds
    /// them when they changed or are missing.
    static func build(into sink: ConsoleSink) async throws {
        let fm = FileManager.default
        guard let bundled = Bundle.main.resourceURL?.appending(path: "Agent", directoryHint: .isDirectory) else { return }
        let source = Paths.agent.appending(path: "src", directoryHint: .isDirectory)
        let built = all.allSatisfy { fm.fileExists(atPath: binaries.appending(path: $0).path) }
        if fm.contentsEqual(atPath: bundled.path, andPath: source.path) && built { return }
        try? fm.removeItem(at: source)
        try Paths.ensure(Paths.agent)
        try fm.copyItem(at: bundled, to: source)
        try await ContainerRunner.run(into: sink, title: "make   (qMora's programs for QNX 8.0, aarch64le)", script: """
            source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
            cd \(Shell.quote(source.path))
            make BUILD=\(Shell.quote(binaries.path))
            """)
    }

    /// Copies files to ~/qmora/bin on the target: qMora's programs by name, or any local file.
    static func upload(_ files: [URL], to target: TargetConfig, into sink: ConsoleSink) async throws {
        try await ContainerRunner.stream("/usr/bin/ssh", target.sshArguments("mkdir -p \(remoteFolder)", shared: true),
                                         title: "Creating \(remoteFolder) on the target", into: sink)
        for file in files {
            let name = file.lastPathComponent
            try await ContainerRunner.stream("/usr/bin/ssh",
                                             target.sshArguments("cat > \(remoteFolder)/\(name) && chmod +x \(remoteFolder)/\(name)", shared: true),
                                             title: "Copying \(name)", input: file, into: sink)
        }
    }

    static func files(_ names: [String]) -> [URL] { names.map { binaries.appending(path: $0) } }
}
