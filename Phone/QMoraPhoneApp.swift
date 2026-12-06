import SwiftUI

/// qMora for iPhone: a read-only window on QNX 8.0 targets, for when the laptop stays behind
/// (a robot on the bench, a board in the field). It reads qmora-status on the target itself.
@main
struct QMoraPhoneApp: App {
    @State private var browser = TargetBrowser()
    @State private var saved = SavedTargets()

    var body: some Scene {
        WindowGroup {
            TargetListView()
                .environment(browser)
                .environment(saved)
                // English app: numbers read 0.5% and 1,024 MB, whatever the phone's region.
                .environment(\.locale, .qmora)
        }
    }
}

extension Locale {
    /// The one locale qMora formats numbers with.
    static let qmora = Locale(identifier: "en_US")
}

struct TargetListView: View {
    @Environment(TargetBrowser.self) private var browser
    @Environment(SavedTargets.self) private var saved
    @Environment(\.scenePhase) private var scenePhase
    @State private var path: [TargetEndpoint] = []
    @State private var isAdding = false
    @State private var address = ""

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    if browser.found.isEmpty {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Looking for targets that qMora runs on your Mac…")
                                .foregroundStyle(.secondary)
                        }
                    }
                    ForEach(browser.found) { target in
                        NavigationLink(value: target) { TargetCell(target: target, symbol: "macbook") }
                    }
                } header: {
                    Text("On this network")
                } footer: {
                    Text("Start a target in qMora on your Mac, on the same Wi-Fi, and it appears here.")
                }

                Section {
                    ForEach(saved.endpoints) { target in
                        NavigationLink(value: target) { TargetCell(target: target, symbol: "cpu") }
                            .swipeActions { Button("Remove", role: .destructive) { saved.remove(target) } }
                    }
                    Button("Add by Address", systemImage: "plus") { isAdding = true }
                } header: {
                    Text("Boards")
                } footer: {
                    Text("A QNX 8.0 board running qmora-status, such as a Raspberry Pi in a robot. The phone talks to it directly.")
                }

                Section {
                    Label("Read-only: this app can watch a target but never change it.", systemImage: "lock")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("qMora")
            .navigationDestination(for: TargetEndpoint.self) { DashboardView(target: $0) }
            .alert("Add a Board", isPresented: $isAdding) {
                TextField("192.168.1.20:8790", text: $address)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Add") { saved.add(address); address = "" }
                Button("Cancel", role: .cancel) { address = "" }
            } message: {
                Text("The board's address. qmora-status listens on port 8790 unless you chose another.")
            }
        }
        .onAppear(perform: openFromLaunchArguments)
        .onChange(of: browser.found) {
            // `-qmoraOpen Default` opens that Bonjour target as soon as it appears (screenshots).
            guard path.isEmpty, let name = UserDefaults.standard.string(forKey: "qmoraOpen"),
                  let target = browser.found.first(where: { $0.name == name }) else { return }
            path = [target]
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { browser.start() } else { browser.stop() }
        }
    }

    /// `-qmoraHost 127.0.0.1:8790` opens that target at launch (simulator and screenshots).
    private func openFromLaunchArguments() {
        guard let host = UserDefaults.standard.string(forKey: "qmoraHost"), let target = TargetEndpoint.manual(host) else { return }
        saved.add(host)
        if path.isEmpty { path = [target] }
    }
}

private struct TargetCell: View {
    let target: TargetEndpoint
    let symbol: String

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.name).font(.headline)
                Text(target.detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
