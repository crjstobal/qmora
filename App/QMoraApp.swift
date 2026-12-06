import SwiftUI

@main
struct QMoraApp: App {
    /// Targets outlive any one screen: QEMU keeps running while the user is elsewhere.
    @State private var targets = TargetsModel()
    @State private var projects = ProjectsModel()
    @State private var realtime = RealtimeModel()
    @State private var ai = AIModel()
    @State private var resilience = ResilienceModel()
    @State private var trace = TraceModel()
    @State private var debug = DebugModel()
    @State private var nav = Navigation()
    @State private var setup = SetupModel()

    var body: some Scene {
        // One window: qmora:// links (from qmora-mcp) go to it instead of opening new ones.
        Window("qMora", id: "main") {
            RootView()
                .environment(targets)
                .environment(projects)
                .environment(realtime)
                .environment(ai)
                .environment(resilience)
                .environment(trace)
                .environment(debug)
                .environment(nav)
                .environment(setup)
                .qmoraThemed()
                .frame(minWidth: 1000, minHeight: 640)
                // No blue focus ring on whichever control happens to get keyboard focus first.
                .focusEffectDisabled()
                .onOpenURL { handle($0) }
        }
        .defaultSize(width: 1280, height: 820)
        .commands { QMoraCommands(nav: nav, projects: projects, targets: targets) }

        // Help > qMora Help: every explanation behind the app's (?) buttons, in one place.
        Window("qMora Help", id: "help") {
            HelpWindow()
                .environment(nav)
                .qmoraThemed()
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 900, height: 640)
        .windowToolbarStyle(.unified)

        Settings {
            PreferencesView()
                .qmoraThemed()
        }
    }

    init() {
        Task { @MainActor in Preferences.applyAppearance() }
    }

    /// qmora://start-target?id=<target>: qmora-mcp asks the app to boot a target, because the
    /// app owns QEMU (it shows the console and stops it on quit).
    private func handle(_ url: URL) {
        #if DEBUG
        // qmora://open?area=projects (or a tab: iphone, resilience…): switch section without a
        // relaunch, for screenshots. qmora://appearance re-reads the saved theme.
        if url.host == "open", let area = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value {
            NotificationCenter.default.post(name: .qmoraOpenArea, object: area)
            return
        }
        #if DEBUG
        if url.host == "scroll" { NotificationCenter.default.post(name: .qmoraScroll, object: URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value); return }
        #endif
        if url.host == "appearance" { Preferences.applyAppearance(); return }
        if url.host == "feedback" { nav.sheet = .feedback(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value); return }
        if url.host == "settings" { NotificationCenter.default.post(name: .qmoraOpenSettings, object: nil); return }
        if url.host == "help" { NotificationCenter.default.post(name: .qmoraOpenHelp, object: nil); return }
        // qmora://docs?q=MsgSend: what the sidebar's search field does.
        if url.host == "docs", let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value {
            nav.searchDocs(query)
            return
        }
        // qmora://debug?do=continue|pause|over|into|out|stop: the debugger's buttons, for tests.
        if url.host == "debug", let action = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value {
            switch action {
            case "continue": debug.resume()
            case "pause": debug.pause()
            case "over": debug.stepOver()
            case "into": debug.stepInto()
            case "out": debug.stepOut()
            case "stop": debug.stop()
            default: break
            }
            return
        }
        #endif
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard url.scheme == "qmora", url.host == "start-target",
              let id = items.first(where: { $0.name == "id" })?.value,
              items.first(where: { $0.name == "token" })?.value == Paths.startToken
        else { return }
        if targets.targets.isEmpty { targets.load() }
        if let target = targets.targets.first(where: { $0.id == id }) { targets.start(target) }
    }
}

extension Notification.Name {
    static let qmoraOpenArea = Notification.Name("qmoraOpenArea")
    static let qmoraScroll = Notification.Name("qmoraScroll")
    static let qmoraOpenHelp = Notification.Name("qmoraOpenHelp")
    static let qmoraOpenSettings = Notification.Name("qmoraOpenSettings")
}
