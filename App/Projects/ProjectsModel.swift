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
    private var nextLineID = 0
    var task: Task<Void, Never>?

    func append(_ text: String, _ style: ConsoleLine.Style) {
        console.append(ConsoleLine(id: nextLineID, text: text, style: style))
        nextLineID += 1
        if console.count > 3000 { console.removeFirst(console.count - 3000) }
    }

    func clearConsole() { console.removeAll() }
}

/// All projects in ~/Developer/qMora.
@MainActor @Observable
final class ProjectsModel {
    let templates = ProjectTemplate.all()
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

    func stop(_ project: Project) {
        runtime(project).task?.cancel()
    }

    private func compile(_ project: Project, into runtime: ProjectRuntime) async throws {
        try await ContainerRunner.run(into: runtime, title: "make   (qcc for QNX 8.0, aarch64le)", script: """
            source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
            cd \(Shell.quote(project.folder.path))
            make
            """)
    }

    private func waitUntilReady(_ target: TargetConfig, targets: TargetsModel, console: ProjectRuntime) async throws {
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

    private func upload(_ project: Project, to target: TargetConfig, console: ProjectRuntime) async throws {
        console.append("$ copying \(project.binaries.joined(separator: ", ")) and run.sh to \(target.name):~/\(project.remoteFolder)", .step)
        try await ContainerRunner.stream("/usr/bin/ssh", target.sshArguments("mkdir -p \(project.remoteFolder)"),
                                         title: "Creating the folder on the target", into: console)
        let files = project.binaries.map { project.buildFolder.appending(path: $0) } + [project.runScript]
        for file in files {
            let remote = "\(project.remoteFolder)/\(file.lastPathComponent)"
            try await ContainerRunner.stream("/usr/bin/ssh",
                                             target.sshArguments("cat > \(remote) && chmod +x \(remote)"),
                                             title: "Copying \(file.lastPathComponent)", input: file, into: console)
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

    func openTerminal(at project: Project) {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([project.folder], withApplicationAt: terminal,
                                configuration: NSWorkspace.OpenConfiguration())
    }
}
