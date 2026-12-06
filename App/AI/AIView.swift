import SwiftUI

/// Connect AI assistants to QNX: qmora-mcp (tools), the docs index (knowledge) and the skill (guidance).
struct AIView: View {
    @Environment(AIModel.self) private var model
    @Environment(Navigation.self) private var nav

    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header.id("top")
                pieces
                clientsCard
                HStack(alignment: .top, spacing: 14) {
                    docsCard
                    skillCard.frame(maxWidth: 360)
                }
                .id("knowledge")
                toolsCard.id("tools")
            }
            .homePage()
        }
        // Debug, for recordings: `qmora://scroll?to=tools` (or knowledge, top) scrolls there smoothly.
        .onReceive(NotificationCenter.default.publisher(for: .qmoraScroll)) { note in
            guard let anchor = note.object as? String else { return }
            withAnimation(.easeInOut(duration: 1.2)) { proxy.scrollTo(anchor, anchor: anchor == "top" ? .top : anchor == "tools" ? UnitPoint(x: 0.5, y: 0.75) : .bottom) }
        }
        }
        .scrollIndicators(.never)
        .edgeFade()
        .backdrop(Page.ai.tint)
        .sectionTitle("AI Assistants", help: .aiAssistants)
        .onAppear { model.refresh() }
        .alert("qMora", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.message ?? "")
        }
    }

    private var header: some View {
        PageHeader(title: "Let your AI assistant work on QNX", symbol: Page.ai.symbol, tint: Page.ai.tint,
                   subtitle: "Claude Code, Codex, Cursor, Copilot and others can drive qMora: build and run on your QNX targets, read threads and priorities, measure real-time behaviour and look things up in QNX's own documentation.", help: Page.ai.help)
    }

    private var pieces: some View {
        HStack(alignment: .top, spacing: 12) {
            Piece(symbol: "wrench.and.screwdriver", title: "Tools", subtitle: "The MCP server",
                  text: "qmora-mcp lets the assistant act: start targets, build, run, read pidin, measure latency.",
                  help: .mcp)
            Piece(symbol: "books.vertical", title: "Knowledge", subtitle: "The documentation index",
                  text: "QNX's 5,000-page documentation from your SDP, searchable by keyword and by meaning.",
                  help: .docsIndex)
            Piece(symbol: "graduationcap", title: "Guidance", subtitle: "The skill",
                  text: "A short guide that tells the assistant how QNX differs from Linux and when to use each tool.",
                  help: .skill)
        }
    }

    // MARK: Clients

    private var clientsCard: some View {
        AICard(title: "Connect an assistant", help: .mcp) {
            Text("Connecting adds qMora's MCP server to the assistant's settings (a backup of the file is kept). The same server works with all of them.")
                .font(.callout).foregroundStyle(.secondary)
            VStack(spacing: 0) {
                ForEach(AIClient.all) { client in
                    ClientRow(client: client, state: model.clients[client.id] ?? .init()) { model.toggle(client) }
                    if client.id != AIClient.all.last?.id { Divider() }
                }
            }
            .background(.background, in: .rect(cornerRadius: 10))
            HStack(spacing: 6) {
                Text("Server:").font(.caption).foregroundStyle(.secondary)
                Text(verbatim: AIClient.serverPath).font(.caption.monospaced()).textSelection(.enabled)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(AIClient.serverPath, forType: .string)
                }
                .controlSize(.small)
                Spacer()
            }
            Text("Any other MCP client: run that path as a stdio server.").font(.caption).foregroundStyle(.tertiary)
        }
    }

    // MARK: Docs

    private var docsCard: some View {
        @Bindable var model = model
        return AICard(title: "QNX documentation index", help: .docsIndex) {
            switch model.docs {
            case .unknown, .missing:
                Text("Not built yet. qMora reads the documentation that came with your QNX SDP and builds a search index on this Mac. Takes a few minutes, once.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Build Index", systemImage: "books.vertical") { model.buildDocs() }
                    .buttonStyle(.borderedProminent)
            case .building(let done, let total):
                ProgressView(value: total > 0 ? Double(done) / Double(total) : 0) {
                    Text(total > 0 ? "Indexing page \(done) of \(total)…" : "Finding the documentation…").font(.callout)
                }
            case .failed(let reason):
                Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                Button("Try Again") { model.buildDocs() }
            case .ready(let status):
                Label(status, systemImage: "checkmark.circle.fill").font(.callout).foregroundStyle(.green)
                HStack {
                    TextField("Try it: MsgSend, or \"how do I restart a crashed driver\"", text: $model.query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { nav.searchDocs(model.query) }
                    Button("Search") { nav.searchDocs(model.query) }
                        .disabled(model.query.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Rebuild") { model.buildDocs() }
                }
                Button("Open QNX Docs", systemImage: "book") { nav.go(.docs) }
                    .buttonStyle(.link)
            }
        }
    }

    // MARK: Skill

    private var skillCard: some View {
        AICard(title: "QNX skill", help: .skill) {
            Text("Installs the qnx-qmora skill where each agent looks for skills.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(SkillDestination.all) { destination in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(destination.name).font(.callout)
                        Text(destination.folder).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                    }
                    Spacer()
                    let installed = model.skills[destination.id] ?? false
                    Button(installed ? "Remove" : "Install") { model.toggleSkill(destination) }
                        .controlSize(.small)
                    if installed { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
            }
            Divider()
            Link(destination: URL(string: "https://github.com/qnx/qnx-agent-skills")!) {
                Label("QNX's own skills for porting packages", systemImage: "arrow.up.right.square")
            }
            .font(.caption)
        }
    }

    // MARK: Tools

    private var toolsCard: some View {
        AICard(title: "What the assistant can do", help: .mcp) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                ForEach(Self.tools, id: \.0) { name, text in
                    GridRow {
                        Text(name).font(.callout.monospaced()).foregroundStyle(.teal)
                        Text(text).font(.callout).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    static let tools = [
        ("qnx_status", "What is installed, which targets run, which projects exist"),
        ("start_target", "Boot a QNX target (qMora runs it and shows its console)"),
        ("run_on_target", "Run a command on QNX over SSH: pidin, sloginfo, use, ls /dev..."),
        ("list_threads", "Threads with priorities, scheduling policies and states"),
        ("list_projects / create_project", "Projects in ~/Developer/qMora, new ones from templates"),
        ("build_project / run_project", "Build with qcc, copy to the target, run, return the output"),
        ("measure_latency", "Real-time response of a control loop at any priority, with or without load"),
        ("list_samples", "QNX's official samples and what each needs"),
        ("search_qnx_docs / read_qnx_doc", "Search and read QNX's documentation"),
    ]
}

private struct Piece: View {
    let symbol: String
    let title: String
    let subtitle: String
    let text: String
    let help: HelpTopic

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: symbol).font(.title2).foregroundStyle(Color.qAccent)
                Spacer()
                HelpButton(help)
            }
            Text(title).font(.headline)
            Text(subtitle).font(.caption.weight(.medium)).foregroundStyle(Color.qAccent)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 150, alignment: .topLeading)
        .surface(12)
    }
}

