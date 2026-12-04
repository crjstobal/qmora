import SwiftUI

/// Projects: every project, its files, the code and Build & Run in one place, as in Xcode.
/// Left, the projects with their files; centre, the README or the open file; right, the QNX
/// calls in that file; below, the output of the last build and run.
struct ProjectsView: View {
    @Environment(ProjectsModel.self) private var model
    @Environment(TargetsModel.self) private var targets
    @Environment(DebugModel.self) private var debug
    @State private var isCreating = false
    @State private var isBrowsing = false
    @State private var confirmTrash: Project?
    @State private var expanded: Set<String> = []
    /// Unfolded folders, as "project id/relative path/".
    @State private var expandedFolders: Set<String> = []

    // The open file. nil shows the project's README.
    @State private var file: URL?
    @State private var text = ""
    @State private var savedText = ""
    @State private var jumpToLine: Int?
    @State private var saveError: String?
    @State private var showInspector = true
    @State private var showOutput = true
    @State private var showIssues = true
    /// Width of the area right of the sidebar; the QNX panel only shows when it fits.
    @State private var workspaceWidth: CGFloat = 1200
    /// clangd for the selected project.
    @State private var clangd: ClangdSession?
    @AppStorage("projectsOutputHeight") private var outputHeight = 170.0
    /// Read here so the editor redraws when the size changes in Settings.
    @AppStorage(Preferences.editorFontSizeKey) private var editorFontSize = 13.0

    private var project: Project? { model.projects.first { $0.id == model.selection } }
    private var isDirty: Bool { file != nil && text != savedText }
    /// Files outside the projects (QNX headers reached with Go to Definition) open read-only.
    private var isReadOnly: Bool { file.map { url in !model.projects.contains { $0.files.contains(url) } } ?? false }

    var body: some View {
        Group {
            if model.projects.isEmpty {
                ContentUnavailableView {
                    Label("No projects yet", systemImage: "hammer")
                } description: {
                    Text("Start from a template: each one is a small working QNX program that shows one idea, with a README that explains it.")
                } actions: {
                    Button("New Project") { isCreating = true }
                        .buttonStyle(.borderedProminent)
                    Button("Browse QNX Samples") { isBrowsing = true }
                }
            } else {
                HStack(spacing: 0) {
                    navigator.frame(width: 250)
                    Divider()
                    // The centre never asks for more width than it gets: a minimum that changes with
                    // its content (a long path, a row of buttons) makes AppKit's split view loop
                    // on its constraints and throw.
                    VStack(spacing: 0) {
                        content.frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                        if let project { outputPanel(project) }
                    }
                    .frame(minWidth: 320, maxWidth: .infinity)
                    .clipped()
                    // A plain column, not .inspector: SwiftUI's inspector, short of room, folds and
                    // unfolds in a loop with the editor (100% CPU, then an AppKit exception).
                    if inspectorShown {
                        Divider()
                        QNXInspector(uses: QNXUse.find(in: text)) { line in jumpToLine = line }
                            .frame(width: 280)
                            .background(.background.secondary)
                            .transition(.move(edge: .trailing))
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { workspaceWidth = $0 }
            }
        }
        .sectionTitle("Projects", help: .projects)
        .toolbar { if let project { projectToolbar(project) } }
        .onAppear {
            model.load()
            if let id = model.selection { expanded.insert(id) }
            startClangd()
        }
        .onDisappear {
            save()
            clangd?.stop()
            clangd = nil
        }
        .onChange(of: model.selection) { _, id in
            // A project chosen elsewhere (created, imported): show it, close a file from another one.
            if let id { expanded.insert(id) }
            if let file, project?.files.contains(file) != true, !isReadOnly { close(file) }
            startClangd()
        }
        .task { await debugLaunch() }
        // The debugger stopped somewhere: show that file and line.
        .onChange(of: debug.currentLocation.map { "\($0.file.path):\($0.line)" }) {
            guard let location = debug.currentLocation, debug.projectID == model.selection,
                  location.file.standardizedFileURL != file?.standardizedFileURL,
                  FileManager.default.fileExists(atPath: location.file.path) else { return }
            openLocation(location.file, line: location.line)
        }
        .sheet(isPresented: $isBrowsing) {
            GallerySheet { isBrowsing = false }
        }
        .sheet(isPresented: $isCreating) {
            NewProjectSheet(templates: model.templates, targets: targets.targets,
                            defaultTarget: targets.selection) { name, template, target in
                model.create(name: name, template: template, targetID: target)
                isCreating = false
            } onCancel: { isCreating = false }
        }
        .confirmationDialog("Move \(confirmTrash?.name ?? "") to the Trash?",
                            isPresented: Binding(get: { confirmTrash != nil }, set: { if !$0 { confirmTrash = nil } }),
                            presenting: confirmTrash) { project in
            Button("Move to Trash", role: .destructive) {
                if let file, project.files.contains(file) { close(file) }
                model.moveToTrash(project)
            }
        } message: { project in
            Text("Moves \(project.folder.path) to the Trash. You can put it back from there.")
        }
        .alert("qMora", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.message ?? "")
        }
        .alert("Could not save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") {}
        } message: {
            Text(saveError ?? "")
        }
    }

