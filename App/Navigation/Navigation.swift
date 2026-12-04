import SwiftUI

/// The pages that are not a project, a file or a target.
enum Page: String, CaseIterable, Identifiable {
    case overview, realtime, resilience, trace, docs, ai, setup

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .realtime: "Real-time"
        case .resilience: "Resilience"
        case .trace: "Kernel Trace"
        case .docs: "QNX Docs"
        case .ai: "AI Assistants"
        case .setup: "Setup"
        }
    }

    var symbol: String {
        switch self {
        case .overview: "house.fill"
        case .realtime: "waveform.path.ecg"
        case .resilience: "bolt.heart.fill"
        case .trace: "chart.bar.doc.horizontal.fill"
        case .docs: "book.fill"
        case .ai: "sparkles"
        case .setup: "laptopcomputer.and.iphone"
        }
    }

    /// Outline symbol for the sidebar.
    var sidebarSymbol: String {
        switch self {
        case .overview: "house"
        case .realtime: "waveform.path.ecg"
        case .resilience: "bolt.heart"
        case .trace: "chart.bar.doc.horizontal"
        case .docs: "book"
        case .ai: "sparkles"
        case .setup: "laptopcomputer.and.iphone"
        }
    }

    var tint: Tint {
        switch self {
        case .overview: Palette.blue
        case .realtime: Palette.coral
        case .resilience: Palette.mint
        case .trace: Palette.violet
        case .docs: Palette.amber
        case .ai: Palette.orchid
        case .setup: Palette.slate
        }
    }

    var help: HelpTopic {
        switch self {
        case .overview: .setup
        case .realtime: .realtime
        case .resilience: .resilience
        case .trace: .kernelTrace
        case .docs: .docsIndex
        case .ai: .aiAssistants
        case .setup: .setup
        }
    }
}

extension Palette {
    static let projects = indigo
    static let targets = teal
}

/// What the sidebar has selected.
enum SidebarItem: Hashable {
    case page(Page)
    case project(String)
    case file(URL)
    case target(String)
}

/// A sheet or confirmation the sidebar or a page asks the window to show.
enum WindowSheet: Identifiable {
    case newProject, samples, newTarget, editTarget(TargetConfig)
    /// Send Feedback, with the error message it was opened from, if any.
    case feedback(String?)
    /// The first-launch welcome.
    case welcome
    var id: String {
        switch self {
        case .newProject: "newProject"
        case .samples: "samples"
        case .newTarget: "newTarget"
        case .editTarget(let target): "edit-\(target.id)"
        case .feedback: "feedback"
        case .welcome: "welcome"
        }
    }
}

/// Where the window is: the sidebar's selection, what is unfolded in it, and the sheets it opens.
@MainActor @Observable
final class Navigation {
    var selection: SidebarItem = .page(.overview)
    var expandedProjects: Set<String> = []
    /// Unfolded folders, as "project id/relative path/".
    var expandedFolders: Set<String> = []
    /// What the QNX Docs page searches for. Set from the sidebar's search field too.
    var docsQuery = ""
    /// Bumped to make the QNX Docs page run its search.
    var docsSearchID = 0
    var sheet: WindowSheet?
    var confirmTrashProject: Project?
    var confirmDeleteTarget: TargetConfig?
    /// Sidebar sections the user folded (projects, targets, lab, learn).
    var foldedSections: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "foldedSidebarSections") ?? []) {
        didSet { UserDefaults.standard.set(Array(foldedSections), forKey: "foldedSidebarSections") }
    }
    /// Set to scroll Setup down to the iPhone.
    var focusPhone = false

    func go(_ page: Page) { selection = .page(page) }

    func searchDocs(_ query: String) {
        docsQuery = query
        docsSearchID += 1
        selection = .page(.docs)
    }

    var page: Page? { if case .page(let page) = selection { page } else { nil } }

    /// Opens an area by its old name too: `-qmoraArea targets`, `qmora://open?area=code`.
    func open(_ name: String, projects: ProjectsModel, targets: TargetsModel) {
        switch name {
        case "home", "overview": go(.overview)
        case "setup": go(.setup)
        case "iphone": go(.setup); focusPhone = true
        case "lab": go(.realtime)
        case "projects", "code":
            // None yet: offer to make one, so ⌘2 never does nothing.
            if let id = projects.selection ?? projects.projects.first?.id { selection = .project(id) } else { sheet = .newProject }
        case "targets":
            if let id = targets.selection ?? targets.targets.first?.id { selection = .target(id) } else { sheet = .newTarget }
        default:
            if let page = Page(rawValue: name) { go(page) }
        }
    }
}
