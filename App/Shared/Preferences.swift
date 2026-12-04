import AppKit
import SwiftUI

/// qMora → Settings… (⌘,).
enum Preferences {
    static let appearanceKey = "appearance"
    static let editorFontSizeKey = "editorFontSize"
    static let shareWithIPhoneKey = "shareWithIPhone" // read by TargetConfig.sharesWithPhone

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark, qmora
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "Match System"
            case .light: "Light"
            case .dark: "Dark"
            case .qmora: "qMora"
            }
        }
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light, .qmora: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    /// Applies the saved appearance to the whole app, AppKit views (the code editor) included.
    @MainActor static func applyAppearance() {
        let saved = Appearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .system
        NSApp.appearance = saved.nsAppearance
    }
}

struct PreferencesView: View {
    @AppStorage(Preferences.appearanceKey) private var appearance = Preferences.Appearance.system
    @AppStorage(Preferences.editorFontSizeKey) private var fontSize = 13.0
    @AppStorage(Preferences.shareWithIPhoneKey) private var shareWithIPhone = true

    var body: some View {
        Form {
            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    ForEach(Preferences.Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section("Code") {
                LabeledContent("Editor font size") {
                    Stepper("\(Int(fontSize)) pt", value: $fontSize, in: 10...24)
                }
            }
            Section {
                Toggle("Let qMora for iPhone see running targets", isOn: $shareWithIPhone)
            } header: {
                Text("iPhone")
            } footer: {
                Text("Running targets start a small read-only status server and appear on your Wi-Fi. Turn this off to keep them reachable from this Mac only. Takes effect the next time a target starts.")
                    .foregroundStyle(.secondary)
            }
            Section("Data") {
                LabeledContent("Targets, tools and caches") {
                    HStack {
                        Text(verbatim: "~/.qmora").monospaced()
                        Button("Show in Finder") { NSWorkspace.shared.open(Paths.support) }
                    }
                }
                LabeledContent("QNX SDP 8.0") {
                    HStack {
                        Text(verbatim: "~/qnx800").monospaced()
                        Button("Show in Finder") { NSWorkspace.shared.open(Paths.sdp) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
        .focusEffectDisabled()
        .onChange(of: appearance) { Preferences.applyAppearance() }
    }
}