    // MARK: - Navigator

    private var navigator: some View {
        VStack(spacing: 0) {
            ColumnHeader(title: model.projects.count == 1 ? "1 project" : "\(model.projects.count) projects") {
                Button { isBrowsing = true } label: {
                    Label("QNX Samples", systemImage: "square.grid.2x2")
                }
                .help("Browse and import QNX's official sample apps")
                Button { isCreating = true } label: {
                    Image(systemName: "plus")
                }
                .help("New project from a template")
            }
            Divider()
            List(selection: navigation) {
                ForEach(model.projects) { project in
                    let isOpen = expanded.contains(project.id)
                    ProjectRow(project: project, template: model.template(for: project),
                               runtime: model.runtime(project), isExpanded: isOpen) {
                        withAnimation(.snappy(duration: 0.2)) {
                            if isOpen { expanded.remove(project.id) } else { expanded.insert(project.id) }
                        }
                    }
                    .tag(NavItem.project(project.id))
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.folder]) }
                        Divider()
                        Button("Move to Trash…", role: .destructive) { confirmTrash = project }
                    }
                    if isOpen {
                        FileRows(nodes: FileNode.tree(project.files, in: project), projectID: project.id,
                                 depth: 1, expanded: $expandedFolders)
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    /// The sidebar selection: a project (its README) or one of its files.
    private var navigation: Binding<NavItem?> {
        Binding {
            if let file { return .file(file) }
            return model.selection.map(NavItem.project)
        } set: { item in
            switch item {
            case .project(let id):
                guard save() else { return }
                if let file { close(file) }
                model.selection = id
                expanded.insert(id)
            case .file(let url):
                guard let owner = model.projects.first(where: { $0.files.contains(url) }) else { return }
                model.selection = owner.id
                open(url)
            case nil:
                break
            }
        }
    }

    // MARK: - Centre

    @ViewBuilder private var content: some View {
        if let project {
            if let file {
                VStack(spacing: 0) {
                    pathBar(project, file: file)
                    Divider()
                    CodeEditor(text: $text, file: file, jumpToLine: $jumpToLine, fontSize: editorFontSize,
                               isEditable: !isReadOnly, session: clangd, onOpenLocation: openLocation,
                               breakpoints: debug.breakpoints(in: file),
                               executionLine: debug.currentLocation.flatMap { $0.file.standardizedFileURL == file.standardizedFileURL ? $0.line : nil },
                               onToggleBreakpoint: { line in debug.toggleBreakpoint(file, line: line) })
                        // A new editor when clangd changes too: it is wired in when the editor is made.
                        .id([file.path, clangd.map { "\(ObjectIdentifier($0).hashValue)" } ?? ""])
                        .clipped()
                    if let clangd, !isReadOnly, !clangd.issues(for: file).isEmpty {
                        IssueList(issues: clangd.issues(for: file), isExpanded: $showIssues) { line in
                            jumpToLine = line
                        }
                    }
                }
            } else {
                ProjectOverview(project: project, template: model.template(for: project),
                                onOpen: { url in navigation.wrappedValue = .file(url) },
                                onTrash: { confirmTrash = project })
                    .id(project.id)
            }
        } else {
            ContentUnavailableView("Select a project", systemImage: "hammer")
        }
    }

    private func pathBar(_ project: Project, file: URL) -> some View {
        HStack(spacing: 6) {
            Button {
                navigation.wrappedValue = .project(project.id)
            } label: {
                Label(project.name, systemImage: model.template(for: project)?.symbol ?? "shippingbox")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Back to the project's README")
            let parts = displayPath(of: file, in: project)
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                Text(part).fontWeight(index == parts.count - 1 ? .semibold : .regular)
            }
            if isReadOnly {
                Label("Read-only", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.secondary.opacity(0.12), in: .capsule)
            }
            if isDirty {
                Text("Edited").font(.caption).foregroundStyle(.orange)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.orange.opacity(0.12), in: .capsule)
            }
            Spacer()
            if FileNode.isSource(file), !isReadOnly { ClangdStatus(session: clangd, issues: clangd?.issues(for: file) ?? []) }
            Button("Save", systemImage: "square.and.arrow.down") { save() }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .keyboardShortcut("s")
                .disabled(!isDirty)
                .help("Save (⌘S). Build and Run save first.")
            HelpButton(.code)
        }
        .font(.callout)
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 12)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 32, maxHeight: 32)
        .clipped()
    }

    // MARK: - Output

    private func outputPanel(_ project: Project) -> some View {
        let runtime = model.runtime(project)
        let debugging = debug.projectID == project.id && debug.state != .idle
        return VStack(spacing: 0) {
            if showOutput { ResizeHandle(height: $outputHeight) } else { Divider() }
            HStack(spacing: 6) {
                Button {
                    withAnimation(.snappy) { showOutput.toggle() }
                } label: {
                    Label(debugging ? "Debug" : "Output", systemImage: showOutput ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                if debugging {
                    DebugStatus(model: debug)
                } else if runtime.state != .idle {
                    ProgressView().controlSize(.mini)
                    Text(runtime.state == .building ? "Building…" : "Running…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if debugging, !debug.isActive {
                    Button("Close", systemImage: "xmark") { debug.dismiss() }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Back to the build output")
                } else if !debugging, let result = runtime.lastResult, runtime.state == .idle {
                    Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(result.succeeded ? .green : .red)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            if showOutput {
                if debugging {
                    DebugPanel(model: debug) { file, line in openLocation(file, line: line) }
                        .frame(height: max(outputHeight, 200))
                } else {
                    ConsoleView(lines: runtime.console, placeholder: "Build and Run show the compiler and your program's output here.")
                        .frame(height: outputHeight)
                }
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private func projectToolbar(_ project: Project) -> some ToolbarContent {
        let runtime = model.runtime(project)
        ToolbarItem(placement: .primaryAction) { targetPicker(project) }
        if debug.isActive && debug.projectID == project.id {
            ToolbarItemGroup(placement: .primaryAction) { debugControls }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if debug.isActive && debug.projectID == project.id {
                EmptyView()
            } else if runtime.state == .idle {
                Button("Build", systemImage: "hammer") {
                    if save() { model.build(project); showOutput = true }
                }
                .keyboardShortcut("b")
                .help("Build for QNX (⌘B)")
                Button("Run", systemImage: "play.fill") {
                    if save() { model.buildAndRun(project, targets: targets); showOutput = true }
                }
                .keyboardShortcut("r")
                .disabled(project.targetID == nil || !project.canRun)
                .help(project.canRun ? "Build, copy to the target and run (⌘R)"
                      : "This sample builds here; run it on the hardware it was made for (see its README)")
                debugButton(project)
            } else {
                Button("Stop", systemImage: "stop.fill") { model.stop(project) }
                    .keyboardShortcut(".")
                    .help("Stop (⌘.)")
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Menu {
                ForEach(ExternalEditor.installed) { editor in
                    Button(editor.name) { save(); model.open(project, in: editor) }
                }
                if !ExternalEditor.installed.isEmpty { Divider() }
                Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([file ?? project.folder]) }
                Button("Terminal") { model.openTerminal(at: project) }
            } label: {
                Label("Open in", systemImage: "arrow.up.forward.app")
            }
            .help("Open the project in another editor, Finder or Terminal")
        }
        ToolbarItem(placement: .primaryAction) {
            Button("QNX in this file", systemImage: "sidebar.right") { withAnimation(.snappy) { showInspector.toggle() } }
                .disabled(file.map(FileNode.isSource) != true)
                .help("Show or hide the QNX calls in this file")
        }
    }

    /// The programs of a project that can run under the debugger.
    private func programs(_ project: Project) -> [String] {
        let names = project.uploadList.map(\.remote).filter { !$0.contains(".") }
        return names.isEmpty ? project.binaries : names
    }

    @ViewBuilder private func debugButton(_ project: Project) -> some View {
        let programs = programs(project)
        let start = { (program: String) in
            guard save() else { return }
            showOutput = true
            debug.start(project, program: program, projects: model, targets: targets)
        }
        if programs.count > 1 {
            Menu {
                ForEach(programs, id: \.self) { program in Button(program) { start(program) } }
            } label: {
                Label("Debug", systemImage: "ladybug")
            } primaryAction: {
                start(programs[0])
            }
            .disabled(project.targetID == nil)
            .help("Debug \(programs[0]) on the target, stopping at your breakpoints (⌥⌘R). Pick another program from the menu.")
        } else if let program = programs.first {
            Button("Debug", systemImage: "ladybug") { start(program) }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(project.targetID == nil)
                .help("Debug \(program) on the target, stopping at your breakpoints (⌥⌘R)")
        }
    }

    @ViewBuilder private var debugControls: some View {
        switch debug.state {
        case .running:
            Button("Pause", systemImage: "pause.fill") { debug.pause() }
                .keyboardShortcut("y", modifiers: [.command, .control])
                .help("Pause the program where it is (⌃⌘Y)")
        default:
            Button("Continue", systemImage: "play.fill") { debug.resume() }
                .keyboardShortcut("y", modifiers: [.command, .control])
                .disabled(debug.state != .paused)
                .help("Continue to the next breakpoint (⌃⌘Y)")
        }
        Button("Step Over", systemImage: "arrow.turn.down.right") { debug.stepOver() }
            .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF6FunctionKey)!)), modifiers: [])
            .disabled(debug.state != .paused)
            .help("Run the current line, stepping over function calls (F6)")
        Button("Step Into", systemImage: "arrow.down.to.line") { debug.stepInto() }
            .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF7FunctionKey)!)), modifiers: [])
            .disabled(debug.state != .paused)
            .help("Step into the function called on this line (F7)")
        Button("Step Out", systemImage: "arrow.up.to.line") { debug.stepOut() }
            .keyboardShortcut(KeyEquivalent(Character(UnicodeScalar(NSF8FunctionKey)!)), modifiers: [])
            .disabled(debug.state != .paused)
            .help("Run until the current function returns (F8)")
        Button("Stop Debugging", systemImage: "stop.fill") { debug.stop() }
            .keyboardShortcut(".")
            .help("Stop the program and the debugger (⌘.)")
    }

    private func targetPicker(_ project: Project) -> some View {
        Menu {
            ForEach(targets.targets) { target in
                Button {
                    model.setTarget(project, to: target.id)
                } label: {
                    Text("\(target.name)  ·  \(targets.runtime(target).state.title)")
                }
            }
            if targets.targets.isEmpty {
                Text("Create a target in Targets first")
            }
        } label: {
            if let target = targets.targets.first(where: { $0.id == project.targetID }) {
                HStack(spacing: 6) {
                    StatusDot(state: targets.runtime(target).state)
                    Text(target.name)
                }
            } else {
                Text("Choose Target")
            }
        }
        .help("The QNX target this project runs on")
    }

    /// The QNX panel: asked for, a source file open, and room for it beside a usable editor.
    private var inspectorShown: Bool {
        showInspector && file.map(FileNode.isSource) == true && workspaceWidth >= 250 + 420 + 280
    }

    // MARK: - Opening and saving

    private func open(_ url: URL) {
        guard url != file, save() else { return }
        let contents = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        text = contents
        savedText = contents
        file = url
        // Unfold the project and the folders down to the file, so it shows as selected.
        if let owner = model.projects.first(where: { $0.files.contains(url) }) {
            expanded.insert(owner.id)
            var path = ""
            for part in owner.relativePath(url).split(separator: "/").dropLast() {
                path += part + "/"
                expandedFolders.insert(owner.id + "/" + path)
            }
        }
    }

    /// Go to Definition landed in another file: a file of a project, or a QNX header.
    private func openLocation(_ url: URL, line: Int) {
        let url = url.standardizedFileURL
        if let match = model.projects.lazy.flatMap(\.files).first(where: { $0.standardizedFileURL == url }) {
            navigation.wrappedValue = .file(match)
        } else {
            open(url)
        }
        // Set in the same update as the file: the new file's editor takes it when it appears.
        jumpToLine = line
    }

    /// The path shown above the editor: inside the project, or inside the QNX SDP.
    private func displayPath(of file: URL, in project: Project) -> [String] {
        let include = Paths.sdp.appending(path: "target/qnx/usr/include").standardizedFileURL.path + "/"
        let path = file.standardizedFileURL.path
        if path.hasPrefix(include) { return ["QNX SDP 8.0"] + path.dropFirst(include.count).split(separator: "/").map(String.init) }
        if project.files.contains(file) { return project.relativePath(file).split(separator: "/").map(String.init) }
        return [file.lastPathComponent]
    }

    private func startClangd() {
        guard let project else { return }
        if clangd?.projectID == project.id { return }
        clangd?.stop()
        clangd = ClangdSession(project: project)
    }

    private func close(_ url: URL) {
        guard file == url else { return }
        file = nil
        text = ""
        savedText = ""
    }

    /// Writes the open file if it changed. Returns false if that failed, so callers can stop.
    @discardableResult
    private func save() -> Bool {
        guard isDirty, let file else { return true }
        do {
            try text.write(to: file, atomically: true, encoding: .utf8)
            savedText = text
            return true
        } catch {
            saveError = error.localizedDescription
            return false
        }
    }

    /// `open qMora.app --args -qmoraArea projects -qmoraNewProject message-passing -qmoraRunProject YES`,
    /// `-qmoraCodeFile server.c` opens that file of the selected project.
    private func debugLaunch() async {
        #if DEBUG
        let defaults = UserDefaults.standard
        if let templateID = defaults.string(forKey: "qmoraNewProject"),
           let template = model.templates.first(where: { $0.id == templateID }) {
            if let existing = model.projects.first(where: { $0.template == templateID }) {
                model.selection = existing.id
            } else {
                model.create(name: template.title, template: template, targetID: targets.targets.first?.id)
            }
        }
        if defaults.bool(forKey: "qmoraGallery") { isBrowsing = true }
        if let sampleID = defaults.string(forKey: "qmoraImportSample"),
           let sample = model.catalog?.samples.first(where: { $0.id == sampleID }) {
            if let existing = model.project(forSample: sample) {
                model.selection = existing.id
            } else {
                model.importSample(sample, targetID: targets.targets.first?.id)
                while model.importing[sample.id] != nil { try? await Task.sleep(for: .milliseconds(300)) }
            }
        }
        if let name = defaults.string(forKey: "qmoraCodeFile"),
           let url = project?.files.first(where: { $0.lastPathComponent == name }) {
            open(url)
            // `-qmoraInjectLine "int x = nope;"`: shows a line after the includes, in memory
            // only (the file on disk is untouched unless you edit it), to check clangd's errors.
            if let line = defaults.string(forKey: "qmoraInjectLine") {
                var lines = text.components(separatedBy: "\n")
                let at = (lines.lastIndex { $0.hasPrefix("#include") } ?? 0) + 1
                lines.insert(line, at: at)
                text = lines.joined(separator: "\n")
                savedText = text
                file = nil
                try? await Task.sleep(for: .milliseconds(50))
                file = url
            }
        }
        // `-qmoraGoTo sys/neutrino.h:775`: what ⌘-click on a QNX call does.
        if let target = defaults.string(forKey: "qmoraGoTo"), let colon = target.lastIndex(of: ":"),
           let line = Int(target[target.index(after: colon)...]) {
            try? await Task.sleep(for: .seconds(1))
            openLocation(Paths.sdp.appending(path: "target/qnx/usr/include/" + target[..<colon]), line: line)
        }
        // `-qmoraBreakpoint server.c:23 -qmoraDebug server`: a breakpoint, then Debug.
        if let spec = defaults.string(forKey: "qmoraBreakpoint"), let colon = spec.lastIndex(of: ":"),
           let line = Int(spec[spec.index(after: colon)...]),
           let url = project?.files.first(where: { $0.lastPathComponent == String(spec[..<colon]) }),
           !debug.breakpoints(in: url).contains(line) {
            debug.toggleBreakpoint(url, line: line)
        }
        if let program = defaults.string(forKey: "qmoraDebug"), let project {
            showOutput = true
            debug.start(project, program: program, projects: model, targets: targets)
        }
        if defaults.bool(forKey: "qmoraRunProject"), let project {
            model.buildAndRun(project, targets: targets)
        }
        #endif
    }
}

