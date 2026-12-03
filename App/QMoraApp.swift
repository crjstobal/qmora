import SwiftUI

@main
struct QMoraApp: App {
    /// Targets outlive any one screen: QEMU keeps running while the user is elsewhere.
    @State private var targets = TargetsModel()
    @State private var projects = ProjectsModel()
    @State private var realtime = RealtimeModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(targets)
                .environment(projects)
                .environment(realtime)
                .frame(minWidth: 1000, minHeight: 640)
                // No blue focus ring on whichever control happens to get keyboard focus first.
                .focusEffectDisabled()
        }
        .defaultSize(width: 1200, height: 780)
    }
}
