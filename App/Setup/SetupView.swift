import SwiftUI

struct SetupView: View {
    @Environment(Navigation.self) private var nav
    /// Set by the Lab's iPhone button: scroll down to the iPhone section, then reset.
    @Binding var focusPhone: Bool
    @Environment(SetupModel.self) private var model
    @State private var confirmReset: SetupModel.ResetScope?

    var body: some View {
        @Bindable var model = model
        return VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 44) {
                        macSection
                        AIExtrasSection()
                        Divider()
                        PhoneSetupSection().id("iphone")
                    }
                    .homePage()
                }
                .scrollIndicators(.never)
                .onChange(of: focusPhone, initial: true) { _, focus in
                    guard focus else { return }
                    withAnimation(.smooth) { proxy.scrollTo("iphone", anchor: .top) }
                    focusPhone = false
                }
            }
            .edgeFade(bottom: model.log.isEmpty)

            if !model.log.isEmpty {
                Divider()
                LogView(lines: model.log)
                    .frame(height: 240)
                    .transition(.move(edge: .bottom))
            }
        }
        .animation(.smooth, value: model.log.isEmpty)
        .backdrop(Page.setup.tint)
        .sectionTitle("Mac and iPhone Setup", help: .setup)
        .toolbar { toolbar }
        .task {
            await model.refresh()
            // `open qMora.app --args -qmoraAutoInstall YES` resumes an unattended install.
            if LaunchArguments.shared.bool(forKey: "qmoraAutoInstall"), !model.allReady {
                model.installAll()
            }
            // `--args -qmoraInstallStep acceleration` runs one step, for testing.
            if let name = LaunchArguments.shared.string(forKey: "qmoraInstallStep"),
               let kind = Requirement.Kind(rawValue: name), model.canInstall(kind) {
                LaunchArguments.shared.removeObject(forKey: "qmoraInstallStep")
                model.install(kind)
            }
        }
        .sheet(isPresented: $model.isAskingForCredentials) {
            CredentialsSheet(initial: model.credentials,
                             onSave: { model.saveCredentials($0) },
                             onCancel: { model.dismissCredentials() })
        }
        .confirmationDialog(resetTitle, isPresented: Binding(get: { confirmReset != nil },
                                                             set: { if !$0 { confirmReset = nil } }),
                            presenting: confirmReset) { scope in
            Button("Remove", role: .destructive) { model.reset(scope) }
        } message: { scope in
            Text(scope == .everything
                 ? "Deletes all of qMora's data in ~/.qmora (targets and their disks, the accelerated QEMU, the docs index, traces), the build container, and forgets your myQNX account. ~/qnx800, ~/.qnx, QEMU and Apple container are removed only if qMora installed them. Your projects in ~/Developer/qMora stay."
                 : "Deletes the build container, qMora's downloads and the QNX Software Center, plus ~/qnx800 and ~/.qnx if qMora installed them. Targets, QEMU and Apple container stay.")
        }
    }

    private var resetTitle: String {
        confirmReset == .everything ? "Remove everything qMora installed?" : "Remove QNX from this Mac?"
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Menu("Reset", systemImage: "trash") {
                Button("Remove QNX Files…") { confirmReset = .qnx }
                Button("Remove Everything…") { confirmReset = .everything }
                Divider()
                Button("myQNX Account…") { model.isAskingForCredentials = true }
            }
            .disabled(model.isBusy)

            Button("Check Again", systemImage: "arrow.clockwise") {
                Task { await model.refresh() }
            }
            .disabled(model.isBusy)

            if model.installing != nil {
                Button("Stop", systemImage: "stop.fill") { model.cancel() }
            } else {
                Button("Install All", systemImage: "arrow.down.circle") { model.installAll() }
                    .disabled(model.isBusy || model.allReady)
            }
        }
    }

    private var macSection: some View {
        VStack(alignment: .leading, spacing: 20) {
            HomeSectionHeader(symbol: "laptopcomputer", title: "This Mac", help: .setup) {
                let percent = model.percent
                HStack(spacing: 8) {
                    Text("\(percent)% complete")
                        .font(.title3.weight(.semibold).monospacedDigit())
                        .foregroundStyle(model.allReady ? .green : .primary)
                        .contentTransition(.numericText())
                    Text(model.allReady ? "Everything is ready" : "\(model.readyCount) of \(model.requiredCount) steps")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            Text("From a clean Mac to QNX 8.0 running in an emulator: the tools, the QNX SDK and your first target, installed in order. Each step says what it is for.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ProgressView(value: Double(model.readyCount), total: Double(model.requiredCount))
                .animation(.smooth, value: model.readyCount)
            if let failure = model.failure {
                HStack(alignment: .top) {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Report…") {
                        let tail = model.log.suffix(25).map(\.text).joined(separator: "\n")
                        nav.sheet = .feedback("Setup failed: \(failure)\n\nLast log lines:\n\(tail)")
                    }
                    .help("Send this problem to qMora's developers as a GitHub issue")
                }
            }
            VStack(spacing: 0) {
                ForEach(Array(model.requirements.enumerated()), id: \.element.id) { index, requirement in
                    RequirementRow(step: index + 1, requirement: requirement, model: model)
                    if index < model.requirements.count - 1 { Divider().padding(.leading, 56) }
                }
            }
            .surface(12)
        }
    }
}

private struct RequirementRow: View {
    let step: Int
    let requirement: Requirement
    let model: SetupModel

    private var isInstalling: Bool { model.installing == requirement.kind }

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            badge.frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(requirement.title).font(.headline)
                    if requirement.kind.isOptional {
                        Text("Optional")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(.quaternary, in: .capsule)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(requirement.purpose).font(.callout).foregroundStyle(.secondary)
                if isInstalling, let progress = model.downloadProgress {
                    ProgressView(value: progress)
                        .frame(maxWidth: 320)
                } else if let detail {
                    Text(verbatim: detail)
                        .font(.caption.monospaced())
                        .foregroundStyle(requirement.isReady || requirement.kind.isOptional ? Color.secondary : Color.orange)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if !requirement.isReady, let action = requirement.actionTitle, !isInstalling {
                Button(action) { model.install(requirement.kind) }
                    .disabled(!model.canInstall(requirement.kind))
            }
        }
        .padding(16)
    }

    private var detail: String? {
        if isInstalling { return "Working…" }
        switch requirement.status {
        case .checking: return nil
        case .ready(let text), .missing(let text): return text
        }
    }

    @ViewBuilder private var badge: some View {
        if isInstalling {
            ProgressView().controlSize(.small)
        } else {
            switch requirement.status {
            case .checking:
                ProgressView().controlSize(.small)
            case .ready:
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title3)
            case .missing:
                Text(verbatim: "\(step)")
                    .font(.callout.bold().monospacedDigit())
                    .frame(width: 22, height: 22)
                    .overlay(Circle().strokeBorder(.secondary))
            }
        }
    }
}