/// clangd's state above the editor, and the problems it found in the file.
private struct ClangdStatus: View {
    let session: ClangdSession?
    let issues: [CodeIssue]

    var body: some View {
        let errors = issues.filter { $0.severity == .error }.count
        let warnings = issues.filter { $0.severity == .warning }.count
        HStack(spacing: 8) {
            switch session?.state {
            case .ready?:
                if errors > 0 { Label("\(errors)", systemImage: "xmark.octagon.fill").foregroundStyle(.red) }
                if warnings > 0 { Label("\(warnings)", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.yellow) }
                if errors == 0 && warnings == 0 {
                    Label("No issues", systemImage: "checkmark.circle").foregroundStyle(.secondary)
                }
            case .starting?:
                ProgressView().controlSize(.mini)
                Text("Starting clangd…").foregroundStyle(.secondary)
            case .unavailable(let reason)?, .failed(let reason)?:
                Label("No code intelligence", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
                    .help(reason)
            case nil:
                EmptyView()
            }
        }
        .font(.caption)
        .help("clangd checks the code against the QNX 8.0 headers as you type. ⌘-click a name to go to its definition; Esc or ⌃Space for completions.")
    }
}

/// The problems clangd found in the open file, under the editor. Click one to go there.
private struct IssueList: View {
    let issues: [CodeIssue]
    @Binding var isExpanded: Bool
    let onJump: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            Button {
                withAnimation(.snappy) { isExpanded.toggle() }
            } label: {
                Label(issues.count == 1 ? "1 issue" : "\(issues.count) issues",
                      systemImage: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            if isExpanded {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(issues) { issue in
                            Button { onJump(issue.line + 1) } label: { row(issue) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: min(CGFloat(issues.count) * 24 + 4, 120))
            }
        }
        .background(.background.secondary)
    }

    private func row(_ issue: CodeIssue) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: issue.severity == .error ? "xmark.octagon.fill"
                  : issue.severity == .warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(issue.severity == .error ? .red : issue.severity == .warning ? .yellow : .blue)
            Text("\(issue.line + 1)")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 30, alignment: .trailing)
            Text(issue.message)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .contentShape(.rect)
        .help(issue.message)
    }
}

