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
    /// Every chunk's vector, one row each, in one block of memory (32k × 512 floats), and the
    /// chunk id of each row. Ranking is then one matrix-vector product.
    private var vectorIDs: [Int64] = []
    private var vectorMatrix: [Float] = []
    private var dimension = 0
    /// Queries are embedded with the model that built the index, kept loaded between searches.
    private var queryEmbedder: Embedder?

    private init(path: String, readOnly: Bool) throws {
        let flags = readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)
        guard sqlite3_open_v2(path, &db, flags | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            throw InstallError.needsManualStep("Could not open the documentation index.")
        }
    }

    deinit { sqlite3_close(db) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: (modified: Date, index: DocsIndex)?

    /// The index, kept open (with its vectors in memory) until the file changes.
    static func open() throws -> DocsIndex {
        guard let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else {
            throw InstallError.needsManualStep("The QNX documentation index is not built yet. Open qMora > AI Assistants and build it (a few minutes, once).")
        }
        lock.lock(); defer { lock.unlock() }
        if let cached, cached.modified == modified { return cached.index }
        let index = try DocsIndex(path: file.path, readOnly: true)
        cached = (modified, index)
        return index
    }

    nonisolated(unsafe) private static var cachedStatus: (modified: Date, line: String)?

    /// "N pages, M passages, built …". Counted at build time; counting 32k rows each time a
    /// page appears was slow.
    static func statusLine() -> String {
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        lock.lock(); defer { lock.unlock() }
        if let modified, let cachedStatus, cachedStatus.modified == modified { return cachedStatus.line }
        guard let modified, let index = try? DocsIndex(path: file.path, readOnly: true),
              let pages = index.meta("pages").flatMap(Int.init) ?? index.scalar("SELECT COUNT(*) FROM pages"),
              let chunks = index.meta("chunks").flatMap(Int.init) ?? index.scalar("SELECT COUNT(*) FROM chunks") else {
            return "not built (qMora > AI Assistants)"
        }
        let line = "\(pages) pages, \(chunks) passages, built \(index.meta("built") ?? "?")"
        cachedStatus = (modified, line)
        return line
    }

    // MARK: Searching

    private let searchLock = NSLock()

    /// Search results, and whether any page contains the query's words at all.
    func search(_ query: String, limit: Int) throws -> [Hit] { try searchWithMatch(query, limit: limit).hits }

    func searchWithMatch(_ query: String, limit: Int) throws -> (hits: [Hit], keywordMatch: Bool) {
        searchLock.lock(); defer { searchLock.unlock() }
        let candidates = 60
        var scores: [Int64: Double] = [:]
        // Keyword ranking. Each word is quoted, so FTS5 syntax in the query cannot break it.
        let words = query.split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map { "\"\($0)\"" }
        var keywordIDs: [Int64] = []
        if !words.isEmpty {
            let match = words.joined(separator: words.count <= 2 ? " AND " : " OR ")
            keywordIDs = ids("SELECT rowid FROM chunks_fts WHERE chunks_fts MATCH ? ORDER BY bm25(chunks_fts, 5.0, 3.0, 1.0) LIMIT \(candidates)",
                             bind: match)
        }
        // A name or two (MsgSend, pidin): exact matches lead and meaning only fills in.
        // A question: both count the same.
        let short = words.count <= 2
        let semanticWeight = short && !keywordIDs.isEmpty ? 0.25 : 1.0
        for (rank, id) in keywordIDs.enumerated() {
            scores[id, default: 0] += 1.0 / Double(60 + rank)
        }
        // Ranking by meaning only works with the model that built the index: another model's
        // vectors have the same length but mean nothing to it.
        if queryEmbedder == nil { queryEmbedder = Embedder() }
        if let embedder = queryEmbedder, embedder.name == meta("embedding"), let queryVector = embedder.vector(query) {
            loadVectors()
            for (rank, row) in topRows(for: queryVector, count: candidates).enumerated() {
                scores[vectorIDs[row], default: 0] += semanticWeight / Double(60 + rank)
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
        return (hits, !keywordIDs.isEmpty)
    }

    /// The books in the index, largest first, each with its "About this guide" page (or its first).
    func books(limit: Int) -> [(title: String, pages: Int, path: String)] {
        var statement: OpaquePointer?
        let sql = """
            SELECT book, COUNT(*), COALESCE(MAX(CASE WHEN path LIKE '%/topic/about.html' THEN path END), MIN(path))
            FROM pages WHERE book != '' GROUP BY book ORDER BY 2 DESC LIMIT \(limit)
            """
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        var books: [(String, Int, String)] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            books.append((Self.text(statement, 0), Int(sqlite3_column_int64(statement, 1)), Self.text(statement, 2)))
        }
        return books
    }

    /// The page's title and book, for the reader's header.
    func pageInfo(_ path: String) -> (title: String, book: String)? {
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT title, book FROM pages WHERE path = ?", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, path, -1, Self.transient)
        guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
        return (Self.text(statement, 0), Self.text(statement, 1))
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
        guard vectorIDs.isEmpty else { return }
        var statement: OpaquePointer?
        sqlite3_prepare_v2(db, "SELECT id, vector FROM chunks WHERE vector IS NOT NULL", -1, &statement, nil)
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let blob = sqlite3_column_blob(statement, 1) else { continue }
            let count = Int(sqlite3_column_bytes(statement, 1)) / MemoryLayout<Float>.size
            if dimension == 0 { dimension = count }
            guard count == dimension else { continue }
            vectorIDs.append(sqlite3_column_int64(statement, 0))
            vectorMatrix.append(contentsOf: UnsafeBufferPointer(start: blob.assumingMemoryBound(to: Float.self), count: count))
        }
    }

    /// Rows of the vector matrix closest to `query`, best first.
    private func topRows(for query: [Float], count: Int) -> [Int] {
        let rows = vectorIDs.count
        guard rows > 0, query.count == dimension else { return [] }
        var scores = [Float](repeating: 0, count: rows)
        vDSP_mmul(vectorMatrix, 1, query, 1, &scores, 1, vDSP_Length(rows), 1, vDSP_Length(dimension))
        return Array(scores.indices.sorted { scores[$0] > scores[$1] }.prefix(count))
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
        Embedder.downloadModelIfNeeded()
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
        // Parsing and embedding run on several cores, each with its own model instance; the
        // database is written from this thread only.
        struct Parsed { let path: String; let page: DocPage; let chunks: [(String, String, [Float]?)] }
        let workers = max(2, min(8, ProcessInfo.processInfo.activeProcessorCount - 2))
        let batchSize = 48
        var embedderName = ""
        var done = 0
        for batchStart in stride(from: 0, to: pages.count, by: batchSize) {
            let batch = Array(pages[batchStart..<min(batchStart + batchSize, pages.count)])
            let results = ParsedBox<Parsed>(count: batch.count)
            DispatchQueue.concurrentPerform(iterations: workers) { worker in
                let embedder = Embedder.forThread()
                if worker == 0 { results.note(embedder.name) }
                for i in stride(from: worker, to: batch.count, by: workers) {
                    guard let html = try? String(contentsOf: batch[i], encoding: .utf8) else { continue }
                    let page = DocPage(html: html)
                    guard !page.title.isEmpty, page.text.count > 40 else { continue }
                    let chunks = page.chunks().map { section, text in
                        (section, text, embedder.vector("\(page.title). \(section). \(text)"))
                    }
                    results.set(i, Parsed(path: String(batch[i].path.dropFirst(source.path.count + 1)), page: page, chunks: chunks))
                }
            }
            embedderName = results.noteValue ?? embedderName
            for case let parsed? in results.items {
                let pageID = try index.insertPage(path: parsed.path, title: parsed.page.title, book: parsed.page.book, text: parsed.page.text)
                for (section, text, vector) in parsed.chunks {
                    try index.insertChunk(page: pageID, title: parsed.page.title, section: section, text: text, vector: vector)
                }
            }
            done += batch.count
            progress(done, pages.count)
        }
        try index.execute("COMMIT;")
        try index.setMeta("built", ISO8601DateFormatter().string(from: Date()).prefix(10).description)
        try index.setMeta("schema", schemaVersion)
        try index.setMeta("embedding", embedderName)
        try index.setMeta("pages", String(index.scalar("SELECT COUNT(*) FROM pages") ?? 0))
        try index.setMeta("chunks", String(index.scalar("SELECT COUNT(*) FROM chunks") ?? 0))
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
            _ = vector.withUnsafeBytes { sqlite3_bind_blob(statement, 4, $0.baseAddress, Int32($0.count), Self.transient) }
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

/// Results filled in by concurrent workers, one slot each.
private final class ParsedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var items: [T?]
    private(set) var noteValue: String?
    init(count: Int) { items = Array(repeating: nil, count: count) }
    func set(_ index: Int, _ value: T) { lock.lock(); items[index] = value; lock.unlock() }
    func note(_ value: String) { lock.lock(); noteValue = value; lock.unlock() }
}

/// Unit-length sentence vectors from Apple's on-device contextual embedding (mean of the
/// token vectors). Falls back to the static sentence embedding if the model is unavailable.
final class Embedder {
    /// One embedder per thread: the model is not shared across threads.
    static func forThread() -> Embedder {
        let key = "qmora.embedder"
        if let existing = Thread.current.threadDictionary[key] as? Embedder { return existing }
        let embedder = Embedder()
        Thread.current.threadDictionary[key] = embedder
        return embedder
    }

    private let contextual: NLContextualEmbedding?
    private let sentence: NLEmbedding?
    let name: String

    /// The contextual model's assets are downloaded by macOS on request. Without them the index
    /// would be built with the fallback model: ask (and wait up to two minutes) first.
    static func downloadModelIfNeeded() {
        guard let model = NLContextualEmbedding(language: .english), !model.hasAvailableAssets else { return }
        let done = DispatchSemaphore(value: 0)
        model.requestAssets { _, _ in done.signal() }
        _ = done.wait(timeout: .now() + 120)
    }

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
            let dimension = sum.count
            result.enumerateTokenVectors(in: text.startIndex..<text.endIndex) { vector, _ in
                guard vector.count == dimension else { return true }
                vDSP_vaddD(sum, 1, vector, 1, &sum, 1, vDSP_Length(dimension))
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
