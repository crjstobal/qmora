import Accelerate
import Foundation
import NaturalLanguage
import SQLite3

/// A local search index over the QNX documentation that ships with the SDP
/// (~/qnx800/target/qnx/usr/help, about 5,000 pages). Built on the user's Mac from their own
/// copy, so nothing of QNX's is redistributed, it works offline and it matches the installed
/// SDP version.
///
/// Each page is split into sections and chunks of about 900 characters. A chunk is stored
/// twice: in an SQLite FTS5 table (keyword search, good for names like MsgSend) and as a
/// vector from Apple's on-device NLContextualEmbedding (semantic search, good for questions).
/// A query runs both and merges the rankings (reciprocal rank fusion).
final class DocsIndex: @unchecked Sendable {
    static let file = Paths.support.appending(path: "docs/qnx-docs.sqlite")
    static var source: URL { Paths.sdp.appending(path: "target/qnx/usr/help/eclipse/plugins", directoryHint: .isDirectory) }
    static let schemaVersion = "1"

    struct Hit {
        let path: String
        let title: String
        let section: String
        let excerpt: String
    }

    private var db: OpaquePointer?
    private var vectors: [Int64: [Float]] = [:]

    private init(path: String, readOnly: Bool) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(path, &db, flags | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw InstallError.needsManualStep("Could not open the documentation index.")
        }
    }

    deinit { sqlite3_close(db) }

    static func open() throws -> DocsIndex {
        guard FileManager.default.fileExists(atPath: file.path) else {
            throw InstallError.needsManualStep("The QNX documentation index is not built yet. Open qMora > AI Assistants and build it (about 7 minutes, once).")
        }
        return try DocsIndex(path: file.path, readOnly: true)
    }

    static func statusLine() -> String {
        guard let index = try? DocsIndex(path: file.path, readOnly: true),
              FileManager.default.fileExists(atPath: file.path),
              let pages = index.scalar("SELECT COUNT(*) FROM pages"),
              let chunks = index.scalar("SELECT COUNT(*) FROM chunks") else {
            return "not built (qMora > AI Assistants)"
        }
        return "\(pages) pages, \(chunks) passages, built \(index.meta("built") ?? "?")"
    }

    // MARK: Searching

    func search(_ query: String, limit: Int) throws -> [Hit] {
        let candidates = 60
        var scores: [Int64: Double] = [:]
        // Keyword ranking. Each word is quoted, so FTS5 syntax in the query cannot break it.
        let words = query.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map { "\"\($0)\"" }
        if !words.isEmpty {
            let match = words.joined(separator: " OR ")
            for (rank, id) in ids("SELECT rowid FROM chunks_fts WHERE chunks_fts MATCH ? ORDER BY bm25(chunks_fts, 5.0, 3.0, 1.0) LIMIT \(candidates)",
                                  bind: match).enumerated() {
                scores[id, default: 0] += 1.0 / Double(60 + rank)
            }
        }
        // Semantic ranking.
        if let queryVector = Self.embed(query) {
            loadVectors()
            let ranked = vectors.map { ($0.key, Self.dot($0.value, queryVector)) }
                .sorted { $0.1 > $1.1 }
                .prefix(candidates)
            for (rank, item) in ranked.enumerated() {
                scores[item.0, default: 0] += 1.0 / Double(60 + rank)
            }
        }
        // Best chunks, at most two per page.
        var perPage: [String: Int] = [:]
        var hits: [Hit] = []
        for (id, _) in scores.sorted(by: { $0.value > $1.value }) {
            guard let hit = chunk(id) else { continue }
            if perPage[hit.path, default: 0] >= 2 { continue }
            perPage[hit.path, default: 0] += 1
            hits.append(hit)
            if hits.count == limit { break }
        }
        return hits
    }

    func page(_ path: String) throws -> String {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT title, book, text FROM pages WHERE path = ?", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, path, -1, Self.transient)
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw InstallError.needsManualStep("No documentation page \(path). Use a path from search_qnx_docs.")
        }
        return "\(Self.text(statement, 0)) (\(Self.text(statement, 1)))\n\n\(Self.text(statement, 2))"
    }

    private func chunk(_ id: Int64) -> Hit? {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT p.path, p.title, c.section, c.text FROM chunks c JOIN pages p ON p.id = c.page WHERE c.id = ?",
                           -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, id)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        let text = Self.text(statement, 3)
        let excerpt = text.count > 420 ? String(text.prefix(420)) + "…" : text
        return Hit(path: Self.text(statement, 0), title: Self.text(statement, 1), section: Self.text(statement, 2),
                   excerpt: excerpt.replacingOccurrences(of: "\n", with: " "))
    }

    private func loadVectors() {
        guard vectors.isEmpty else { return }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT id, vector FROM chunks WHERE vector IS NOT NULL", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = sqlite3_column_int64(statement, 0)
            guard let blob = sqlite3_column_blob(statement, 1) else { continue }
            let count = Int(sqlite3_column_bytes(statement, 1)) / MemoryLayout<Float>.size
            vectors[id] = Array(UnsafeBufferPointer(start: blob.assumingMemoryBound(to: Float.self), count: count))
        }
    }

    // MARK: Building

    /// Builds the index from the SDP's documentation into a temporary file, then swaps it in.
    /// `progress` gets (pages done, pages total).
    static func build(progress: @escaping @Sendable (Int, Int) -> Void) throws {
        let fm = FileManager.default
        let pages = htmlFiles()
        guard !pages.isEmpty else {
            throw InstallError.needsManualStep("No documentation found in ~/qnx800. Install the QNX SDP in Setup first.")
        }
        try Paths.ensure(file.deletingLastPathComponent())
        let temporary = file.deletingLastPathComponent().appending(path: "building.sqlite")
        try? fm.removeItem(at: temporary)
        let index = try DocsIndex(path: temporary.path, readOnly: false)
        try index.execute("""
            PRAGMA journal_mode = OFF; PRAGMA synchronous = OFF;
            CREATE TABLE meta (key TEXT PRIMARY KEY, value TEXT);
            CREATE TABLE pages (id INTEGER PRIMARY KEY, path TEXT UNIQUE, title TEXT, book TEXT, text TEXT);
            CREATE TABLE chunks (id INTEGER PRIMARY KEY, page INTEGER, section TEXT, text TEXT, vector BLOB);
            CREATE VIRTUAL TABLE chunks_fts USING fts5(title, section, text, tokenize = 'porter unicode61');
            BEGIN;
            """)
        let embedder = Embedder()
        for (number, url) in pages.enumerated() {
            if number % 25 == 0 { progress(number, pages.count) }
            guard let html = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let page = DocPage(html: html)
            guard !page.title.isEmpty, page.text.count > 40 else { continue }
            let path = String(url.path.dropFirst(source.path.count + 1))
            let pageID = try index.insertPage(path: path, title: page.title, book: page.book, text: page.text)
            for (section, text) in page.chunks() {
                let vector = embedder.vector("\(page.title). \(section). \(text)")
                try index.insertChunk(page: pageID, title: page.title, section: section, text: text, vector: vector)
            }
        }
        try index.execute("COMMIT;")
        try index.setMeta("built", ISO8601DateFormatter().string(from: Date()).prefix(10).description)
        try index.setMeta("schema", schemaVersion)
        try index.setMeta("embedding", embedder.name)
        progress(pages.count, pages.count)
        try? fm.removeItem(at: file)
        try fm.moveItem(at: temporary, to: file)
    }

    static func htmlFiles() -> [URL] {
        guard let walker = FileManager.default.enumerator(at: source, includingPropertiesForKeys: nil) else { return [] }
        var files: [URL] = []
        for case let url as URL in walker where url.pathExtension == "html" && url.path.contains("/com.qnx.doc.") {
            files.append(url)
        }
        return files.sorted { $0.path < $1.path }
    }

    private func insertPage(path: String, title: String, book: String, text: String) throws -> Int64 {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO pages (path, title, book, text) VALUES (?, ?, ?, ?)", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        for (i, value) in [path, title, book, text].enumerated() { sqlite3_bind_text(statement, Int32(i + 1), value, -1, Self.transient) }
        guard sqlite3_step(statement) == SQLITE_DONE else { throw InstallError.needsManualStep("Index write failed.") }
        return sqlite3_last_insert_rowid(db)
    }

    private func insertChunk(page: Int64, title: String, section: String, text: String, vector: [Float]?) throws {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO chunks (page, section, text, vector) VALUES (?, ?, ?, ?)", -1, &statement, nil)
        sqlite3_bind_int64(statement, 1, page)
        sqlite3_bind_text(statement, 2, section, -1, Self.transient)
        sqlite3_bind_text(statement, 3, text, -1, Self.transient)
        if let vector {
            vector.withUnsafeBytes { sqlite3_bind_blob(statement, 4, $0.baseAddress, Int32($0.count), Self.transient) }
        } else {
            sqlite3_bind_null(statement, 4)
        }
        guard sqlite3_step(statement) == SQLITE_DONE else { sqlite3_finalize(statement); throw InstallError.needsManualStep("Index write failed.") }
        sqlite3_finalize(statement)
        let id = sqlite3_last_insert_rowid(db)
        var fts: OpaquePointer?
        sqlite3_prepare_v2(db, "INSERT INTO chunks_fts (rowid, title, section, text) VALUES (?, ?, ?, ?)", -1, &fts, nil)
        sqlite3_bind_int64(fts, 1, id)
        for (i, value) in [title, section, text].enumerated() { sqlite3_bind_text(fts, Int32(i + 2), value, -1, Self.transient) }
        sqlite3_step(fts)
        sqlite3_finalize(fts)
    }

    // MARK: SQLite helpers

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
    }

    private func execute(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
            let message = error.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(error)
            throw InstallError.needsManualStep("Index error: \(message)")
        }
    }

    private func ids(_ sql: String, bind: String) -> [Int64] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, bind, -1, Self.transient)
        var result: [Int64] = []
        while sqlite3_step(statement) == SQLITE_ROW { result.append(sqlite3_column_int64(statement, 0)) }
        return result
    }

    private func scalar(_ sql: String) -> Int? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : nil
    }

    private func meta(_ key: String) -> String? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT value FROM meta WHERE key = ?", -1, &statement, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, key, -1, Self.transient)
        return sqlite3_step(statement) == SQLITE_ROW ? Self.text(statement, 0) : nil
    }

    private func setMeta(_ key: String, _ value: String) throws {
        try execute("INSERT OR REPLACE INTO meta (key, value) VALUES ('\(key)', '\(value.replacingOccurrences(of: "'", with: "''"))')")
    }

    // MARK: Vectors

    static func embed(_ text: String) -> [Float]? { Embedder().vector(text) }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }
}

