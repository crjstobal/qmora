import SwiftUI

/// The areas of the app, shown in the sidebar. Home and Lab hold tabs.
enum Area: String, CaseIterable, Identifiable {
    case home, targets, projects, code, lab

    var id: String { rawValue }

    var title: String {
        switch self {
        case .home: "Home"
        case .targets: "Targets"
        case .projects: "Projects"
        case .code: "Code"
        case .lab: "Lab"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .targets: "cpu"
        case .projects: "hammer"
        case .code: "chevron.left.forwardslash.chevron.right"
        case .lab: "flask"
        }
    }
}

/// Home: what you set up once. Setup, the AI assistants, the iPhone app.
enum HomeTab: String, CaseIterable, Identifiable {
    case setup, ai, iphone
    var id: String { rawValue }
    var title: String {
        switch self {
        case .setup: "Setup"
        case .ai: "AI Assistants"
        case .iphone: "iPhone"
        }
    }
}

/// Lab: experiments that show what QNX does differently. Priorities, and the microkernel.
enum LabTab: String, CaseIterable, Identifiable {
    case realtime, resilience
    var id: String { rawValue }
    var title: String {
        switch self {
        case .realtime: "Real-time"
        case .resilience: "Resilience"
        }
    }
}

struct RootView: View {
    @SceneStorage("area") private var area: Area = .home
    @SceneStorage("homeTab") private var homeTab: HomeTab = .setup
    @SceneStorage("labTab") private var labTab: LabTab = .realtime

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
        .onAppear { if let name = UserDefaults.standard.string(forKey: "qmoraArea") { open(name) } }
        .onReceive(NotificationCenter.default.publisher(for: .qmoraOpenArea)) { note in
            if let name = note.object as? String { open(name) }
        }
    }

    @ViewBuilder private var detail: some View {
        switch area {
        case .home:
            Group {
                switch homeTab {
                case .setup: SetupView()
                case .ai: AIView()
                case .iphone: PhoneView()
                }
            }
            .tabPicker($homeTab)
        case .targets: TargetsView()
        case .projects: ProjectsView()
        case .code: CodeView()
        case .lab:
            Group {
                switch labTab {
                case .realtime: RealtimeView()
                case .resilience: ResilienceView()
                }
            }
            .tabPicker($labTab)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { PhoneBadge { area = .home; homeTab = .iphone } }
            }
        }
    }

    /// `open qMora.app --args -qmoraArea targets` opens a section directly. The old section
    /// names (setup, ai, realtime, resilience) still work and open the right tab.
    private func open(_ name: String) {
        if let item = Area(rawValue: name) { area = item }
        if let tab = HomeTab(rawValue: name) { area = .home; homeTab = tab }
        if let tab = LabTab(rawValue: name) { area = .lab; labTab = tab }
    }
}

private extension View {
    /// The tabs of an area, as a segmented control in the middle of the toolbar.
    func tabPicker<Tab: CaseIterable & Identifiable & Hashable & RawRepresentable>(_ selection: Binding<Tab>) -> some View
    where Tab.AllCases: RandomAccessCollection, Tab.RawValue == String {
        toolbar {
            ToolbarItem(placement: .principal) {
                Picker("Section", selection: selection) {
                    ForEach(Tab.allCases) { tab in Text(Self.title(of: tab)).tag(tab) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
        }
    }

    static func title<Tab>(of tab: Tab) -> String {
        if let tab = tab as? HomeTab { return tab.title }
        if let tab = tab as? LabTab { return tab.title }
        return "\(tab)"
    }
}

private extension Binding where Value == Area? {
    /// Sidebar selection needs an optional binding; the stored area never becomes nil.
    init(_ source: Binding<Area>) {
        self.init(get: { source.wrappedValue }, set: { if let v = $0 { source.wrappedValue = v } })
    }
}