private enum NavItem: Hashable {
    case project(String)
    case file(URL)
}

/// A disclosure arrow centred on its row, which DisclosureGroup can't do for two-line rows.
private struct Chevron: View {
    let isExpanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.right")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 14, height: 22)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// A project's folders and files in the navigator, drawn flat with indentation. Files are
/// selectable; clicking a folder folds it.
private struct FileRows: View {
    let nodes: [FileNode]
    let projectID: String
    let depth: Int
    @Binding var expanded: Set<String>

    private static let indent: CGFloat = 16

    var body: some View {
        ForEach(nodes) { node in
            if let children = node.children {
                let key = projectID + "/" + node.id
                let isOpen = expanded.contains(key)
                let toggle = {
                    withAnimation(.snappy(duration: 0.2)) {
                        if isOpen { expanded.remove(key) } else { expanded.insert(key) }
                    }
                }
                HStack(spacing: 4) {
                    Chevron(isExpanded: isOpen, action: toggle)
                    Label(node.name, systemImage: "folder")
                    Spacer(minLength: 0)
                }
                .padding(.leading, CGFloat(depth) * Self.indent)
                .contentShape(.rect)
                .onTapGesture(perform: toggle)
                if isOpen {
                    FileRows(nodes: children, projectID: projectID, depth: depth + 1, expanded: $expanded)
                }
            } else if let url = node.url {
                HStack(spacing: 4) {
                    Color.clear.frame(width: 14, height: 1)
                    Label(node.name, systemImage: FileNode.symbol(for: url))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .padding(.leading, CGFloat(depth) * Self.indent)
                .help(node.id)
                .tag(NavItem.file(url))
            }
        }
    }
}

// MARK: - Row

private struct ProjectRow: View {
    let project: Project
    let template: ProjectTemplate?
    let runtime: ProjectRuntime
    let isExpanded: Bool
    let onToggle: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Chevron(isExpanded: isExpanded, action: onToggle)
            HStack(spacing: 10) {
                Image(systemName: template?.symbol ?? (project.isSample ? "shippingbox" : "doc.text"))
                    .font(.title3)
                    .foregroundStyle(project.isSample ? Color.orange : Color.accentColor)
                    .frame(width: 24)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(.headline).lineLimit(2)
                    Text(runtime.state == .idle ? (template?.title ?? (project.isSample ? "QNX sample" : project.template))
                         : runtime.state == .building ? "Building…" : "Running…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

// MARK: - Overview

/// What the centre shows when no file is open: the project, where it lives, where to start,
/// and its README.
private struct ProjectOverview: View {
    let project: Project
    let template: ProjectTemplate?
    let onOpen: (URL) -> Void
    let onTrash: () -> Void

    /// The files worth opening first: the C sources at the top of the project.
    private var startFiles: [URL] {
        let sources = project.files.filter { FileNode.isSource($0) && !$0.lastPathComponent.hasSuffix(".h") }
        let top = sources.filter { !project.relativePath($0).contains("/") }
        return Array((top.isEmpty ? sources : top).prefix(4))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                if !startFiles.isEmpty {
                    ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        Text("Start with").foregroundStyle(.secondary)
                        ForEach(startFiles, id: \.self) { url in
                            Button {
                                onOpen(url)
                            } label: {
                                Label(project.relativePath(url), systemImage: FileNode.symbol(for: url))
                                    .font(.callout.monospaced())
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                    }
                    .scrollIndicators(.never)
                }
                Divider()
                MarkdownText(url: project.readme)
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
            .frame(maxWidth: 860, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.never)
        .edgeFade(top: false)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(project.name).font(.largeTitle.bold())
                if project.isSample {
                    Label("QNX sample", systemImage: "shippingbox")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Color.orange.opacity(0.14), in: .capsule)
                        .foregroundStyle(.orange)
                    if let source = project.sourceURL, let url = URL(string: source) {
                        Link(destination: url) {
                            Label(url.host?.contains("github") == true ? "GitHub" : "GitLab", systemImage: "arrow.up.right.square")
                        }
                        .font(.callout)
                        .help(source)
                    }
                } else if let template {
                    Label(template.concept, systemImage: template.symbol)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.12), in: .capsule)
                        .foregroundStyle(Color.accentColor)
                }
                Spacer()
                Menu {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.folder]) }
                    Divider()
                    Button("Move to Trash…", role: .destructive, action: onTrash)
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            Button {
                NSWorkspace.shared.activateFileViewerSelecting([project.folder])
            } label: {
                Text(verbatim: project.folder.path.replacingOccurrences(of: Paths.home.path, with: "~"))
                    .font(.callout.monospaced())
            }
            .buttonStyle(.link)
            .foregroundStyle(.secondary)
        }
    }
}