private struct ClientRow: View {
    let client: AIClient
    let state: AIModel.ClientState
    let onToggle: () -> Void
    @State private var showSnippet = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: client.symbol).frame(width: 22).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(client.name).font(.callout.weight(.medium))
                        if !state.installed {
                            Text("not found on this Mac").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                    Text(client.note).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if state.connected && state.stale {
                    Label("Points to another copy of qMora", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                } else if state.connected {
                    Label("Connected", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                }
                Button(showSnippet ? "Hide Settings" : "Settings") { showSnippet.toggle() }
                    .controlSize(.small)
                if case .manual = client.format {
                    EmptyView()
                } else {
                    if state.connected && state.stale {
                        Button("Update", action: onToggle)
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    } else if state.connected {
                        Button("Disconnect", action: onToggle)
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                    } else {
                        Button("Connect", action: onToggle)
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .disabled(!state.installed)
                    }
                }
            }
            if showSnippet {
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: client.configFile.path.replacingOccurrences(of: Paths.home.path, with: "~"))
                        .font(.caption2.monospaced()).foregroundStyle(.tertiary)
                    Text(verbatim: client.snippet)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.secondary.opacity(0.1), in: .rect(cornerRadius: 6))
                }
                .padding(.leading, 32)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

private struct AICard<Content: View>: View {
    let title: String
    let help: HelpTopic
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title).font(.headline)
                HelpButton(help)
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(12)
    }
}
