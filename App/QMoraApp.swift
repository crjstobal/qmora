import SwiftUI

@main
struct QMoraApp: App {
    /// Targets outlive any one screen: QEMU keeps running while the user is elsewhere.
    @State private var targets = TargetsModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(targets)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1200, height: 780)
    }
}