/// Renders the subset of Markdown the templates use: headings, lists, code blocks, paragraphs.
struct MarkdownText: View {
    let url: URL

    private enum Block: Hashable {
        case heading(Int, String), paragraph(String), bullet(String), code(String)
    }

    private var blocks: [Block] {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var blocks: [Block] = []
        var paragraph: [String] = []
        var code: [String]?
        func flush() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: " "))) }
            paragraph = []
        }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") {
                if let lines = code { blocks.append(.code(lines.joined(separator: "\n"))); code = nil }
                else { flush(); code = [] }
                continue
            }
            if code != nil { code!.append(raw); continue }
            if line.isEmpty { flush(); continue }
            if let match = line.firstMatch(of: /^(#{1,3})\s+(.*)$/) {
                flush(); blocks.append(.heading(match.1.count, String(match.2)))
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                flush(); blocks.append(.bullet(String(line.dropFirst(2))))
            } else if raw.hasPrefix("  "), case .bullet(let previous)? = blocks.last, paragraph.isEmpty {
                blocks[blocks.count - 1] = .bullet(previous + " " + line)
            } else {
                paragraph.append(line)
            }
        }
        flush()
        return blocks
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                switch block {
                case .heading(let level, let text):
                    Text(inline(text))
                        .font(level == 1 ? .title2.bold() : .headline)
                        .padding(.top, level == 1 ? 0 : 6)
                case .paragraph(let text):
                    Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                case .bullet(let text):
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("•").foregroundStyle(.secondary)
                        Text(inline(text)).fixedSize(horizontal: false, vertical: true)
                    }
                case .code(let text):
                    Text(verbatim: text)
                        .font(.callout.monospaced())
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(.background.secondary, in: .rect(cornerRadius: 8))
                }
            }
        }
        .textSelection(.enabled)
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text)) ?? AttributedString(text)
    }
}

