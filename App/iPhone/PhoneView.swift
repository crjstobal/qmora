import SwiftUI

/// The iPhone half of Home → Mac and iPhone Setup: what qMora for iPhone is, which targets it
/// can see right now, and how to watch a board in the field without a Mac.
struct PhoneSetupSection: View {
    @Environment(TargetsModel.self) private var targets
    @AppStorage(Preferences.shareWithIPhoneKey) private var shareWithIPhone = false
    private let link = PhoneLink.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HomeSectionHeader(symbol: "iphone", title: "Your iPhone", help: .iPhone) {
                ComingSoonBadge()
            }
            HStack(alignment: .top, spacing: 36) {
                VStack(alignment: .leading, spacing: 24) {
                    intro
                    targetList
                    board
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image("PhoneScreenshot")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 470)
                    .clipShape(.rect(cornerRadius: 38))
                    .overlay(RoundedRectangle(cornerRadius: 38).strokeBorder(.secondary.opacity(0.4), lineWidth: 5))
                    .shadow(color: .black.opacity(0.25), radius: 20, y: 8)
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Watch a QNX target from your pocket: CPU load, every thread with its priority, and the Real-time and Resilience experiments while they run. Handy when the laptop stays on the desk and the robot is on the bench.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label("Read-only. The phone can watch a target, never change it.", systemImage: "lock")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var targetList: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Visible from your iPhone").font(.headline)
            if !shareWithIPhone {
                HStack {
                    Label("Sharing is off: targets are only reachable from this Mac.", systemImage: "eye.slash")
                        .foregroundStyle(.orange)
                    Spacer()
                    Button("Share with iPhone") { shareWithIPhone = true }
                }
                Text("Running targets will start a small read-only status server (no password) on your Wi-Fi. Use it on networks you trust. Takes effect the next time a target starts.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(targets.targets) { target in
                    let runtime = targets.runtime(target)
                    let visible = link.isPublished(target)
                    HStack(spacing: 12) {
                        Image(systemName: visible ? "iphone.radiowaves.left.and.right" : "iphone.slash")
                            .foregroundStyle(visible ? Color.qAccent : .secondary)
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
                    if target.id != targets.targets.last?.id { Divider().padding(.leading, 52) }
                }
            }
            .surface(12)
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
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: "scp qmora-status root@<board>:/tmp && ssh root@<board> '/tmp/qmora-status &'")
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .surface(8)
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

/// qMora for iPhone is not on the App Store yet: say so where the app is shown.
struct ComingSoonBadge: View {
    var body: some View {
        Label("Coming soon to the App Store", systemImage: "clock")
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Color.qAccent.opacity(0.12), in: .capsule)
            .foregroundStyle(Color.qAccent)
            .help("qMora for iPhone isn't published yet. The Mac side (status server and Bonjour) already works.")
    }
}

/// A section of a Home page: an icon, a title, its help, and optional accessories on the right.
struct HomeSectionHeader<Accessory: View>: View {
    let symbol: String
    let title: String
    let help: HelpTopic
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Color.qAccent)
                .frame(width: 30)
            Text(title).font(.title2.bold())
            HelpButton(help)
            Spacer()
            accessory
        }
    }
}

extension HomeSectionHeader where Accessory == EmptyView {
    init(symbol: String, title: String, help: HelpTopic) {
        self.init(symbol: symbol, title: title, help: help) { EmptyView() }
    }
}

extension View {
    /// The column every Home page uses: same width, same margins, centered in the window.
    func homePage() -> some View {
        padding(32)
            .frame(maxWidth: 1000, alignment: .leading)
            .frame(maxWidth: .infinity)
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
        .padding(.horizontal, 8)
        .help("Watch these experiments live with qMora for iPhone")
    }
}