/// Unit-length sentence vectors from Apple's on-device contextual embedding (mean of the
/// token vectors). Falls back to the static sentence embedding if the model is unavailable.
final class Embedder {
    private let contextual: NLContextualEmbedding?
    private let sentence: NLEmbedding?
    let name: String

    init() {
        if let model = NLContextualEmbedding(language: .english), model.hasAvailableAssets, (try? model.load()) != nil {
            contextual = model
            sentence = nil
            name = "NLContextualEmbedding english"
        } else {
            contextual = nil
            sentence = NLEmbedding.sentenceEmbedding(for: .english)
            name = "NLEmbedding sentence english"
        }
    }

    func vector(_ text: String) -> [Float]? {
        var sum: [Double]
        if let contextual, let result = try? contextual.embeddingResult(for: text, language: .english) {
            sum = Array(repeating: 0, count: contextual.dimension)
            var tokens = 0
            result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
                for i in 0..<min(vector.count, sum.count) { sum[i] += vector[i] }
                tokens += 1
                return true
            }
            guard tokens > 0 else { return nil }
        } else if let sentence, let vector = sentence.vector(for: text) {
            sum = vector
        } else {
            return nil
        }
        let length = sqrt(sum.reduce(0) { $0 + $1 * $1 })
        guard length > 0 else { return nil }
        return sum.map { Float($0 / length) }
    }
}