// MARK: - New project

private struct NewProjectSheet: View {
    let templates: [ProjectTemplate]
    let targets: [TargetConfig]
    let onCreate: (String, ProjectTemplate, String?) -> Void
    let onCancel: () -> Void

    @State private var template: ProjectTemplate?
    @State private var name = ""
    @State private var targetID: String?

    init(templates: [ProjectTemplate], targets: [TargetConfig], defaultTarget: String?,
         onCreate: @escaping (String, ProjectTemplate, String?) -> Void, onCancel: @escaping () -> Void) {
        self.templates = templates
        self.targets = targets
        self.onCreate = onCreate
        self.onCancel = onCancel
        _template = State(initialValue: templates.first)
        _name = State(initialValue: templates.first?.title ?? "")
        _targetID = State(initialValue: defaultTarget ?? targets.first?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 6) {
                Text("New Project").font(.title2.bold())
                HelpButton(.templates)
            }
            HStack(alignment: .top, spacing: 10) {
                ForEach(templates) { option in
                    TemplateCard(template: option, isSelected: option == template)
                        .onTapGesture {
                            if name.isEmpty || name == template?.title { name = option.title }
                            template = option
                        }
                }
            }
            Form {
                TextField("Name", text: $name)
                Picker("Run on", selection: $targetID) {
                    ForEach(targets) { target in
                        Text(target.name).tag(Optional(target.id))
                    }
                    if targets.isEmpty { Text("No targets yet").tag(String?.none) }
                }
                LabeledContent("Folder") {
                    Text(verbatim: "~/Developer/qMora/")
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
            .frame(height: 150)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                Button("Create") {
                    if let template { onCreate(name.trimmingCharacters(in: .whitespaces), template, targetID) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(template == nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 680)
    }
}

private struct TemplateCard: View {
    let template: ProjectTemplate
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(systemName: template.symbol)
                .font(.title2)
                .foregroundStyle(Color.accentColor)
            Text(template.title).font(.headline)
            Text(template.summary)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Text(template.concept)
                .font(.caption.weight(.medium))
                .foregroundStyle(Color.accentColor)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        .contentShape(.rect)
        .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: isSelected ? 2 : 1))
    }
}
