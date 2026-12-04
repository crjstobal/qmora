import AppKit
import Foundation

/// What a project is doing, and its output.
@MainActor @Observable
final class ProjectRuntime: ConsoleSink {
    enum State: Equatable { case idle, building, running }

    var state: State = .idle
    /// Result of the last build or run, for the header badge.
    var lastResult: (succeeded: Bool, message: String)?
    private(set) var console: [ConsoleLine] = []
    var task: Task<Void, Never>?
    /// The target the project's programs were started on, so Stop can end them there too.
    var runningOn: TargetConfig?

    func append(_ text: String, _ style: ConsoleLine.Style) {
        if batcher.add(text, style) { ConsoleBatcher.scheduleFlush { [weak self] in self?.flushConsole() } }
    }

    @ObservationIgnored private var batcher = ConsoleBatcher()
    private func flushConsole() { batcher.flush(into: &console, limit: 3000) }

    func clearConsole() {
        batcher.discardPending()
        console.removeAll()
    }
}

/// All projects in ~/Developer/qMora.
@MainActor @Observable
final class ProjectsModel {
    let templates = ProjectTemplate.all()
    let catalog = SampleCatalog.load()
    /// Samples being downloaded, by catalog ID, with what is happening.
    private(set) var importing: [String: String] = [:]
    private(set) var projects: [Project] = []
    var selection: String?
    var message: String?
    private var runtimes: [String: ProjectRuntime] = [:]

    init() { load() }

    func runtime(_ project: Project) -> ProjectRuntime {
        if let runtime = runtimes[project.id] { return runtime }
        let runtime = ProjectRuntime()
        runtimes[project.id] = runtime
        return runtime
    }

    func template(for project: Project) -> ProjectTemplate? {
        templates.first { $0.id == project.template }
    }

