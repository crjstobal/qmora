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
                .frame(minWidth: 1000, minHeight: 640)
                // No blue focus ring on whichever control happens to get keyboard focus first.
                .focusEffectDisabled()
                .onOpenURL { handle($0) }
        }
        .defaultSize(width: 1200, height: 780)

        Settings {
            PreferencesView()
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
        if url.host == "appearance" { Preferences.applyAppearance(); return }
        #endif
        guard url.scheme == "qmora", url.host == "start-target",
              let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "id" })?.value
        else { return }
        if targets.targets.isEmpty { targets.load() }
        if let target = targets.targets.first(where: { $0.id == id }) { targets.start(target) }
    }
}

extension Notification.Name {
    static let qmoraOpenArea = Notification.Name("qmoraOpenArea")
}