/// One documentation page, reduced to text with its sections.
struct DocPage {
    let title: String
    let book: String
    let text: String
    private let sections: [(String, String)]

    init(html: String) {
        title = Self.meta("DC.title", in: html) ?? Self.firstMatch(#"<title>([^<]*)</title>"#, in: html) ?? ""
        let subject = (Self.meta("DC.subject", in: html) ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        book = subject.count > 2 ? subject[2] : "QNX documentation"
        var body = html
        if let start = body.range(of: "<body") { body = String(body[start.lowerBound...]) }
        body = body.replacing(/<(script|style|nav)[\s\S]*?<\/\1>/, with: "")
        body = body.replacing(/<div class="(related-links|familylinks|navheader|navfooter)[\s\S]*?<\/div>/, with: "")
        // Split at headings; the text before the first one belongs to the page itself.
        var parts: [(String, String)] = []
        var current = ""
        var cursor = body.startIndex
        for match in body.matches(of: /<h[1-4][^>]*>([\s\S]*?)<\/h[1-4]>/) {
            parts.append((current, Self.plain(String(body[cursor..<match.range.lowerBound]))))
            current = Self.plain(String(match.output.1)).trimmingCharacters(in: CharacterSet(charactersIn: ": "))
            cursor = match.range.upperBound
        }
        parts.append((current, Self.plain(String(body[cursor...]))))
        let pageTitle = title
        let kept = parts.filter { !$0.1.isEmpty }.map { ($0.0 == pageTitle ? "" : $0.0, $0.1) }
        sections = kept
        text = kept.map { $0.0.isEmpty ? $0.1 : "\($0.0)\n\($0.1)" }.joined(separator: "\n\n")
    }

    /// Passages of about 900 characters, split at paragraph ends, each with its section name.
    func chunks(size: Int = 900) -> [(String, String)] {
        var result: [(String, String)] = []
        for (section, body) in sections {
            var chunk = ""
            for paragraph in body.split(separator: "\n") {
                if chunk.count + paragraph.count > size, !chunk.isEmpty {
                    result.append((section, chunk))
                    chunk = ""
                }
                chunk += (chunk.isEmpty ? "" : "\n") + paragraph
                while chunk.count > size * 2 {
                    result.append((section, String(chunk.prefix(size))))
                    chunk = String(chunk.dropFirst(size))
                }
            }
            if !chunk.trimmingCharacters(in: .whitespaces).isEmpty { result.append((section, chunk)) }
        }
        return result
    }

    private static func meta(_ name: String, in html: String) -> String? {
        firstMatch("<meta name=\"\(NSRegularExpression.escapedPattern(for: name))\" content=\"([^\"]*)\"", in: html).map(decode)
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let range = Range(match.range(at: 1), in: text) else { return nil }
        return String(text[range])
    }

    /// Tags out, block ends turned into line breaks, entities decoded, blank lines squeezed.
    private static func plain(_ html: String) -> String {
        var text = html.replacing(/<(br|\/p|\/li|\/tr|\/pre|\/div|\/dt|\/dd|\/h\d)[^>]*>/, with: "\n")
        text = text.replacing(/<[^>]+>/, with: "")
        text = decode(text)
        return text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.replacing(/[ \t]+/, with: " ").trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }

    private static func decode(_ text: String) -> String {
        var result = text
        for (entity, value) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
                                ("&nbsp;", " "), ("&#160;", " "), ("&mdash;", "-"), ("&ndash;", "-"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: entity, with: value)
        }
        return result
    }
}
