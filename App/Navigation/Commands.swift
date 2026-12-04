import SwiftUI

/// The menu bar: new projects and targets in File, every page in View (⌘1…⌘9), and Help.
struct QMoraCommands: Commands {
    let nav: Navigation
    let projects: ProjectsModel
    let targets: TargetsModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Project…") { showMain(); nav.sheet = .newProject }
                .keyboardShortcut("n")
            Button("New Target…") { showMain(); nav.sheet = .newTarget }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!targets.sdkInstalled)
            Button("Import a QNX Sample…") { showMain(); nav.sheet = .samples }
        }

        CommandGroup(before: .sidebar) {
            go("Overview", "1") { nav.go(.overview) }
            go("Projects", "2") { nav.open("projects", projects: projects, targets: targets) }
            go("Targets", "3") { nav.open("targets", projects: projects, targets: targets) }
            go("Real-time", "4") { nav.go(.realtime) }
            go("Resilience", "5") { nav.go(.resilience) }
            go("Kernel Trace", "6") { nav.go(.trace) }
            go("QNX Docs", "7") { nav.go(.docs) }
            go("AI Assistants", "8") { nav.go(.ai) }
            go("Setup", "9") { nav.go(.setup) }
            Divider()
        }

        CommandGroup(replacing: .help) {
            Button("Welcome to qMora") { showMain(); nav.sheet = .welcome }
            Button("qMora Help") { openWindow(id: "help") }
                .keyboardShortcut("?")
            Button("Search QNX Documentation…") { showMain(); nav.go(.docs) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Divider()
            Link("QNX 8.0 Documentation Online", destination: URL(string: "https://www.qnx.com/developers/docs/8.0/")!)
            Link("QNX Everywhere (Free License)", destination: URL(string: "https://www.qnx.com/products/everywhere/")!)
            Link("QNX Sample Apps on GitLab", destination: URL(string: "https://gitlab.com/qnx")!)
            Divider()
            Link("qMora on GitHub", destination: URL(string: "https://github.com/crjstobal/qmora")!)
            Button("Send Feedback…") { showMain(); nav.sheet = .feedback(nil) }
            Link("Open Issues on GitHub", destination: URL(string: "https://github.com/\(Feedback.repository)/issues")!)
        }
    }

    private func go(_ title: String, _ key: KeyEquivalent, action: @escaping () -> Void) -> some View {
        Button(title) { showMain(); action() }
            .keyboardShortcut(key)
    }

    /// Menu commands act on the main window, even from the Help window.
    private func showMain() { openWindow(id: "main") }
}
