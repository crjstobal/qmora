import SwiftUI

/// Send Feedback: a bug, an idea or a question, written in qMora and posted as a GitHub issue.
///
/// qMora holds no GitHub token and talks to no server of its own. It fills in GitHub's
/// new-issue page and opens it in the browser; the person reads it and submits it there,
/// as themselves. A GitHub account is needed, which with GitHub's own spam checks keeps
/// spam out, and nothing leaves the Mac until they press Submit on GitHub.
enum Feedback {
    static let repository = "crjstobal/qmora"

    enum Kind: String, CaseIterable, Identifiable {
        case bug, idea, question
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bug: "Something is wrong"
            case .idea: "An idea"
            case .question: "A question"
            }
        }
        var symbol: String {
            switch self {
            case .bug: "ladybug"
            case .idea: "lightbulb"
            case .question: "questionmark.bubble"
            }
        }
        var label: String {
            switch self {
            case .bug: "bug"
            case .idea: "enhancement"
            case .question: "question"
            }
        }
        var prefix: String {
            switch self {
            case .bug: "Bug"
            case .idea: "Idea"
            case .question: "Question"
            }
        }
    }

    /// What helps to reproduce a problem. Paths under the home folder are shortened to `~`,
    /// and nothing names the person or the Mac.
    @MainActor static func diagnostics(targets: TargetsModel) async -> String {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        let os = ProcessInfo.processInfo.operatingSystemVersion
        var lines = [
            "qMora: \(version)",
            "macOS: \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)",
            "Mac: \(machineModel()), \(ProcessInfo.processInfo.activeProcessorCount) cores, \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB",
            "Emulation: \(TargetConfig.machineSummary)",
            "QNX SDP installed: \(targets.sdkInstalled ? "yes" : "no")",
        ]
        if let qemu = Paths.emulator {
            let result = await Shell.run(qemu, ["--version"])
            lines.append("QEMU: \(result.output.split(separator: "\n").first.map(String.init) ?? "?")")
        }
        for target in targets.targets {
            lines.append("Target \(target.id): \(target.summary), \(targets.runtime(target).state.title)")
        }
        return lines.joined(separator: "\n")
    }

    private static func machineModel() -> String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        var model = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("hw.model", &model, &size, nil, 0)
        return String(decoding: model.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// GitHub's new-issue page, filled in. Long text is cut: browsers and GitHub refuse very
    /// long addresses.
    static func issueURL(kind: Kind, title: String, body: String) -> URL? {
        var components = URLComponents(string: "https://github.com/\(repository)/issues/new")
        let limit = 6000
        let trimmed = body.count > limit ? String(body.prefix(limit)) + "\n\n…(cut; paste the rest from qMora's Copy button)" : body
        components?.queryItems = [
            URLQueryItem(name: "template", value: "from-qmora.md"),
            URLQueryItem(name: "title", value: "\(kind.prefix): \(title)"),
            URLQueryItem(name: "labels", value: "from-app,\(kind.label)"),
            URLQueryItem(name: "body", value: trimmed),
        ]
        return components?.url
    }

    static func shorten(_ text: String) -> String {
        text.replacingOccurrences(of: Paths.home.path, with: "~")
    }
}

/// The form: what kind of message, a title, the details, and the technical facts to attach.
struct FeedbackSheet: View {
    /// Text from the place the sheet was opened (an error message), attached when present.
    let context: String?
    let onClose: () -> Void

    @Environment(TargetsModel.self) private var targets
    @State private var kind: Feedback.Kind = .bug
    @State private var title = ""
    @State private var details = ""
    @State private var includeDiagnostics = true
    @State private var diagnostics = ""
    @State private var showDiagnostics = false
    @State private var copied = false

    init(context: String?, onClose: @escaping () -> Void) {
        self.context = context
        self.onClose = onClose
    }

    private var body_: String {
        var parts: [String] = []
        parts.append(details.isEmpty ? "_No description._" : details)
        if let context, !context.isEmpty {
            parts.append("### What qMora showed\n```\n\(Feedback.shorten(context))\n```")
        }
        if includeDiagnostics, !diagnostics.isEmpty {
            parts.append("### System\n```\n\(diagnostics)\n```")
        }
        parts.append("<sub>Sent from qMora's Send Feedback.</sub>")
        return parts.joined(separator: "\n\n")
    }

    private var canSend: Bool { !title.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                IconTile(symbol: "bubble.left.and.exclamationmark.bubble.right", tint: Palette.blue, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Send Feedback").font(.title2.weight(.semibold))
                    Text("Becomes an issue on qMora's GitHub, where you can follow the answer.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }

            Picker("Kind", selection: $kind) {
                ForEach(Feedback.Kind.allCases) { kind in
                    Label(kind.title, systemImage: kind.symbol).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            VStack(alignment: .leading, spacing: 6) {
                Text("Title").font(.headline)
                TextField(placeholder, text: $title)
                    .textFieldStyle(.roundedBorder)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(kind == .bug ? "What happened, and what did you expect?" : "Tell us more").font(.headline)
                TextEditor(text: $details)
                    .font(.body)
                    .frame(minHeight: 120)
                    .scrollContentBackground(.hidden)
                    .padding(6)
                    .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.12)))
            }

            if let context, !context.isEmpty {
                Label {
                    Text(Feedback.shorten(context)).lineLimit(2)
                } icon: {
                    Image(systemName: "paperclip")
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                .help("This message from qMora is attached")
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Toggle("Attach system details", isOn: $includeDiagnostics)
                    Button(showDiagnostics ? "Hide" : "Show") { showDiagnostics.toggle() }
                        .buttonStyle(.link)
                    Spacer()
                }
                if showDiagnostics {
                    Text(diagnostics.isEmpty ? "Collecting…" : diagnostics)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.quinary, in: .rect(cornerRadius: 6))
                }
                Text("qMora version, macOS, Mac model and your targets' settings. No names, files or code.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Divider()

            HStack(alignment: .center) {
                Label("Opens GitHub in your browser to post it with your account. Nothing is sent until you press Submit there.",
                      systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 12)
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString("# \(kind.prefix): \(title)\n\n\(body_)", forType: .string)
                    copied = true
                }
                .help("Copy the whole report, to paste it anywhere")
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Continue on GitHub") {
                    if let url = Feedback.issueURL(kind: kind, title: title, body: body_) {
                        NSWorkspace.shared.open(url)
                    }
                    onClose()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSend)
            }
        }
        .padding(24)
        .frame(width: 600)
        .task { diagnostics = await Feedback.diagnostics(targets: targets) }
        .onAppear { if context != nil { kind = .bug } }
    }

    private var placeholder: String {
        switch kind {
        case .bug: "The target stops booting after I change its memory"
        case .idea: "Show the latency chart in the iPhone app"
        case .question: "Can I use a Raspberry Pi 5 as a target?"
        }
    }
}