/// Live output of the commands setup runs.
private struct LogView: View {
    let lines: [SetupModel.LogLine]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(lines) { line in
                        Text(verbatim: line.text)
                            .font(.system(size: 11, weight: line.style == .output ? .regular : .semibold,
                                          design: .monospaced))
                            .foregroundStyle(color(line.style))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(10)
                .textSelection(.enabled)
            }
            .scrollIndicators(.never)
            .background(Color(nsColor: .textBackgroundColor))
            .onChange(of: lines.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private func color(_ style: SetupModel.LogLine.Style) -> Color {
        switch style {
        case .step: .accentColor
        case .output: .primary.opacity(0.8)
        case .success: .green
        case .failure: .red
        }
    }
}

/// Asks for the myQNX account once; stored in the keychain.
private struct CredentialsSheet: View {
    @State private var user: String
    @State private var password: String
    @State private var licenseKey: String
    let onSave: (Credentials) -> Void
    let onCancel: () -> Void

    init(initial: Credentials?, onSave: @escaping (Credentials) -> Void, onCancel: @escaping () -> Void) {
        _user = State(initialValue: initial?.user ?? "")
        _password = State(initialValue: initial?.password ?? "")
        _licenseKey = State(initialValue: initial?.licenseKey ?? "")
        self.onSave = onSave
        self.onCancel = onCancel
    }

