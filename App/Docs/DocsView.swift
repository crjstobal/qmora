import SwiftUI
import WebKit

/// QNX Docs: ask a question or type a call's name, and read QNX's own pages from your SDP.
/// The search runs on this Mac, by keyword and by meaning, over the index built in AI Assistants.
struct DocsView: View {
    @Environment(Navigation.self) private var nav
    @Environment(AIModel.self) private var ai
    @State private var query = ""
    @State private var hits: [DocsIndex.Hit] = []
    @State private var searched = ""
    @State private var searchGeneration = 0
    @State private var isSearching = false
    @State private var reading: String?
    @State private var books: [(title: String, pages: Int, path: String)] = []
    @FocusState private var fieldFocused: Bool

    private let tint = Page.docs.tint

    var body: some View {
        Group {
            if searched.isEmpty && reading == nil {
                // Nothing searched yet: one scrolling page, like Overview.
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        searchField
                        switch ai.docs {
                        case .missing, .failed: buildPrompt.padding(.top, 40)
                        case .building(let done, let total): building(done, total)
                        default: start.padding(.top, 10)
                        }
                    }
                    .pageLayout(maxWidth: 1180)
                }
                .scrollIndicators(.never)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    searchField
                        .padding(.horizontal, 32)
                        .padding(.top, 14)
                    results
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .backdrop(tint)
        .sectionTitle("QNX Docs", help: .docsIndex)
        .task { ai.refresh() }
        // Again once the index is built from this page.
        .task(id: ai.docs) {
            books = await Task.detached { (try? DocsIndex.open().books(limit: 40)) ?? [] }.value
        }
        .onChange(of: nav.docsSearchID, initial: true) {
            guard !nav.docsQuery.isEmpty else { return }
            query = nav.docsQuery
            run()
        }
    }

