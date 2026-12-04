import SwiftUI

/// The window's sidebar: every place in qMora, with the projects (and their files) and the
/// targets listed in it, as Xcode lists a project's files.
struct Sidebar: View {
    @Environment(Navigation.self) private var nav
    @Environment(ProjectsModel.self) private var projects
    @Environment(TargetsModel.self) private var targets
    @Environment(\.qmoraTheme) private var qmora
    @Environment(SetupModel.self) private var setup

    var body: some View {
        VStack(spacing: 0) {
        List(selection: selection) {
            row(.overview)

            Section {
                if isOpen("projects") {
                ForEach(projects.projects) { project in
                    ProjectSidebarRow(project: project)
                }
                if projects.projects.isEmpty {
                    Button { nav.sheet = .newProject } label: {
                        Label("New Project…", systemImage: "plus")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                }
            } header: {
                header("Projects", section: "projects") {
                    Menu {
                        Button("New Project…") { nav.sheet = .newProject }
                        Button("Import a QNX Sample…") { nav.sheet = .samples }
                    } label: {
                        Image(systemName: "plus")
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("New project, or import one of QNX's official samples")
                }
            }

            Section {
                if isOpen("targets") {
                    ForEach(targets.targets) { target in
                        TargetSidebarRow(target: target, runtime: targets.runtime(target))
                    }
                }
            } header: {
                header("Targets", section: "targets") {
                    Button { nav.sheet = .newTarget } label: { Image(systemName: "plus") }
                        .buttonStyle(.plain)
                        .disabled(!targets.sdkInstalled)
                        .help("New target: an emulated QNX 8.0 machine")
                }
            }

            Section {
                if isOpen("lab") {
                    row(.realtime)
                    row(.resilience)
                    row(.trace)
                }
            } header: {
                header("Lab", section: "lab") { EmptyView() }
            }

            Section {
                if isOpen("learn") {
                    row(.docs)
                    row(.ai)
                }
            } header: {
                header("Learn", section: "learn") { EmptyView() }
            }
        }
        .listStyle(.sidebar)
        .contentMargins(.bottom, 20, for: .scrollContent)
        // What scrolls past the bottom fades out, so a long list reads as scrollable.
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom)
                    .frame(height: 36)
            }
        }
        footer
        }
        .task { if !setup.hasChecked { await setup.refresh() } }
    }

    /// The List only reports changes; pages, projects, files and targets all live in one value.
    private var selection: Binding<SidebarItem?> {
        Binding { nav.selection } set: { item in
            guard let item else { return }
            nav.selection = item
        }
    }

    private func row(_ page: Page) -> some View {
        Label {
            Text(page.title)
        } icon: {
            Image(systemName: page.sidebarSymbol)
                .sidebarIconTone(qmora)
        }
        .sidebarRow(.page(page))
        .tag(SidebarItem.page(page))
    }

    /// Whether a section is unfolded; folded ones are remembered between launches.
    private func isOpen(_ section: String) -> Bool { !nav.foldedSections.contains(section) }

    private func toggle(_ section: String) {
        withAnimation(.snappy(duration: 0.2)) {
            if isOpen(section) { nav.foldedSections.insert(section) } else { nav.foldedSections.remove(section) }
        }
    }

