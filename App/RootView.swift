import SwiftUI

/// The five areas of the app, shown in the sidebar.
enum Area: String, CaseIterable, Identifiable {
    case setup, targets, projects, code, realtime, resilience, ai

    var id: String { rawValue }

    var title: String {
        switch self {
        case .setup: "Setup"
        case .targets: "Targets"
        case .projects: "Projects"
        case .code: "Code"
        case .realtime: "Real-time"
        case .resilience: "Resilience"
        case .ai: "AI Assistants"
        }
    }

    var symbol: String {
        switch self {
        case .setup: "checklist"
        case .targets: "cpu"
        case .projects: "hammer"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .realtime: "waveform.path.ecg"
        case .resilience: "bolt.heart"
        case .ai: "sparkles"
        }
    }
}

struct RootView: View {
    @SceneStorage("area") private var area: Area = .setup

    var body: some View {
        NavigationSplitView {
            List(selection: Binding($area)) {
                ForEach(Area.allCases) { item in
                    Label(item.title, systemImage: item.symbol)
                        .tag(item)
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            detail
        }
        .onAppear {
            // `open qMora.app --args -qmoraArea targets` opens a section directly.
            if let name = UserDefaults.standard.string(forKey: "qmoraArea"), let item = Area(rawValue: name) {
                area = item
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch area {
        case .setup: SetupView()
        case .targets: TargetsView()
        case .projects: ProjectsView()
        case .realtime: RealtimeView()
        case .code: CodeView()
        case .ai: AIView()
        case .resilience: ResilienceView()
        default: ComingSoonView(area: area)
        }
    }
}

private extension Binding where Value == Area? {
    /// Sidebar selection needs an optional binding; the stored area never becomes nil.
    init(_ source: Binding<Area>) {
        self.init(get: { source.wrappedValue }, set: { if let v = $0 { source.wrappedValue = v } })
    }
}

struct ComingSoonView: View {
    let area: Area

    var body: some View {
        ContentUnavailableView(area.title, systemImage: area.symbol,
                               description: Text("Not built yet."))
            .navigationTitle(area.title)
    }
}
