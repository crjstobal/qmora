import SwiftUI

/// Home → iPhone: what qMora for iPhone is, which targets it can see right now, and how to
/// watch a board in the field without a Mac.
struct PhoneView: View {
    @Environment(TargetsModel.self) private var targets
    @AppStorage(Preferences.shareWithIPhoneKey) private var shareWithIPhone = true
    private let link = PhoneLink.shared

    var body: some View {
        ScrollView {
            HStack(alignment: .top, spacing: 40) {
                VStack(alignment: .leading, spacing: 28) {
                    intro
                    targetList
                    board
                }
                .frame(maxWidth: 560, alignment: .leading)
                Image("PhoneScreenshot")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 560)
                    .clipShape(.rect(cornerRadius: 44))
                    .overlay(RoundedRectangle(cornerRadius: 44).strokeBorder(.secondary.opacity(0.4), lineWidth: 6))
                    .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
            }
            .padding(32)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
        .edgeFade()
        .sectionTitle("iPhone", help: .iPhone)
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("qMora for iPhone").font(.largeTitle.bold())
            Text("Watch a QNX target from your pocket: CPU load, every thread with its priority, and the Real-time and Resilience experiments while they run. Handy when the laptop stays on the desk and the robot is on the bench.")
                .font(.title3)
                .foregroundStyle(.secondary)
            Label("Read-only. The phone can watch a target, never change it.", systemImage: "lock")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var targetList: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Visible from your iPhone").font(.headline)
            if !shareWithIPhone {
                Label("Sharing is off in Settings (⌘,).", systemImage: "eye.slash").foregroundStyle(.orange)
            }
            VStack(spacing: 0) {
                ForEach(targets.targets) { target in
                    let runtime = targets.runtime(target)
                    let visible = link.isPublished(target)
                    HStack(spacing: 12) {
                        Image(systemName: visible ? "iphone.radiowaves.left.and.right" : "iphone.slash")
                            .foregroundStyle(visible ? Color.accentColor : .secondary)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(target.name).fontWeight(.semibold)
                            Text(visible ? "On your Wi-Fi as \(target.name) · \(PhoneLink.address(for: target))"
                                 : runtime.state == .ready ? "Running, starting its status server…" : "Start it in Targets to see it on the phone")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                        Spacer()
                    }
                    .padding(12)
                    if target.id != targets.targets.last?.id { Divider() }
                }
            }
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
            Text("The phone finds them on its own (Bonjour) when it's on the same Wi-Fi as this Mac.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var board: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("On a board, without the Mac").font(.headline)
            Text("The phone talks to QNX directly, through `qmora-status`: a small server that reads the system with `devctl()` on `/proc` and runs at priority 10, below any control loop. Copy it to a QNX 8.0 board (aarch64le), start it, and add the board's address in the iPhone app.")
                .foregroundStyle(.secondary)
            Text(verbatim: "scp qmora-status root@<board>:/tmp && ssh root@<board> '/tmp/qmora-status &'")
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 8))
            Button("Show qmora-status in Finder", systemImage: "folder") {
                let binary = AgentPrograms.binaries.appending(path: "qmora-status")
                if FileManager.default.fileExists(atPath: binary.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([binary])
                } else {
                    NSWorkspace.shared.open(Paths.agent)
                }
            }
            .help("It's built the first time a target starts")
        }
    }
}

/// Toolbar button in Lab: these experiments can also be watched on the phone.
struct PhoneBadge: View {
    let action: () -> Void
    private let link = PhoneLink.shared

    var body: some View {
        Button(action: action) {
            Label(link.published.isEmpty ? "iPhone" : "Live on iPhone",
                  systemImage: link.published.isEmpty ? "iphone" : "iphone.radiowaves.left.and.right")
        }
        .labelStyle(.titleAndIcon)
        .help("Watch these experiments live with qMora for iPhone")
    }
}