    /// A section's header: the fold arrow on the left, as on the rows inside, then the name;
    /// the whole title folds and unfolds the section.
    private func header<Actions: View>(_ title: String, section: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(isOpen(section) ? 90 : 0))
                    .foregroundStyle(.secondary)
                    .frame(width: 12)
                Text(title)
                .font(.system(size: 13.5, weight: .bold))
                .foregroundStyle(.primary.opacity(0.62))
                .textCase(nil)
            }
            .contentShape(.rect)
            .onTapGesture { toggle(section) }
            Spacer()
            actions()
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }

    private var footer: some View {
        VStack(spacing: 2) {
            footerButton(.setup)
            Button { nav.sheet = .feedback(nil) } label: {
                Label("Send Feedback", systemImage: "bubble.left.and.exclamationmark.bubble.right")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Report a problem, suggest an idea or ask a question; it becomes a GitHub issue")
            SettingsLink {
                Label("Settings", systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Theme, editor font size and iPhone sharing (⌘,)")
        }
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    /// Setup sits at the bottom: done once, visited rarely.
    private func footerButton(_ page: Page) -> some View {
        let selected = nav.page == page
        return Button { nav.go(page) } label: {
            HStack {
                Label("Setup", systemImage: page.sidebarSymbol)
                Spacer()
                if setup.hasChecked && !setup.allReady {
                    Text("\(setup.percent)%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.orange.opacity(0.18), in: .capsule)
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(selected ? (qmora ? Palette.brand.color.opacity(0.12) : Color.primary.opacity(0.1)) : .clear,
                        in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(setup.hasChecked && !setup.allReady ? AnyShapeStyle(.orange)
                         : selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        .help("Install and check QEMU, the QNX SDK and your targets; connect your iPhone")
    }
}

// MARK: - Projects

/// A project, unfolding into its folders and files.
private struct ProjectSidebarRow: View {
    @Environment(Navigation.self) private var nav
    @Environment(\.qmoraTheme) private var qmora
    @Environment(ProjectsModel.self) private var model
    let project: Project

    var body: some View {
        DisclosureGroup(isExpanded: expanded) {
            FileSidebarRows(nodes: FileNode.tree(project.files, in: project), projectID: project.id)
        } label: {
            let runtime = model.runtime(project)
            HStack(spacing: 0) {
                Label {
                    Text(project.name).lineLimit(1)
                } icon: {
                    Image(systemName: model.template(for: project)?.symbol ?? (project.isSample ? "shippingbox" : "doc.text"))
                        .foregroundStyle(qmora ? Color.secondary : project.isSample ? Color.orange : Palette.projects.color)
                }
                Spacer(minLength: 4)
                if runtime.state != .idle {
                    ProgressView().controlSize(.mini)
                } else if let result = runtime.lastResult, !result.succeeded {
                    Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).font(.caption)
                }
            }
            .help(project.isSample ? "\(project.name) · QNX sample" : project.name)
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([project.folder]) }
                Divider()
                Button("Move to Trash…", role: .destructive) { nav.confirmTrashProject = project }
            }
            .sidebarRow(.project(project.id))
            .tag(SidebarItem.project(project.id))
        }
    }

    private var expanded: Binding<Bool> {
        Binding {
            nav.expandedProjects.contains(project.id)
        } set: { open in
            if open { nav.expandedProjects.insert(project.id) } else { nav.expandedProjects.remove(project.id) }
        }
    }
}

private struct FileSidebarRows: View {
    @Environment(Navigation.self) private var nav
    @Environment(\.qmoraTheme) private var qmora
    let nodes: [FileNode]
    let projectID: String

    var body: some View {
        ForEach(nodes) { node in
            if let children = node.children {
                let isOpen = expanded(projectID + "/" + node.id)
                DisclosureGroup(isExpanded: isOpen) {
                    FileSidebarRows(nodes: children, projectID: projectID)
                } label: {
                    // The whole row opens and closes the folder, not only the arrow.
                    Label { Text(node.name) } icon: {
                        Image(systemName: isOpen.wrappedValue ? "folder.fill" : "folder")
                            .sidebarIconTone(qmora)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
                    .onTapGesture { withAnimation(.snappy(duration: 0.2)) { isOpen.wrappedValue.toggle() } }
                    .sidebarRow(nil)
                }
            } else if let url = node.url {
                Label { Text(node.name) } icon: {
                    Image(systemName: FileNode.symbol(for: url)).sidebarIconTone(qmora)
                }
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(node.id)
                    .sidebarRow(.file(url))
                    .tag(SidebarItem.file(url))
            }
        }
    }

    private func expanded(_ key: String) -> Binding<Bool> {
        Binding {
            nav.expandedFolders.contains(key)
        } set: { open in
            if open { nav.expandedFolders.insert(key) } else { nav.expandedFolders.remove(key) }
        }
    }
}

// MARK: - Targets

private struct TargetSidebarRow: View {
    @Environment(Navigation.self) private var nav
    @Environment(\.qmoraTheme) private var qmora
    @Environment(TargetsModel.self) private var model
    let target: TargetConfig
    let runtime: TargetRuntime

    var body: some View {
        HStack(spacing: 0) {
            Label {
                Text(target.name).lineLimit(1)
            } icon: {
                Image(systemName: "cpu")
                    .foregroundStyle(qmora ? Color.secondary : Palette.targets.color)
                    .overlay(alignment: .bottomTrailing) {
                        StatusDot(state: runtime.state, size: 7)
                            .offset(x: 3, y: 2)
                    }
            }
            Spacer(minLength: 4)
            if runtime.state != .off {
                Text(runtime.state.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .help("\(target.name) · \(target.summary) · \(runtime.state.title)")
        .contextMenu {
            if runtime.state.isRunning {
                Button("Stop") { model.stop(target) }
            } else {
                Button("Start") { model.start(target) }
                    .disabled(runtime.state.isBusy)
            }
            Divider()
            Button("Settings…") { nav.sheet = .editTarget(target) }
                .disabled(runtime.state.isBusy)
            Button("Delete…", role: .destructive) { nav.confirmDeleteTarget = target }
                .disabled(runtime.state.isBusy)
        }
        .sidebarRow(.target(target.id))
        .tag(SidebarItem.target(target.id))
    }
}

// MARK: - Row look

extension View {
    /// A faint highlight under the pointer, and in the qMora theme a purple selection.
    func sidebarRow(_ item: SidebarItem?) -> some View { modifier(SidebarRowLook(item: item)) }
}

private struct SidebarRowLook: ViewModifier {
    let item: SidebarItem?
    @Environment(Navigation.self) private var nav
    @Environment(\.qmoraTheme) private var qmora
    @State private var hovering = false

    func body(content: Content) -> some View {
        let selected = item != nil && nav.selection == item
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .listRowBackground(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected && qmora ? Palette.brand.color.opacity(0.12)
                          : hovering && !selected ? Color.primary.opacity(0.045) : .clear)
                    .padding(.horizontal, 10)
            )
    }
}

extension View {
    /// Sidebar icon colour: grey in the qMora theme, the accent otherwise, and white on a
    /// highlighted (blue) selection so the icon never disappears into it.
    func sidebarIconTone(_ qmora: Bool) -> some View { modifier(SidebarIconTone(qmora: qmora)) }
}

private struct SidebarIconTone: ViewModifier {
    let qmora: Bool
    @Environment(\.backgroundProminence) private var prominence

    func body(content: Content) -> some View {
        content.foregroundStyle(prominence == .increased ? AnyShapeStyle(.white)
                                : qmora ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
    }
}