    private var credentials: Credentials {
        Credentials(user: user.trimmingCharacters(in: .whitespaces), password: password,
                    licenseKey: licenseKey.trimmingCharacters(in: .whitespaces))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Your myQNX account").font(.title2.bold())
            Text("qMora signs in to qnx.com to download the QNX Software Center and activate your free QNX Everywhere license. Get one at qnx.com/getqnx. Saved in your keychain only.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 380, alignment: .leading)
            Form {
                TextField("Email", text: $user).textContentType(.username)
                SecureField("Password", text: $password).textContentType(.password)
                TextField("License key (optional)", text: $licenseKey)
            }
            HStack {
                Link("Get a free license", destination: URL(string: "https://www.qnx.com/products/everywhere/")!)
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                Button("Save") { onSave(credentials) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!credentials.isComplete)
            }
        }
        .padding(24)
    }
}

/// Optional extras after the required steps: an AI assistant connected to qMora's MCP server,
/// and the QNX skill. Setup reaches 100% without them.
private struct AIExtrasSection: View {
    @Environment(AIModel.self) private var ai
    @Environment(Navigation.self) private var nav

    private var connected: [AIClient] { AIClient.all.filter { ai.clients[$0.id]?.connected == true } }
    /// Skill folders for the agents found on this Mac (all of them if none is).
    private var skillTargets: [SkillDestination] {
        let present = SkillDestination.all.filter { destination in
            let base = AIClient.expand(destination.folder).deletingLastPathComponent()
            return FileManager.default.fileExists(atPath: base.path)
        }
        return present.isEmpty ? SkillDestination.all : present
    }
    private var skillMissing: [SkillDestination] { skillTargets.filter { ai.skills[$0.id] != true } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HomeSectionHeader(symbol: "sparkles", title: "AI Assistants", help: .aiAssistants) {
                Text("Optional").font(.callout).foregroundStyle(.secondary)
            }
            Text("Let Claude Code, Codex, Cursor and others build, run and measure on your QNX targets, and answer from QNX's own documentation.")
                .foregroundStyle(.secondary)
            VStack(spacing: 0) {
                row(done: !connected.isEmpty,
                    title: "Connect an AI assistant",
                    purpose: "Adds qMora's MCP server to your assistant's settings.",
                    detail: connected.isEmpty ? "No assistant connected" : "Connected: " + connected.map(\.name).joined(separator: ", ")) {
                    Button(connected.isEmpty ? "Choose…" : "Manage…") { nav.go(.ai) }
                }
                Divider().padding(.leading, 56)
                row(done: skillMissing.isEmpty,
                    title: "Install the QNX skill",
                    purpose: "A short guide that tells the assistant how QNX differs from Linux and when to use each tool.",
                    detail: skillMissing.isEmpty ? "Installed for " + skillTargets.map(\.name).joined(separator: ", ")
                                                 : "Not installed for " + skillMissing.map(\.name).joined(separator: ", ")) {
                    if !skillMissing.isEmpty {
                        Button("Install") { for destination in skillMissing { ai.toggleSkill(destination) } }
                    }
                }
            }
            .surface(12)
        }
        .task { ai.refresh() }
    }

    private func row<Action: View>(done: Bool, title: String, purpose: String, detail: String,
                                   @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: done ? "checkmark.circle.fill" : "circle.dashed")
                .font(.title3)
                .foregroundStyle(done ? Color.green : Color.secondary)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(title).font(.headline)
                    Text("Optional")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(.quaternary, in: .capsule)
                        .foregroundStyle(.secondary)
                }
                Text(purpose).font(.callout).foregroundStyle(.secondary)
                Text(verbatim: detail).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 12)
            action()
        }
        .padding(16)
    }
}
