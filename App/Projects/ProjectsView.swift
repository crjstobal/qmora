import SwiftUI

struct ProjectsView: View {
    @Environment(ProjectsModel.self) private var model
    @Environment(TargetsModel.self) private var targets
    @State private var isCreating = false
    @State private var isBrowsing = false
    @State private var confirmTrash: Project?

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
                    sidebar
                    Divider()
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .sectionTitle("Projects", help: .projects)
        .onAppear { model.load() }
        .task { await debugLaunch() }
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
            Button("Move to Trash", role: .destructive) { model.moveToTrash(project) }
        } message: { project in
            Text("Moves \(project.folder.path) to the Trash. You can put it back from there.")
        }
        .alert("qMora", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.message ?? "")
        }
    }

    private var sidebar: some View {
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
        List(selection: Binding(get: { model.selection }, set: { if let id = $0 { model.selection = id } })) {
            ForEach(model.projects) { project in
                ProjectRow(project: project, template: model.template(for: project),
                           runtime: model.runtime(project))
                    .tag(project.id)
                    .contextMenu {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.folder]) }
                        Divider()
                        Button("Move to Trash…", role: .destructive) { confirmTrash = project }
                    }
            }
        }
        }
        .frame(width: 240)
    }

    @ViewBuilder private var detail: some View {
        if let id = model.selection, let project = model.projects.first(where: { $0.id == id }) {
            ProjectDetail(project: project, runtime: model.runtime(project), onTrash: { confirmTrash = project })
                .id(project.id)
        } else {
            ContentUnavailableView("Select a project", systemImage: "hammer")
        }
    }

    /// `open qMora.app --args -qmoraArea projects -qmoraNewProject message-passing -qmoraRunProject YES`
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
        if defaults.bool(forKey: "qmoraRunProject"), let id = model.selection,
           let project = model.projects.first(where: { $0.id == id }) {
            model.buildAndRun(project, targets: targets)
        }
        #endif
    }
}

// MARK: - Row

private struct ProjectRow: View {
    let project: Project
    let template: ProjectTemplate?
    let runtime: ProjectRuntime

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: template?.symbol ?? (project.isSample ? "shippingbox" : "doc.text"))
                .font(.title3)
                .foregroundStyle(project.isSample ? Color.orange : Color.accentColor)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(project.name).font(.headline).lineLimit(2)
                Text(runtime.state == .idle ? (template?.title ?? (project.isSample ? "QNX sample" : project.template))
                     : runtime.state == .building ? "Building…" : "Running…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - Detail

private struct ProjectDetail: View {
    @Environment(ProjectsModel.self) private var model
    @Environment(TargetsModel.self) private var targets
    let project: Project
    let runtime: ProjectRuntime
    let onTrash: () -> Void
    @AppStorage("projectsOutputHeight") private var outputHeight = 170.0

    private var template: ProjectTemplate? { model.template(for: project) }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                header
                actions
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            HStack(spacing: 0) {
                FileList(project: project)
                    .frame(width: 220)
                Divider()
                ScrollView {
                    MarkdownText(url: project.readme)
                        .padding(.horizontal, 32)
                        .padding(.vertical, 24)
                        .frame(maxWidth: 820, alignment: .leading)
                        .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
            }
            .frame(minHeight: 120, maxHeight: .infinity)
            .edgeFade(top: false)
            ResizeHandle(height: $outputHeight)
            HStack(spacing: 6) {
                Text("Output").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let result = runtime.lastResult, runtime.state == .idle {
                    Label(result.message, systemImage: result.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .font(.caption)
                        .foregroundStyle(result.succeeded ? .green : .red)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            ConsoleView(lines: runtime.console, placeholder: "Build & Run shows the compiler and your program's output here.")
                .frame(height: outputHeight)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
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

    private var actions: some View {
        HStack(spacing: 10) {
            targetPicker
            if runtime.state == .idle {
                Button("Build", systemImage: "hammer") { model.build(project) }
                HelpButton(.build)
                Button("Build & Run", systemImage: "play.fill") { model.buildAndRun(project, targets: targets) }
                    .buttonStyle(.borderedProminent)
                    .disabled(project.targetID == nil || !project.canRun)
                    .help(project.canRun ? "Build, copy to the target and run" : "This sample builds here; run it on the hardware it was made for (see its README)")
                HelpButton(.run)
            } else {
                ProgressView().controlSize(.small)
                Text(runtime.state == .building ? "Building…" : "Running…").foregroundStyle(.secondary)
                Button("Stop", systemImage: "stop.fill") { model.stop(project) }
            }
            Spacer()
            Menu {
                ForEach(ExternalEditor.installed) { editor in
                    Button(editor.name) { model.open(project, in: editor) }
                }
                if !ExternalEditor.installed.isEmpty { Divider() }
                Button("Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.folder]) }
                Button("Terminal") { model.openTerminal(at: project) }
            } label: {
                Label("Open in", systemImage: "arrow.up.forward.app")
            }
            .fixedSize()
            HelpButton(.openIn)
            Menu {
                Button("Move to Trash…", role: .destructive, action: onTrash)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(runtime.state != .idle)
        }
        .controlSize(.large)
    }

    private var targetPicker: some View {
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
        .fixedSize()
        .help("The QNX target this project runs on")
    }
}

private struct FileList: View {
    @Environment(ProjectsModel.self) private var model
    let project: Project

    var body: some View {
        List {
            Section("Files") {
                OutlineGroup(FileNode.tree(project.files, in: project), children: \.children) { node in
                    if let file = node.url {
                        Button {
                            model.selection = project.id
                            model.fileToOpen = file
                        } label: {
                            Label(node.name, systemImage: symbol(for: file))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Open \(node.id) in Code")
                    } else {
                        Label(node.name, systemImage: "folder")
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func symbol(for file: URL) -> String {
        switch file.pathExtension {
        case "c", "cpp": "c.square"
        case "h", "hpp": "h.square"
        case "sh": "terminal"
        case "md": "book"
        default: file.lastPathComponent == "Makefile" ? "hammer" : "doc"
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
