import SwiftUI

/// Help > qMora Help: every explanation behind the (?) buttons, grouped and searchable, plus the
/// keyboard shortcuts. Each topic links to the page it belongs to and to QNX's own docs.
struct HelpWindow: View {
    @Environment(Navigation.self) private var nav
    @Environment(\.openWindow) private var openWindow
    @State private var selection: HelpEntry? = .topic(.setup)
    @State private var search = ""

    enum HelpEntry: Hashable {
        case topic(HelpTopic)
        case shortcuts
    }

    struct Group: Identifiable {
        let title: String
        let symbol: String
        let tint: Tint
        let page: Page?
        let topics: [HelpTopic]
        var id: String { title }
    }

    static let groups: [Group] = [
        Group(title: "Getting Started", symbol: "laptopcomputer", tint: Palette.slate, page: .setup,
              topics: [.setup, .targets, .targetSize, .emulation, .realDevices]),
        Group(title: "Targets", symbol: "cpu", tint: Palette.targets, page: nil,
              topics: [.vitals, .console, .sshPort, .testProgram]),
        Group(title: "Projects and Code", symbol: "hammer", tint: Palette.projects, page: nil,
              topics: [.projects, .templates, .samples, .build, .run, .code, .qnxAPIs, .openIn]),
        Group(title: "Real-time", symbol: "waveform.path.ecg", tint: Palette.coral, page: .realtime,
              topics: [.realtime, .responseLatency, .controlPriority, .cpuLoad, .threadTable, .emulationTiming, .experiment]),
        Group(title: "Resilience", symbol: "bolt.heart", tint: Palette.mint, page: .resilience,
              topics: [.resilience, .crash, .ham, .microkernel]),
        Group(title: "Kernel Trace", symbol: "chart.bar.doc.horizontal", tint: Palette.violet, page: .trace,
              topics: [.kernelTrace, .traceTimeline]),
        Group(title: "AI and Documentation", symbol: "sparkles", tint: Palette.orchid, page: .ai,
              topics: [.aiAssistants, .mcp, .docsIndex, .skill]),
        Group(title: "iPhone", symbol: "iphone", tint: Palette.blue, page: .setup, topics: [.iPhone]),
    ]

    private var filtered: [Group] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return Self.groups }
        return Self.groups.compactMap { group in
            let topics = group.topics.filter {
                $0.title.localizedCaseInsensitiveContains(query) || $0.text.localizedCaseInsensitiveContains(query)
            }
            return topics.isEmpty ? nil : Group(title: group.title, symbol: group.symbol, tint: group.tint,
                                                page: group.page, topics: topics)
        }
    }

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(filtered) { group in
                    Section(group.title) {
                        ForEach(group.topics) { topic in
                            Text(topic.title).tag(HelpEntry.topic(topic))
                        }
                    }
                }
                if search.isEmpty {
                    Section("Reference") {
                        Label("Keyboard Shortcuts", systemImage: "command").tag(HelpEntry.shortcuts)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 220, ideal: 250)
        } detail: {
            ScrollView {
                switch selection {
                case .topic(let topic): article(topic)
                case .shortcuts: ShortcutsArticle()
                case nil: EmptyView()
                }
            }
            .scrollIndicators(.never)
            .backdrop(group(of: selection)?.tint ?? Palette.slate)
        }
        .searchable(text: $search, placement: .sidebar, prompt: "Search help")
        .navigationTitle("qMora Help")
    }

    private func group(of entry: HelpEntry?) -> Group? {
        guard case .topic(let topic) = entry else { return nil }
        return Self.groups.first { $0.topics.contains(topic) }
    }

    private func article(_ topic: HelpTopic) -> some View {
        let group = group(of: .topic(topic))
        return VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 14) {
                IconTile(symbol: group?.symbol ?? "questionmark", tint: group?.tint ?? Palette.slate, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(group?.title.uppercased() ?? "")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(topic.title).font(.system(size: 26, weight: .bold, design: .rounded))
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(topic.text.components(separatedBy: "\n\n").enumerated()), id: \.offset) { _, paragraph in
                    Text(LocalizedStringKey(paragraph))
                        .font(.body)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            .frame(maxWidth: 640, alignment: .leading)

            HStack(spacing: 10) {
                if let page = group?.page {
                    Button("Open \(page.title)", systemImage: page.sidebarSymbol) {
                        openWindow(id: "main")
                        nav.go(page)
                    }
                }
                Button("Search the QNX docs", systemImage: "book") {
                    openWindow(id: "main")
                    nav.searchDocs(topic.title)
                }
            }
            .controlSize(.large)

            let related = (group?.topics ?? []).filter { $0 != topic }
            if !related.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Related").font(.headline)
                    FlowLinks(topics: related) { selection = .topic($0) }
                }
                .padding(.top, 8)
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(topic)
    }
}

/// The other topics of a group, as small buttons that wrap.
private struct FlowLinks: View {
    let topics: [HelpTopic]
    let onSelect: (HelpTopic) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        ForEach(topics) { topic in
            Button(topic.title) { onSelect(topic) }
                .buttonStyle(.bordered)
                .controlSize(.small)
        }
    }
}

/// Every keyboard shortcut in qMora.
private struct ShortcutsArticle: View {
    private let sections: [(String, [(String, String)])] = [
        ("Anywhere", [
            ("⌘1 … ⌘9", "Overview, Projects, Targets, Real-time, Resilience, Kernel Trace, QNX Docs, AI Assistants, Setup"),
            ("⌘N", "New project"),
            ("⇧⌘N", "New target"),
            ("⇧⌘D", "Search the QNX documentation"),
            ("⌘?", "qMora Help"),
            ("⌘,", "Settings"),
        ]),
        ("Projects", [
            ("⌘B", "Build for QNX"),
            ("⌘R", "Build, copy to the target and run"),
            ("⌥⌘R", "Debug on the target"),
            ("⌘.", "Stop"),
            ("⌘S", "Save the open file"),
            ("⌘-click", "Go to the definition (also into QNX's headers)"),
            ("Click a line number", "Add or remove a breakpoint"),
        ]),
        ("Debugging", [
            ("⌃⌘Y", "Continue, or pause the running program"),
            ("F6", "Step over"),
            ("F7", "Step into"),
            ("F8", "Step out"),
            ("⌘.", "Stop debugging"),
        ]),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 14) {
                IconTile(symbol: "command", tint: Palette.slate, size: 44)
                Text("Keyboard Shortcuts").font(.system(size: 26, weight: .bold, design: .rounded))
            }
            ForEach(sections, id: \.0) { title, rows in
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).font(.headline).padding(.bottom, 8)
                    ForEach(rows, id: \.0) { key, action in
                        HStack(alignment: .firstTextBaseline) {
                            Text(key)
                                .font(.callout.monospaced().weight(.medium))
                                .frame(width: 170, alignment: .leading)
                            Text(action).foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6)
                    }
                }
                .card()
                .frame(maxWidth: 680, alignment: .leading)
            }
        }
        .padding(36)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
