import Foundation

/// qMora's own programs for the target (Agent/ in the app): the Real-time probe and the
/// Resilience demo. Built once with qcc in the container, then copied to ~/qmora/bin on a target.
@MainActor
enum AgentPrograms {
    static let all = ["qmora-rt", "qmora-load", "qmora-sensor", "qmora-reader", "qmora-guard", "qmora-status"]
    static var binaries: URL { Paths.agent.appending(path: "aarch64le", directoryHint: .isDirectory) }
    /// Where they live on the target (root's home is /data/home/root on QNX's QEMU images).
    static let remoteFolder = "qmora/bin"

    /// The build in progress, shared: a target becoming ready and a Lab page opening at once
    /// must not run two makes in the same folder.
    private static var inFlight: Task<Void, Error>?

    /// Copies the sources out of the app (the container only sees the home folder) and builds
    /// them when they changed or are missing.
    static func build(into sink: ConsoleSink) async throws {
        if let inFlight { return try await inFlight.value }
        let task = Task { try await buildNow(into: sink) }
        inFlight = task
        defer { inFlight = nil }
        try await task.value
    }

    private static func buildNow(into sink: ConsoleSink) async throws {
        let fm = FileManager.default
        guard let bundled = Bundle.main.resourceURL?.appending(path: "Agent", directoryHint: .isDirectory) else { return }
        let source = Paths.agent.appending(path: "src", directoryHint: .isDirectory)
        let built = all.allSatisfy { fm.fileExists(atPath: binaries.appending(path: $0).path) }
        let unchanged = fm.contentsEqual(atPath: bundled.path, andPath: source.path)
        if unchanged && built { return }
        try? fm.removeItem(at: source)
        try Paths.ensure(Paths.agent)
        try fm.copyItem(at: bundled, to: source)
        // New sources keep the app's file dates, which can be older than the old binaries:
        // rebuild everything then (-B), or make would keep running the previous version.
        try await ContainerRunner.run(into: sink, title: "make   (qMora's programs for QNX 8.0, aarch64le)", script: """
            source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
            cd \(Shell.quote(source.path))
            make \(unchanged ? "" : "-B ")BUILD=\(Shell.quote(binaries.path))
            """)
    }

    /// Copies files to ~/qmora/bin on the target: qMora's programs by name, or any local file.
    static func upload(_ files: [URL], to target: TargetConfig, into sink: ConsoleSink) async throws {
        try await ContainerRunner.stream("/usr/bin/ssh", target.sshArguments("mkdir -p \(remoteFolder)", shared: true),
                                         title: "Creating \(remoteFolder) on the target", into: sink)
        for file in files {
            let name = file.lastPathComponent
            try await ContainerRunner.stream("/usr/bin/ssh",
                                             target.sshArguments(Self.installCommand(name, in: remoteFolder), shared: true),
                                             title: "Copying \(name)", input: file, into: sink)
        }
    }

    static func installCommand(_ name: String, in folder: String) -> String { Shell.installCommand(name, in: folder) }

    static func files(_ names: [String]) -> [URL] { names.map { binaries.appending(path: $0) } }
}
