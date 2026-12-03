import SwiftUI

/// Read and lightly edit a project's code, with the QNX calls in each file explained.
struct CodeView: View {
    @Environment(ProjectsModel.self) private var projects
    @Environment(TargetsModel.self) private var targets

    @State private var file: URL?
    @State private var text = ""
    @State private var savedText = ""
    @State private var jumpToLine: Int?
    @State private var saveError: String?
    @State private var showOutput = true

    private var project: Project? { projects.projects.first { $0.id == projects.selection } }
    private var isDirty: Bool { text != savedText }
    @AppStorage("codeOutputHeight") private var outputHeight = 160.0
    /// Read here so the editor redraws when the size changes in Preferences.
    @AppStorage(Preferences.editorFontSizeKey) private var editorFontSize = 13.0

    var body: some View {
        Group {
            if let project {
                HStack(spacing: 0) {
                    fileColumn(project)
                        .frame(width: 220)
                    Divider()
                    VStack(spacing: 0) {
                        editorBar(project)
                        Divider()
                        if let file {
                            CodeEditor(text: $text, language: .init(file: file), jumpToLine: $jumpToLine, fontSize: editorFontSize)
                        } else {
                            ContentUnavailableView("Choose a file", systemImage: "doc.text")
                        }
                        outputPanel(project)
                    }
                    .frame(maxWidth: .infinity)
                    Divider()
                    QNXInspector(uses: QNXUse.find(in: text)) { line in jumpToLine = line }
                        .frame(width: 270)
                }
            } else {
                ContentUnavailableView {
                    Label("No project", systemImage: "chevron.left.forwardslash.chevron.right")
                } description: {
                    Text("Create a project in Projects first. Its code shows up here.")
                }
            }
        }
        .sectionTitle("Code", help: .code)
        .onAppear { openFirstFile() }
        .onChange(of: projects.selection) { openFirstFile() }
        .onChange(of: projects.fileToOpen) { openFirstFile() }
        .task { await debugLaunch() }
        .alert("Could not save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK") {}
        } message: {
            Text(saveError ?? "")
        }
    }

    // MARK: Files

    private func fileColumn(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Menu {
                ForEach(projects.projects) { item in
                    Button(item.name) { switchProject(to: item.id) }
                }
            } label: {
                Label(project.name, systemImage: projects.template(for: project)?.symbol ?? "hammer")
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .menuStyle(.borderlessButton)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .help("Switch project")
            let files = project.files
            List(FileNode.tree(files, in: project), children: \.children,
                 selection: Binding(get: { file.map { project.relativePath($0) } },
                                    set: { path in
                                        if let path, let url = files.first(where: { project.relativePath($0) == path }) { open(url) }
                                    })) { node in
                Label(node.name, systemImage: node.url.map(symbol(for:)) ?? "folder")
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(node.id)
            }
            .listStyle(.sidebar)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    private func symbol(for url: URL) -> String {
        switch url.pathExtension {
        case "c", "cpp": "c.square"
        case "h", "hpp": "h.square"
        case "sh": "terminal"
        case "md": "doc.richtext"
        default: url.lastPathComponent == "Makefile" ? "hammer" : "doc.text"
        }
    }

    // MARK: Editor bar

    private func editorBar(_ project: Project) -> some View {
        let runtime = projects.runtime(project)
        return HStack(spacing: 10) {
            if let file {
                Image(systemName: symbol(for: file)).foregroundStyle(.secondary)
                Text(file.lastPathComponent).font(.headline).lineLimit(1).fixedSize()
                if isDirty {
                    Text("Edited").font(.caption).foregroundStyle(.orange)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.orange.opacity(0.12), in: .capsule)
                }
            }
            Spacer()
            Button("Save", systemImage: "square.and.arrow.down") { save() }
                .labelStyle(.iconOnly)
                .keyboardShortcut("s")
                .disabled(!isDirty)
                .help("Save (⌘S)")
            if runtime.state == .idle {
                Button("Run", systemImage: "play.fill") {
                    if save() { projects.buildAndRun(project, targets: targets); showOutput = true }
                }
                .keyboardShortcut("r")
                .buttonStyle(.borderedProminent)
                .disabled(project.targetID == nil || !project.canRun)
                .help(project.targetID == nil ? "Choose a target for this project in Projects" : "Save, build and run on the project's target (⌘R)")
            } else {
                ProgressView().controlSize(.small)
                Button("Stop", systemImage: "stop.fill") { projects.stop(project) }
            }
            Menu {
                ForEach(ExternalEditor.installed) { editor in
                    Button(editor.name) { save(); projects.open(project, in: editor) }
                }
                if !ExternalEditor.installed.isEmpty { Divider() }
                Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([file ?? project.folder]) }
                Button("Terminal") { projects.openTerminal(at: project) }
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .fixedSize()
            .help("Open in another editor, Finder or Terminal")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    // MARK: Output

    @ViewBuilder private func outputPanel(_ project: Project) -> some View {
        let runtime = projects.runtime(project)
        if !runtime.console.isEmpty || runtime.state != .idle {
            Divider()
            HStack(spacing: 6) {
                Button {
                    withAnimation(.snappy) { showOutput.toggle() }
                } label: {
                    Label("Output", systemImage: showOutput ? "chevron.down" : "chevron.right")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                Spacer()
                if let result = runtime.lastResult, runtime.state == .idle {
                    Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(result.succeeded ? .green : .red)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            if showOutput {
                ResizeHandle(height: $outputHeight)
                ConsoleView(lines: runtime.console, placeholder: "")
                    .frame(height: outputHeight)
            }
        }
    }

    // MARK: Opening and saving

    private func openFirstFile() {
        guard let project else { file = nil; return }
        if let requested = projects.fileToOpen {
            projects.fileToOpen = nil
            if project.files.contains(requested) { open(requested); return }
        }
        if let file, project.files.contains(file) { return }
        let preferred = project.files.first { ["c", "cpp"].contains($0.pathExtension) }
            ?? project.files.first { $0.pathExtension == "md" } ?? project.files.first
        if let preferred { open(preferred) }
    }

    private func switchProject(to id: String) {
        guard save() else { return }
        projects.selection = id
    }

    private func open(_ url: URL) {
        guard url != file, save() else { return }
        let contents = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        file = url
        text = contents
        savedText = contents
    }

    /// Writes the file if it changed. Returns false if that failed, so callers can stop.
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

    /// `--args -qmoraArea code -qmoraCodeFile server.c` opens that file of the selected project.
    private func debugLaunch() async {
        guard let name = UserDefaults.standard.string(forKey: "qmoraCodeFile"),
              let url = project?.files.first(where: { $0.lastPathComponent == name }) else { return }
        open(url)
    }
}

/// The QNX calls in the open file, grouped, each with what it does.
private struct QNXInspector: View {
    let uses: [QNXUse]
    let onJump: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("QNX in this file").font(.headline)
                HelpButton(.qnxAPIs)
            }
            .padding(12)
            if uses.isEmpty {
                Text("No QNX-specific calls here. Everything in this file is plain C or POSIX, the same as on Linux.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(groups, id: \.0) { area, items in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(area.uppercased())
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(items) { use in
                                    Button { onJump(use.firstLine) } label: { row(use) }
                                        .buttonStyle(.plain)
                                        .help("Go to line \(use.firstLine)")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(.background.secondary)
    }

    private var groups: [(String, [QNXUse])] {
        var order: [String] = []
        var map: [String: [QNXUse]] = [:]
        for use in uses {
            let key = use.api.area.rawValue
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(use)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    private func row(_ use: QNXUse) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(use.api.name)
                    .font(.callout.monospaced().weight(.semibold))
                    .foregroundStyle(.teal)
                Spacer()
                Text(use.count > 1 ? "line \(use.firstLine) · ×\(use.count)" : "line \(use.firstLine)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Text(use.api.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("<\(use.api.header)>")
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
    }
}

/// A project's files as folders and files, for the file column.
struct FileNode: Identifiable {
    let id: String          // the path relative to the project
    let name: String
    let url: URL?           // nil for folders
    var children: [FileNode]?

    static func tree(_ files: [URL], in project: Project) -> [FileNode] {
        final class Folder {
            var folders: [String: Folder] = [:]
            var files: [(String, URL)] = []
        }
        let root = Folder()
        for url in files {
            let parts = project.relativePath(url).split(separator: "/").map(String.init)
            var folder = root
            for part in parts.dropLast() {
                if folder.folders[part] == nil { folder.folders[part] = Folder() }
                folder = folder.folders[part]!
            }
            folder.files.append((parts.last ?? url.lastPathComponent, url))
        }
        func nodes(_ folder: Folder, prefix: String) -> [FileNode] {
            let folders = folder.folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
                FileNode(id: prefix + name + "/", name: name, url: nil, children: nodes(folder.folders[name]!, prefix: prefix + name + "/"))
            }
            let leaves = folder.files.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }.map {
                FileNode(id: prefix + $0.0, name: $0.0, url: $0.1, children: nil)
            }
            return folders + leaves
        }
        return nodes(root, prefix: "")
    }
}
