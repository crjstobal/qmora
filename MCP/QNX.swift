import AppKit
import Foundation

/// What qmora-mcp does on QNX: the same operations as the app, without its interface.
/// Targets are owned by the app (it runs QEMU and shows the console), so starting one goes
/// through qMora's URL scheme; everything else is done here directly.
enum QNX {
    // MARK: Targets

    static func targets() -> [TargetConfig] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Paths.targets, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: "target.json")) else { return nil }
            return try? JSONDecoder().decode(TargetConfig.self, from: data)
        }
        .sorted { $0.sshPort < $1.sshPort }
    }

    /// The named target, or the only one (the only running one, if `running`).
    static func target(_ id: String?, running: Bool) throws -> TargetConfig {
        let all = targets()
        if let id {
            guard let match = all.first(where: { $0.id == id || $0.name.caseInsensitiveCompare(id) == .orderedSame }) else {
                throw InstallError.needsManualStep("No target \"\(id)\". Targets: \(all.map(\.id).joined(separator: ", ")).")
            }
            return match
        }
        let candidates = running ? all.filter(isRunning) : all
        if candidates.count == 1 { return candidates[0] }
        if running && candidates.isEmpty {
            if all.count == 1 { throw InstallError.needsManualStep("\(all[0].name) is not running. Call start_target first.") }
            throw InstallError.needsManualStep("No target is running. Call start_target with one of: \(all.map(\.id).joined(separator: ", ")).")
        }
        if all.isEmpty { throw InstallError.needsManualStep("There are no targets yet. Create one in qMora > Targets.") }
        throw InstallError.needsManualStep("Say which target: \(candidates.map(\.id).joined(separator: ", ")).")
    }

    static func isRunning(_ target: TargetConfig) -> Bool {
        guard let text = try? String(contentsOf: target.pidFile, encoding: .utf8),
              let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0 else { return false }
        var name = [CChar](repeating: 0, count: 1024)
        proc_name(pid, &name, UInt32(name.count))
        return String(cString: name).hasPrefix("qemu")
    }

    static func sshReady(_ target: TargetConfig) async -> Bool {
        guard isRunning(target) else { return false }
        return (try? await run("/usr/bin/ssh", target.sshArguments("true", shared: true), timeout: .seconds(10)))?.succeeded ?? false
    }

    /// Asks qMora to boot the target (launching it in the background if needed) and waits for SSH.
    static func start(_ target: TargetConfig) async throws {
        guard target.hasImage else {
            throw InstallError.needsManualStep("\(target.name) has no QNX image yet. Build it in qMora > Targets.")
        }
        _ = await Shell.run("/usr/bin/open", ["-g", "qmora://start-target?id=\(target.id)"])
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            if await sshReady(target) { return }
            try await Task.sleep(for: .seconds(2))
        }
        throw InstallError.needsManualStep("\(target.name) did not finish booting in 3 minutes. Check its console in qMora > Targets.")
    }

    static func ssh(_ target: TargetConfig, _ command: String, timeout: Duration) async throws -> Shell.Result {
        try await run("/usr/bin/ssh", target.sshArguments(command, shared: true), timeout: timeout)
    }

    // MARK: Projects

    static func projects() -> [Project] {
        let folders = (try? FileManager.default.contentsOfDirectory(at: Paths.projects, includingPropertiesForKeys: nil)) ?? []
        return folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: Project.settingsName)),
                  var project = try? JSONDecoder().decode(Project.self, from: data) else { return nil }
            project.id = folder.lastPathComponent
            return project
        }
        .sorted { $0.id < $1.id }
    }

    static func project(_ id: String?) throws -> Project {
        let all = projects()
        if let id, let match = all.first(where: { $0.id == id || $0.name.caseInsensitiveCompare(id) == .orderedSame }) {
            return match
        }
        if id == nil, all.count == 1 { return all[0] }
        throw InstallError.needsManualStep("No project \"\(id ?? "")\". Projects: \(all.map(\.id).joined(separator: ", ")).")
    }

    static func createProject(name: String, template: ProjectTemplate) throws -> Project {
        let fm = FileManager.default
        var base = name.lowercased().replacing(/[^a-z0-9]+/, with: "-").trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "project" }
        var id = base, n = 2
        while fm.fileExists(atPath: Paths.projects.appending(path: id).path) { id = "\(base)-\(n)"; n += 1 }
        let project = Project(id: id, name: name, template: template.id, binaries: template.binaries,
                              targetID: targets().first?.id)
        try Paths.ensure(Paths.projects)
        try fm.copyItem(at: template.folder, to: project.folder)
        try? fm.removeItem(at: project.folder.appending(path: "template.json"))
        try Data("build/\n".utf8).write(to: project.folder.appending(path: ".gitignore"))
        try project.save()
        return project
    }

    static func build(_ project: Project) async throws -> Shell.Result {
        try await container("""
            source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
            cd \(Shell.quote(project.folder.path))
            \(project.buildScript ?? "make")
            """, timeout: .seconds(900))
    }

    static func upload(_ project: Project, to target: TargetConfig) async throws {
        _ = try await ssh(target, "mkdir -p \(project.remoteFolder)", timeout: .seconds(30))
        for (file, name) in project.uploadList + [(project.runScript, "run.sh")] {
            let remote = "\(project.remoteFolder)/\(name)"
            let result = try await run("/usr/bin/ssh", target.sshArguments("cat > \(remote) && chmod +x \(remote)", shared: true),
                                       input: file, timeout: .seconds(120))
            if !result.succeeded { throw InstallError.commandFailed("Copying \(name) to \(target.name)", result.status) }
        }
    }

    // MARK: Real-time probe

    /// Builds qmora-rt and qmora-load if needed (as the app's Real-time view does) and copies
    /// them to the target.
    static func deployProbe(to target: TargetConfig) async throws {
        let fm = FileManager.default
        let source = Paths.agent.appending(path: "src", directoryHint: .isDirectory)
        let binaries = Paths.agent.appending(path: "aarch64le", directoryHint: .isDirectory)
        if let bundled = Bundle.main.resourceURL?.appending(path: "Agent", directoryHint: .isDirectory),
           fm.fileExists(atPath: bundled.path) {
            let built = ["qmora-rt", "qmora-load"].allSatisfy { fm.fileExists(atPath: binaries.appending(path: $0).path) }
            if !fm.contentsEqual(atPath: bundled.path, andPath: source.path) || !built {
                try? fm.removeItem(at: source)
                try Paths.ensure(Paths.agent)
                try fm.copyItem(at: bundled, to: source)
                let result = try await container("""
                    source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
                    cd \(Shell.quote(source.path))
                    make BUILD=\(Shell.quote(binaries.path))
                    """, timeout: .seconds(600))
                if !result.succeeded { throw InstallError.needsManualStep("Building the probe failed:\n\(clip(result.output))") }
            }
        }
        _ = try await ssh(target, "mkdir -p qmora/bin", timeout: .seconds(30))
        for name in ["qmora-rt", "qmora-load"] {
            let result = try await run("/usr/bin/ssh", target.sshArguments("cat > qmora/bin/\(name) && chmod +x qmora/bin/\(name)", shared: true),
                                       input: binaries.appending(path: name), timeout: .seconds(60))
            if !result.succeeded { throw InstallError.commandFailed("Copying \(name)", result.status) }
        }
    }

    // MARK: Helpers

    /// Runs a script in qMora's Linux build container, starting it first if needed.
    static func container(_ script: String, timeout: Duration) async throws -> Shell.Result {
        guard let tool = Paths.container else { throw InstallError.missingTool("Apple container (install it in qMora > Setup)") }
        for command in SDKContainer.prepareCommands(container: tool) {
            let result = await Shell.run(command.executable, command.arguments)
            if !result.succeeded { throw InstallError.needsManualStep("\(command.title) failed:\n\(clip(result.output))") }
        }
        let command = SDKContainer.exec("build", container: tool, script: script)
        return try await run(command.executable, command.arguments, timeout: timeout)
    }

    /// Shell.run with a time limit; the process is stopped when it runs out.
    static func run(_ executable: String, _ arguments: [String], input: URL? = nil, timeout: Duration) async throws -> Shell.Result {
        try await withThrowingTaskGroup(of: Shell.Result?.self) { group in
            group.addTask { await Shell.run(executable, arguments, input: input) }
            group.addTask { try await Task.sleep(for: timeout); return nil }
            let first = try await group.next() ?? nil
            group.cancelAll()
            guard let result = first else { throw InstallError.needsManualStep("Timed out after \(timeout).") }
            return result
        }
    }

    /// Keeps the end of long output, where errors and results usually are.
    static func clip(_ text: String, limit: Int = 12_000) -> String {
        guard text.count > limit else { return text }
        return "[… \(text.count - limit) earlier characters omitted …]\n" + String(text.suffix(limit))
    }
}
