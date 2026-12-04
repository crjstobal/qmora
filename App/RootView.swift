import SwiftUI

/// The main window: the sidebar with every place in qMora, and the page it has selected.
struct RootView: View {
    @Environment(Navigation.self) private var nav
    @Environment(ProjectsModel.self) private var projects
    @Environment(TargetsModel.self) private var targets
    @State private var search = ""
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var columns: NavigationSplitViewVisibility = .all

    var body: some View {
        @Bindable var nav = nav
        NavigationSplitView(columnVisibility: $columns) {
            Sidebar()
                .navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 340)
        } detail: {
            detail
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search QNX docs")
        .onSubmit(of: .search) {
            let query = search.trimmingCharacters(in: .whitespaces)
            if !query.isEmpty { nav.searchDocs(query) }
        }
        .onAppear {
            if projects.projects.isEmpty { projects.load() }
            if let name = LaunchArguments.shared.string(forKey: "qmoraArea") { nav.open(name, projects: projects, targets: targets) }
            // First launch (or `--args -qmoraWelcome YES`): the welcome.
            if !UserDefaults.standard.bool(forKey: WelcomeSheet.seenKey) || LaunchArguments.shared.bool(forKey: "qmoraWelcome") {
                nav.sheet = .welcome
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .qmoraOpenArea)) { note in
            if let name = note.object as? String { nav.open(name, projects: projects, targets: targets) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .qmoraOpenHelp)) { _ in openWindow(id: "help") }
        .onReceive(NotificationCenter.default.publisher(for: .qmoraOpenSettings)) { _ in openSettings() }
        .sheet(item: $nav.sheet) { sheet in
            switch sheet {
            case .newProject:
                NewProjectSheet(templates: projects.templates, targets: targets.targets,
                                defaultTarget: targets.selection) { name, template, target in
                    projects.create(name: name, template: template, targetID: target)
                    nav.sheet = nil
                } onCancel: { nav.sheet = nil }
            case .samples:
                GallerySheet { nav.sheet = nil }
            case .newTarget:
                TargetSettingsSheet(mode: .create) { name, cpus, memory in
                    targets.create(name: name, cpus: cpus, memoryMB: memory)
                    if let id = targets.selection { nav.selection = .target(id) }
                    nav.sheet = nil
                } onCancel: { nav.sheet = nil }
            case .welcome:
                WelcomeSheet { nav.sheet = nil }
                    .interactiveDismissDisabled()
            case .feedback(let context):
                FeedbackSheet(context: context) { nav.sheet = nil }
            case .editTarget(let target):
                TargetSettingsSheet(mode: .edit(target)) { name, cpus, memory in
                    targets.update(target, name: name, cpus: cpus, memoryMB: memory)
                    nav.sheet = nil
                } onCancel: { nav.sheet = nil }
            }
        }
        .confirmationDialog("Move \(nav.confirmTrashProject?.name ?? "") to the Trash?",
                            isPresented: Binding(get: { nav.confirmTrashProject != nil }, set: { if !$0 { nav.confirmTrashProject = nil } }),
                            presenting: nav.confirmTrashProject) { project in
            Button("Move to Trash", role: .destructive) {
                projects.moveToTrash(project)
                if nav.selection == .project(project.id) || isFile(of: project) { nav.go(.overview) }
            }
        } message: { project in
            Text("Moves \(project.folder.path) to the Trash. You can put it back from there.")
        }
        .confirmationDialog("Delete \(nav.confirmDeleteTarget?.name ?? "")?",
                            isPresented: Binding(get: { nav.confirmDeleteTarget != nil }, set: { if !$0 { nav.confirmDeleteTarget = nil } }),
                            presenting: nav.confirmDeleteTarget) { target in
            Button("Delete", role: .destructive) {
                targets.delete(target)
                if nav.selection == .target(target.id) { nav.go(.overview) }
            }
        } message: { _ in
            Text("Deletes this target's disk image and everything saved on it.")
        }
        .alert("qMora", isPresented: Binding(get: { targets.message != nil }, set: { if !$0 { targets.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(targets.message ?? "")
        }
    }

    private func isFile(of project: Project) -> Bool {
        if case .file(let url) = nav.selection { return url.path.hasPrefix(project.folder.path) }
        return false
    }

    @ViewBuilder private var detail: some View {
        switch nav.selection {
        case .project, .file:
            ProjectsView()
        case .target(let id):
            TargetsView(targetID: id)
                .sectionTitle(targets.targets.first { $0.id == id }?.name ?? "Target", help: .targets)
        case .page(let page):
            switch page {
            case .overview: OverviewView()
            case .realtime: RealtimeView().labToolbar(nav)
            case .resilience: ResilienceView().labToolbar(nav)
            case .trace: TraceView().labToolbar(nav)
            case .docs: DocsView()
            case .ai: AIView()
            case .setup: SetupView(focusPhone: Bindable(nav).focusPhone)
            }
        }
    }
}

private extension View {
    /// The Lab's experiments can be watched live on the iPhone.
    func labToolbar(_ nav: Navigation) -> some View {
        toolbar {
            ToolbarItem(placement: .primaryAction) {
                PhoneBadge { nav.go(.setup); nav.focusPhone = true }
            }
        }
    }
}