    func load() {
        FileListCache.shared.invalidate()
        let folders = (try? FileManager.default.contentsOfDirectory(at: Paths.projects,
                                                                    includingPropertiesForKeys: nil)) ?? []
        projects = folders.compactMap { folder in
            guard let data = try? Data(contentsOf: folder.appending(path: Project.settingsName)),
                  var project = try? JSONDecoder().decode(Project.self, from: data) else { return nil }
            project.id = folder.lastPathComponent  // the folder may have been renamed in Finder
            return project
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        if selection == nil || !projects.contains(where: { $0.id == selection }) {
            selection = projects.first?.id
        }
    }

    // MARK: Creating

    func create(name: String, template: ProjectTemplate, targetID: String?) {
        let fm = FileManager.default
        let project = Project(id: uniqueID(for: name), name: name, template: template.id,
                              binaries: template.binaries, targetID: targetID)
        do {
            try Paths.ensure(Paths.projects)
            try fm.copyItem(at: template.folder, to: project.folder)
            try? fm.removeItem(at: project.folder.appending(path: "template.json"))
            try Data("build/\n".utf8).write(to: project.folder.appending(path: ".gitignore"))
            try project.save()
        } catch {
            message = "Could not create the project: \(error.localizedDescription)"
            return
        }
        projects.append(project)
        projects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        selection = project.id
    }

    // MARK: Importing samples

    func project(forSample sample: Sample) -> Project? {
        projects.first { $0.sample == sample.id }
    }

    /// Downloads a sample from its official repository into ~/Developer/qMora and adds it as
    /// a project, with qMora's recipe (build commands, files to copy, run script).
    func importSample(_ sample: Sample, targetID: String?) {
        guard importing[sample.id] == nil else { return }
        if let existing = project(forSample: sample) { selection = existing.id; return }
        importing[sample.id] = "Downloading from \(sample.hostName)…"
        Task {
            defer { importing[sample.id] = nil }
            let id = uniqueID(for: sample.id)
            let destination = Paths.projects.appending(path: id, directoryHint: .isDirectory)
            do {
                try Paths.ensure(Paths.projects)
                try await download(sample, to: destination)
                var project = Project(id: id, name: sample.title, template: "sample", binaries: [],
                                      targetID: targetID, sample: sample.id, sourceURL: sample.pageURL.absoluteString)
                if let recipe = sample.recipe {
                    project.buildScript = recipe.build
                    project.uploads = recipe.files
                    project.runInTerminal = recipe.terminal
                    if let run = recipe.run {
                        let folder = destination.appending(path: ".qmora", directoryHint: .isDirectory)
                        try Paths.ensure(folder)
                        let script = "#!/bin/sh\n# Written by qMora: runs \(sample.title) on the target.\ncd \"$(dirname \"$0\")\"\n\(run)\n"
                        try Data(script.utf8).write(to: folder.appending(path: "run.sh"))
                        project.runScriptPath = ".qmora/run.sh"
                    }
                }
                try project.save()
                projects.append(project)
                projects.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                selection = project.id
            } catch {
                try? FileManager.default.removeItem(at: destination)
                message = "Could not import \(sample.title): \(error.localizedDescription)"
            }
        }
    }

    /// The pinned commit's tarball; a git clone of the branch if that fails. Each with a time
    /// limit, so a stalled network ends in an error instead of "Downloading…" forever.
    private func download(_ sample: Sample, to destination: URL) async throws {
        let fm = FileManager.default
        do {
            try await downloadArchive(sample, to: destination)
            return
        } catch {
            try? fm.removeItem(at: destination)
            guard await Shell.run("/usr/bin/xcode-select", ["-p"]).succeeded else { throw error }
        }
        let clone = try await Self.withTimeout(.seconds(180)) {
            await Shell.run("/usr/bin/git", ["clone", "--depth", "1", "--branch", sample.source.branch,
                                             sample.pageURL.absoluteString + ".git", destination.path])
        }
        guard clone.succeeded else {
            try? fm.removeItem(at: destination)
            throw InstallError.needsManualStep("Could not download \(sample.title) from \(sample.hostName). Check your connection and try again.")
        }
        try? fm.removeItem(at: destination.appending(path: ".git"))
    }

    private func downloadArchive(_ sample: Sample, to destination: URL) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 180
        let (file, response) = try await URLSession(configuration: configuration).download(from: sample.archiveURL)
        defer { try? FileManager.default.removeItem(at: file) }
        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            throw InstallError.needsManualStep("\(sample.hostName) answered \(http.statusCode). Try again in a minute.")
        }
        try Paths.ensure(destination)
        let result = await Shell.run("/usr/bin/tar", ["-xzf", file.path, "-C", destination.path, "--strip-components", "1"])
        if !result.succeeded { throw InstallError.commandFailed("Unpacking \(sample.title)", result.status) }
    }

    /// Runs `work`, cancelling it (which stops its process) after `limit`.
    private static func withTimeout<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { await work() }
            group.addTask { try await Task.sleep(for: limit); return nil }
            let first = try await group.next() ?? nil
            group.cancelAll()
            guard let first else { throw InstallError.needsManualStep("The download took too long. Check your connection and try again.") }
            return first
        }
    }

    func setTarget(_ project: Project, to targetID: String) {
        guard let index = projects.firstIndex(where: { $0.id == project.id }) else { return }
        projects[index].targetID = targetID
        try? projects[index].save()
    }

    func moveToTrash(_ project: Project) {
        guard runtime(project).state == .idle else { return }
        NSWorkspace.shared.recycle([project.folder]) { _, error in
            Task { @MainActor in
                if let error { self.message = error.localizedDescription; return }
                self.runtimes[project.id] = nil
                self.projects.removeAll { $0.id == project.id }
                if self.selection == project.id { self.selection = self.projects.first?.id }
            }
        }
    }

    private func uniqueID(for name: String) -> String {
        var base = name.lowercased()
            .replacing(/[^a-z0-9]+/, with: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "project" }
        var id = base
        var n = 2
        while FileManager.default.fileExists(atPath: Paths.projects.appending(path: id).path) {
            id = "\(base)-\(n)"
            n += 1
        }
        return id
    }

    // MARK: Building and running

    func build(_ project: Project) {
        let runtime = runtime(project)
        guard runtime.state == .idle else { return }
        runtime.clearConsole()
        runtime.state = .building
        runtime.task = Task {
            defer { runtime.state = .idle }
            do {
                try await compile(project, into: runtime)
                runtime.lastResult = (true, "Built")
            } catch {
                report(error, in: runtime, failure: "Build failed")
            }
        }
    }

    /// Builds, starts the target if needed, copies the programs over and runs run.sh there.
    func buildAndRun(_ project: Project, targets: TargetsModel) {
        let runtime = runtime(project)
        guard runtime.state == .idle else { return }
        guard let target = targets.targets.first(where: { $0.id == project.targetID }) else {
            message = "Choose a target to run \(project.name) on."
            return
        }
        runtime.clearConsole()
        runtime.state = .building
        runtime.task = Task {
            defer { runtime.state = .idle }
            do {
                try await compile(project, into: runtime)
                runtime.state = .running
                try await waitUntilReady(target, targets: targets, console: runtime)
                try await upload(project, to: target, console: runtime)
                runtime.runningOn = target
                defer { runtime.runningOn = nil }
                if project.runInTerminal == true {
                    runtime.append("$ sh run.sh   (on \(target.name), in a Terminal window: it draws on the whole screen)", .step)
                    openTerminal(running: "cd \(project.remoteFolder) && sh run.sh", on: target, title: project.name)
                    runtime.lastResult = (true, "Running in Terminal")
                    return
                }
                runtime.append("$ sh run.sh   (on \(target.name))", .step)
                try await ContainerRunner.stream("/usr/bin/ssh",
                                                 target.sshArguments("cd \(project.remoteFolder) && sh run.sh"),
                                                 title: "run.sh on \(target.name)", into: runtime, style: .program)
                runtime.append("Finished on \(target.name).", .step)
                runtime.lastResult = (true, "Ran on \(target.name)")
            } catch {
                report(error, in: runtime, failure: "Run failed")
            }
        }
    }

    /// Stops the run here and on the target: closing ssh does not end the remote programs
    /// (nor what run.sh started in the background), and a busy program would block the next upload.
    func stop(_ project: Project) {
        let runtime = runtime(project)
        if let target = runtime.runningOn {
            let names = project.uploadList.map { Shell.quote(($0.remote as NSString).lastPathComponent) }
            Task.detached {
                _ = await Shell.run("/usr/bin/ssh", target.sshArguments(
                    "for p in \(names.joined(separator: " ")); do slay -f \"$p\"; done >/dev/null 2>&1; true"))
            }
        }
        runtime.task?.cancel()
    }

    /// Builds the project in the container. `debug` rebuilds a template project without
    /// optimisation, so every line and variable can be followed in the debugger.
    func compile(_ project: Project, into runtime: ConsoleSink, debug: Bool = false) async throws {
        // After a debug build the binaries look up to date to make: the next normal build must
        // rebuild them, or Run would keep the unoptimised ones.
        let debugMarker = Paths.support.appending(path: "debug-builds/\(project.id)")
        let afterDebug = FileManager.default.fileExists(atPath: debugMarker.path)
        let make = debug ? "make -B CFLAGS='-Wall -O0 -g'" : afterDebug ? "make -B" : "make"
        defer {
            if debug {
                try? Paths.ensure(debugMarker.deletingLastPathComponent())
                FileManager.default.createFile(atPath: debugMarker.path, contents: nil)
            }
        }
        try await ContainerRunner.run(into: runtime, title: project.buildScript == nil ? "\(make)   (qcc for QNX 8.0, aarch64le)"
                                    : "\(project.buildScript!.split(separator: "\n").first ?? "build")   (QNX 8.0, aarch64le)", script: """
            source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
            cd \(Shell.quote(project.folder.path))
            \(project.buildScript ?? make)
            """)
        if !debug { try? FileManager.default.removeItem(at: debugMarker) }
    }

    func waitUntilReady(_ target: TargetConfig, targets: TargetsModel, console: ConsoleSink) async throws {
        let state = targets.runtime(target).state
        if state == .ready { return }
        if !state.isRunning {
            console.append("$ starting target \(target.name)", .step)
            targets.start(target)
        } else {
            console.append("Waiting for \(target.name) to finish booting…", .step)
        }
        let deadline = Date().addingTimeInterval(180)
        while targets.runtime(target).state != .ready {
            try Task.checkCancellation()
            if case .failed(let reason) = targets.runtime(target).state { throw InstallError.needsManualStep(reason) }
            if Date() > deadline { throw InstallError.needsManualStep("\(target.name) did not finish booting.") }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    func upload(_ project: Project, to target: TargetConfig, console: ConsoleSink) async throws {
        let uploads = project.uploadList
        console.append("$ copying \(uploads.map(\.remote).joined(separator: ", ")) and run.sh to \(target.name):~/\(project.remoteFolder)", .step)
        try await ContainerRunner.stream("/usr/bin/ssh", target.sshArguments("mkdir -p \(project.remoteFolder)"),
                                         title: "Creating the folder on the target", into: console)
        for (file, name) in uploads + [(project.runScript, "run.sh")] {
            try await ContainerRunner.stream("/usr/bin/ssh",
                                             target.sshArguments(AgentPrograms.installCommand(name, in: project.remoteFolder)),
                                             title: "Copying \(name)", input: file, into: console)
        }
    }

    private func report(_ error: Error, in runtime: ProjectRuntime, failure: String) {
        if error is CancellationError {
            runtime.append("Stopped.", .step)
            runtime.lastResult = nil
        } else {
            runtime.append(error.localizedDescription, .error)
            runtime.lastResult = (false, failure)
        }
    }

    // MARK: Opening

    func open(_ project: Project, in editor: ExternalEditor) {
        NSWorkspace.shared.open([project.folder], withApplicationAt: editor.url,
                                configuration: NSWorkspace.OpenConfiguration())
    }

    /// Opens Terminal with an interactive SSH session on the target running `command`.
    func openTerminal(running command: String, on target: TargetConfig, title: String) {
        let folder = Paths.support.appending(path: "terminal", directoryHint: .isDirectory)
        let script = folder.appending(path: "run-\(target.id).command")
        let ssh = (["/usr/bin/ssh", "-t"] + target.sshArguments(command, interactive: true)).map(Shell.quote).joined(separator: " ")
        let text = "#!/bin/sh\nclear\necho \(Shell.quote("qMora: \(title) on \(target.name). Press Ctrl-C to stop."))\n\(ssh)\n"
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

    func openTerminal(at project: Project) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([project.folder], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}
