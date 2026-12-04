import SwiftUI

/// The first launch: what qMora is, what it will install, and where to start.
/// Shown once; Help > Welcome to qMora brings it back.
struct WelcomeSheet: View {
    static let seenKey = "welcomeSeen"

    let onClose: () -> Void
    @Environment(Navigation.self) private var nav
    @Environment(SetupModel.self) private var setup
    @State private var page = 0

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case 0: intro
                case 1: installs
                default: start
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 40)
            .padding(.top, 36)
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                    removal: .move(edge: .leading).combined(with: .opacity)))

            HStack {
                HStack(spacing: 7) {
                    ForEach(0..<3, id: \.self) { index in
                        Circle()
                            .fill(index == page ? Color.qAccent : Color.secondary.opacity(0.3))
                            .frame(width: 7, height: 7)
                    }
                }
                Spacer()
                if page > 0 {
                    Button("Back") { withAnimation(.snappy) { page -= 1 } }
                }
                if page < 2 {
                    Button("Continue") { withAnimation(.snappy) { page += 1 } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
            .padding(.horizontal, 40)
            .padding(.vertical, 22)
        }
        .frame(width: 640, height: 520)
    }

    // MARK: Pages

    private var intro: some View {
        VStack(spacing: 18) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 108, height: 108)
            Text("Welcome to qMora").font(.system(size: 30, weight: .bold))
            Text("A native Mac IDE for QNX 8.0, the real-time operating system in cars, robots and medical devices.")
                .font(.title3)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 14) {
                feature("cpu", "QNX on your Mac", "Emulated QNX 8.0 targets, no board needed. Build, run and debug on them.")
                feature("waveform.path.ecg", "See real time happen", "Thread priorities, response times and the kernel's own trace, live.")
                feature("book", "QNX's knowledge at hand", "Search QNX's 5,000 pages, or let your AI assistant work on QNX through qMora.")
            }
            .padding(.top, 8)
        }
    }

    private var installs: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What qMora sets up").font(.system(size: 26, weight: .bold))
            Text("QNX's build tools are made for Linux, so qMora runs them in a small Linux container. Setup installs everything in order, one click per step or all at once.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                item("shippingbox", "Homebrew", "If it is missing, install it from brew.sh first.")
                Divider().padding(.leading, 44)
                item("square.stack.3d.up", "Apple container and QEMU", "The Linux container for QNX's tools, and the emulator QNX runs in.")
                Divider().padding(.leading, 44)
                item("cpu", "QNX SDP 8.0 and a first target", "About 4 GB, downloaded from QNX with your account.")
                Divider().padding(.leading, 44)
                item("bolt", "Hardware acceleration (optional)", "A patched QEMU so QNX runs on the Mac's processor. About 10 minutes.")
            }
            .surface(12)
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "person.badge.key").foregroundStyle(Color.qAccent).font(.title3)
                VStack(alignment: .leading, spacing: 3) {
                    Text("You need a free myQNX account").font(.headline)
                    Text("With a QNX Everywhere license (free for non-commercial use). qMora keeps your sign-in in the Keychain.")
                        .font(.callout).foregroundStyle(.secondary)
                    Link("Get QNX Everywhere", destination: URL(string: "https://www.qnx.com/products/everywhere/")!)
                        .font(.callout)
                }
            }
        }
    }

    private var start: some View {
        VStack(spacing: 18) {
            if setup.hasChecked && setup.allReady {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 64)).foregroundStyle(.green)
                Text("Everything is installed").font(.system(size: 26, weight: .bold))
                Text("This Mac already has QNX 8.0 and a target. Open a sample project, or try an experiment in the Lab.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("Open Overview") { finish { nav.go(.overview) } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    Button("Try the Real-time Lab") { finish { nav.go(.realtime) } }
                }
                .controlSize(.large)
            } else {
                Image(systemName: "arrow.down.circle").font(.system(size: 64)).foregroundStyle(Color.qAccent)
                Text("Ready to set up").font(.system(size: 26, weight: .bold))
                Text("Setup checks what this Mac already has and installs the rest. It takes 20 to 40 minutes, most of it downloading; you can use the Mac meanwhile.")
                    .foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Button("Start Setup") { finish { nav.go(.setup) } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                    Button("Look Around First") { finish { nav.go(.overview) } }
                }
                .controlSize(.large)
            }
        }
        .padding(.top, 30)
    }

    // MARK: Pieces

    private func feature(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(Color.qAccent)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func item(_ symbol: String, _ title: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.callout.weight(.semibold))
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func finish(then go: () -> Void) {
        UserDefaults.standard.set(true, forKey: Self.seenKey)
        go()
        onClose()
    }
}