    private var header: some View {
        PageHeader(title: "QNX Docs", symbol: Page.docs.symbol, tint: tint,
                   subtitle: "The 5,000 pages that came with your QNX SDP, searchable by keyword and by meaning, on this Mac.",
                   help: .docsIndex) {
            if case .ready(let line) = ai.docs {
                Label(line.components(separatedBy: ",").first ?? line, systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func building(_ done: Int, _ total: Int) -> some View {
        VStack(spacing: 12) {
            ProgressView(value: Double(done), total: Double(max(total, 1)))
                .frame(width: 320)
            Text("Indexing \(done) of \(total) pages…").foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 60)
    }

    // MARK: Search

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Ask anything, or type a name: MsgSend, pidin, “how do I restart a crashed driver?”", text: $query)
                .textFieldStyle(.plain)
                .focused($fieldFocused)
                .onSubmit(run)
            if isSearching { ProgressView().controlSize(.small) }
            if !query.isEmpty {
                Button { query = ""; searched = ""; hits = []; reading = nil; fieldFocused = true } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .font(.title3)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.cardSurface, in: .rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(fieldFocused ? tint.color.opacity(0.7) : .primary.opacity(0.08),
                                                                 lineWidth: fieldFocused ? 1.5 : 1))
    }

    private func run() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        isSearching = true
        searchGeneration += 1
        let generation = searchGeneration
        Task.detached(priority: .userInitiated) {
            let found = (try? DocsIndex.open().search(text, limit: 24)) ?? []
            await MainActor.run {
                // A newer search was started meanwhile: its results win.
                guard generation == searchGeneration else { return }
                hits = found
                searched = text
                isSearching = false
                reading = found.first?.path
            }
        }
    }

    // MARK: Start

    private static let suggestions = [
        "How do I restart a crashed driver?", "MsgSend", "Writing a resource manager",
        "Pulses or signals?", "Thread priorities and scheduling", "pidin", "Building a boot image", "slog2",
    ]

    /// The guides most worth reading first, in that order.
    private static let guides: [(String, String)] = [
        ("Getting Started with the QNX OS", "flag"),
        ("System Architecture", "square.stack.3d.up"),
        ("Programmer's Guide", "chevron.left.forwardslash.chevron.right"),
        ("Writing a Resource Manager", "externaldrive.connected.to.line.below"),
        ("C Library Reference", "books.vertical"),
        ("Utilities Reference", "terminal"),
        ("Building Embedded Systems", "shippingbox"),
        ("High Availability Framework Developer's Guide", "bolt.heart"),
        ("User's Guide", "person"),
        ("QNX OS System Security Guide", "lock.shield"),
    ]

    private var start: some View {
        VStack(alignment: .leading, spacing: 28) {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title: "Try asking", symbol: "text.bubble")
                FlowLayout(spacing: 8) {
                    ForEach(Self.suggestions, id: \.self) { text in
                        Button(text) { query = text; run() }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading(title: "Guides", symbol: "books.vertical")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 12)], spacing: 12) {
                    ForEach(Self.guides, id: \.0) { title, symbol in
                        if let book = books.first(where: { $0.title == title }) {
                            Button { searched = title; hits = []; reading = book.path } label: {
                                HStack(spacing: 12) {
                                    IconTile(symbol: symbol, tint: tint, size: 34)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                                        Text("\(book.pages) pages").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                                .card(padding: 12)
                                .hoverHighlight()
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var buildPrompt: some View {
        ContentUnavailableView {
            Label("The documentation index is not built yet", systemImage: "book")
        } description: {
            Text("qMora reads the documentation that came with your QNX SDP and builds a search index on this Mac. It takes a few minutes, once. Nothing leaves your Mac.")
        } actions: {
            Button("Build the Index") { ai.buildDocs() }
                .buttonStyle(.borderedProminent)
                .disabled(!FileManager.default.fileExists(atPath: Paths.sdp.path))
        }
    }

    // MARK: Results

    private var results: some View {
        HStack(alignment: .top, spacing: 16) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if !hits.isEmpty {
                        Text("\(hits.count) passages for “\(searched)”")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                    } else if !isSearching, reading == nil {
                        Text("Nothing found for “\(searched)”.").foregroundStyle(.secondary)
                    }
                    ForEach(Array(hits.enumerated()), id: \.offset) { _, hit in
                        HitRow(hit: hit, query: searched, isSelected: reading == hit.path, tint: tint) {
                            reading = hit.path
                        }
                    }
                }
                .padding(.bottom, 24)
            }
            .scrollIndicators(.never)
            .frame(width: hits.isEmpty ? 0 : 360)
            .opacity(hits.isEmpty ? 0 : 1)

            if let reading {
                DocReader(path: reading)
                    .clipShape(.rect(cornerRadius: 14))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            }
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 20)
    }
}

/// One passage found: the page, its section, and the passage with the query's words in bold.
private struct HitRow: View {
    let hit: DocsIndex.Hit
    let query: String
    let isSelected: Bool
    let tint: Tint
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(hit.title).font(.headline).lineLimit(2)
                if !hit.section.isEmpty, hit.section != hit.title {
                    Text(hit.section).font(.caption.weight(.medium)).foregroundStyle(tint.color).lineLimit(1)
                }
                Text(highlighted)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(isSelected ? tint.color.opacity(0.16) : Color.clear, in: .rect(cornerRadius: 12))
            .background(.cardSurface, in: .rect(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(isSelected ? tint.color.opacity(0.6) : .primary.opacity(0.06)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }

    private var highlighted: AttributedString {
        var text = AttributedString(hit.excerpt)
        let words = query.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init).filter { $0.count > 2 }
        for word in words {
            var range = text.startIndex..<text.endIndex
            while let found = text[range].range(of: word, options: .caseInsensitive) {
                text[found].inlinePresentationIntent = .stronglyEmphasized
                text[found].foregroundColor = .primary
                range = found.upperBound..<text.endIndex
            }
        }
        return text
    }
}

/// A page of QNX's documentation, as QNX wrote it: the HTML from the SDP, with its links.
struct DocReader: View {
    let path: String
    @State private var title = ""
    @State private var book = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "book.closed").foregroundStyle(.secondary)
                Text(book).foregroundStyle(.secondary).lineLimit(1)
                Image(systemName: "chevron.compact.right").foregroundStyle(.tertiary)
                Text(title).fontWeight(.semibold).lineLimit(1)
                Spacer()
                Button("Open in Browser", systemImage: "safari") {
                    NSWorkspace.shared.open(DocsIndex.source.appending(path: path))
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Open this page in your browser")
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .frame(height: 36)
            .background(.bar)
            HTMLPage(url: DocsIndex.source.appending(path: path), root: DocsIndex.source)
        }
        .task(id: path) {
            let info = try? DocsIndex.open().pageInfo(path)
            title = info?.title ?? ""
            book = info?.book ?? ""
        }
    }
}

/// A local HTML file in a web view, allowed to load its stylesheets and follow its links.
/// Links to the web open in the browser.
private struct HTMLPage: NSViewRepresentable {
    let url: URL
    let root: URL

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.setValue(false, forKey: "drawsBackground")
        view.navigationDelegate = context.coordinator
        view.allowsBackForwardNavigationGestures = true
        context.coordinator.requested = url
        view.loadFileURL(url, allowingReadAccessTo: root)
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        // Only a new page from outside reloads: a link followed inside the page stays.
        guard context.coordinator.requested?.standardizedFileURL != url.standardizedFileURL else { return }
        context.coordinator.requested = url
        view.loadFileURL(url, allowingReadAccessTo: root)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var requested: URL?

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if let url = action.request.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? "") {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}
