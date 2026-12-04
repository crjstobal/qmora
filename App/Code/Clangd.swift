import Foundation
import Observation

// clangd for QNX code: completion, go to definition and live errors in the editor.
//
// The QNX SDP has no macOS tools, but its headers are plain files in ~/qnx800. Apple's clangd
// (from Xcode or the Command Line Tools) reads them fine when told to compile for 64-bit ARM
// with QNX's macros instead of Linux's, and to use only QNX's system headers. qMora writes a
// compile_commands.json for each project in ~/.qmora/clangd, so the project folder stays clean.

/// One problem clangd found in a file. Lines and columns are 0-based UTF-16, as in LSP.
struct CodeIssue: Identifiable, Equatable, Sendable {
    enum Severity: Int, Sendable { case error = 1, warning, information, hint }
    let id = UUID()
    let severity: Severity
    let message: String
    let line: Int, character: Int
    let endLine: Int, endCharacter: Int

    static func == (a: CodeIssue, b: CodeIssue) -> Bool {
        a.severity == b.severity && a.message == b.message && a.line == b.line && a.character == b.character
            && a.endLine == b.endLine && a.endCharacter == b.endCharacter
    }
}

/// A completion clangd offers.
struct CompletionItem: Sendable {
    let label: String
    let insertText: String
    let filterText: String
    let detail: String?
    let documentation: String?
    let kind: Int
}

/// Where a symbol is defined.
struct SourceLocation: Sendable {
    let url: URL
    let line: Int, character: Int
}

// MARK: - Compile flags

enum QNXCompileFlags {
    /// The flags for a source file of a project, the way qcc would see it, for clang.
    static func arguments(for file: URL, in project: Project, includeDirs: [String], defines: [String]) -> [String] {
        let sdp = Paths.sdp.path
        let cpp = ["cpp", "cc", "cxx", "hpp"].contains(file.pathExtension.lowercased())
        var args = [cpp ? "clang++" : "clang",
                    "--target=aarch64-unknown-linux-gnu", // QNX 8 aarch64le: same ABI, Linux macros removed below
                    "-nostdlibinc"]                       // clang's own builtin headers, QNX's system headers
        if cpp { args += ["-std=gnu++17", "-isystem", sdp + "/target/qnx/usr/include/c++/v1"] }
        args += ["-isystem", sdp + "/target/qnx/usr/include",
                 "-D__QNXNTO__", "-D__QNX__=800", "-D__LITTLEENDIAN__",
                 "-DQNX_LIBM_BUILTINS", // libc++'s math traits use builtins instead of QNX's macros
                 "-U__linux__", "-U__linux", "-Ulinux", "-U__gnu_linux__",
                 "-I" + file.deletingLastPathComponent().path, "-I" + project.folder.path]
        let own = [file.deletingLastPathComponent().path, project.folder.path]
        args += includeDirs.filter { !own.contains($0) }.map { "-I" + $0 }
        args += defines.map { "-D" + $0 }
        args += ["-c", file.path]
        return args
    }

    /// Folders of the project that hold headers, and their parents (for `#include <dir/file.h>`).
    static func includeDirs(of project: Project) -> [String] {
        let skipped: Set<String> = [".git", "build", "images", "node_modules", "_archive"]
        var dirs: [String] = []
        var seen = Set<String>()
        guard let walker = FileManager.default.enumerator(at: project.folder, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var count = 0
        for case let url as URL in walker {
            count += 1
            if count > 5000 { break }
            let name = url.lastPathComponent
            if skipped.contains(name) || name.hasPrefix("nto-") || name.hasPrefix("aarch64") || name.hasPrefix("x86_64") {
                walker.skipDescendants(); continue
            }
            guard ["h", "hpp"].contains(url.pathExtension.lowercased()) else { continue }
            let folder = url.deletingLastPathComponent()
            for dir in [folder, folder.deletingLastPathComponent()] where dir.path.hasPrefix(project.folder.path) {
                if seen.insert(dir.path).inserted { dirs.append(dir.path) }
            }
        }
        return dirs
    }

    /// `-D` macros the project's Makefiles add (`CCFLAGS += -DSERVICE_NAME=\"qpp\"`). Values made
    /// of make variables can't be known here: strings become the macro's own name, others 1.
    static func defines(of project: Project) -> [String] {
        guard let walker = FileManager.default.enumerator(at: project.folder, includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { return [] }
        let pattern = /-D([A-Za-z_][A-Za-z0-9_]*)(=(\\?"[^"\s]*\\?"|\S+))?/
        var found: [String: String] = [:]
        var order: [String] = []
        for case let url as URL in walker {
            if walker.level > 3 { walker.skipDescendants(); continue }
            let name = url.lastPathComponent
            guard name == "Makefile" || name == "makefile" || url.pathExtension == "mk",
                  let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") where line.contains("FLAGS") && !line.trimmingCharacters(in: .whitespaces).hasPrefix("#") {
                for match in line.matches(of: pattern) {
                    let key = String(match.1)
                    let value: String
                    if let raw = match.3.map(String.init) {
                        if raw.contains("\"") { value = "\"\(key)\"" }
                        else if raw.contains("$") { value = "1" }
                        else { value = raw }
                    } else {
                        value = "1"
                    }
                    if found[key] == nil { order.append(key) }
                    found[key] = value
                }
            }
        }
        return order.map { "\($0)=\(found[$0]!)" }
    }

    /// Writes ~/.qmora/clangd/<project>/compile_commands.json and returns its folder.
    static func writeDatabase(for project: Project) throws -> URL {
        let folder = Paths.support.appending(path: "clangd/\(project.id)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let includes = includeDirs(of: project)
        let macros = defines(of: project)
        var sources: [URL] = []
        if let walker = FileManager.default.enumerator(at: project.folder, includingPropertiesForKeys: nil,
                                                       options: [.skipsHiddenFiles]) {
            for case let url as URL in walker {
                if ["build", ".git", "node_modules"].contains(url.lastPathComponent) { walker.skipDescendants(); continue }
                if ["c", "cpp", "cc", "cxx"].contains(url.pathExtension.lowercased()) { sources.append(url) }
                if sources.count >= 2000 { break }
            }
        }
        let entries: [[String: Any]] = sources.map { file in
            ["directory": file.deletingLastPathComponent().path,
             "file": file.path,
             "arguments": arguments(for: file, in: project, includeDirs: includes, defines: macros)]
        }
        let data = try JSONSerialization.data(withJSONObject: entries, options: [.prettyPrinted, .withoutEscapingSlashes])
        try data.write(to: folder.appending(path: "compile_commands.json"))
        return folder
    }
}

// MARK: - JSON-RPC over stdio

/// A language server process and the JSON-RPC framing (Content-Length headers) around it.
final class LSPConnection: @unchecked Sendable {
    enum Failure: LocalizedError {
        case stopped, server(String)
        var errorDescription: String? {
            switch self {
            case .stopped: "clangd stopped"
            case .server(let message): message
            }
        }
    }

    private let process = Process()
    private let toServer = Pipe()
    private let fromServer = Pipe()
    private let lock = NSLock()
    private var nextID = 1
    private var pending: [Int: CheckedContinuation<Data, Error>] = [:]
    private var buffer = Data()
    private var isStopped = false
    private let onNotification: @Sendable (String, Data) -> Void

    init(executable: URL, arguments: [String], onNotification: @escaping @Sendable (String, Data) -> Void) throws {
        self.onNotification = onNotification
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = toServer
        process.standardOutput = fromServer
        process.standardError = FileHandle.nullDevice
        fromServer.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; self?.failAll(); return }
            self?.receive(data)
        }
        process.terminationHandler = { [weak self] _ in self?.failAll() }
        try process.run()
    }

    /// Sends a request and returns the JSON of its result.
    func request(_ method: String, _ params: [String: Any]) async throws -> Data {
        let id: Int? = lock.withLock {
            guard !isStopped else { return nil }
            defer { nextID += 1 }
            return nextID
        }
        guard let id else { throw Failure.stopped }
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        return try await withCheckedThrowingContinuation { continuation in
            // clangd may have stopped since the id was taken: nothing would ever answer.
            let stopped = lock.withLock {
                if isStopped { return true }
                pending[id] = continuation
                return false
            }
            if stopped { continuation.resume(throwing: Failure.stopped); return }
            write(body)
        }
    }

    func notify(_ method: String, _ params: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": method, "params": params]) else { return }
        write(body)
    }

    func stop() {
        notify("exit", [:])
        try? toServer.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
        failAll()
    }

    private func write(_ body: Data) {
        var frame = Data("Content-Length: \(body.count)\r\n\r\n".utf8)
        frame.append(body)
        lock.lock()
        defer { lock.unlock() }
        guard !isStopped else { return }
        try? toServer.fileHandleForWriting.write(contentsOf: frame)
    }

    private func receive(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var messages: [[String: Any]] = []
        let separator = Data("\r\n\r\n".utf8)
        while let headerEnd = buffer.range(of: separator) {
            let header = String(decoding: buffer[buffer.startIndex..<headerEnd.lowerBound], as: UTF8.self)
            guard let lengthLine = header.split(separator: "\r\n").first(where: { $0.lowercased().hasPrefix("content-length:") }),
                  let length = Int(lengthLine.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) else {
                buffer.removeAll(); break
            }
            let start = headerEnd.upperBound
            guard buffer.distance(from: start, to: buffer.endIndex) >= length else { break }
            let end = buffer.index(start, offsetBy: length)
            if let object = try? JSONSerialization.jsonObject(with: buffer[start..<end]) as? [String: Any] {
                messages.append(object)
            }
            buffer.removeSubrange(buffer.startIndex..<end)
        }
        lock.unlock()
        for message in messages { handle(message) }
    }

    private func handle(_ message: [String: Any]) {
        let method = message["method"] as? String
        if let id = message["id"] as? Int, method == nil {
            lock.lock()
            let continuation = pending.removeValue(forKey: id)
            lock.unlock()
            if let error = message["error"] as? [String: Any] {
                continuation?.resume(throwing: Failure.server(error["message"] as? String ?? "clangd error"))
            } else {
                let result = message["result"] ?? NSNull()
                let data = (try? JSONSerialization.data(withJSONObject: result, options: .fragmentsAllowed)) ?? Data("null".utf8)
                continuation?.resume(returning: data)
            }
        } else if let method, let id = message["id"] {
            // A request from the server (progress tokens, configuration): accept it.
            if let body = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": NSNull()]) {
                write(body)
            }
            _ = method
        } else if let method {
            let params = message["params"] ?? NSNull()
            let data = (try? JSONSerialization.data(withJSONObject: params, options: .fragmentsAllowed)) ?? Data()
            onNotification(method, data)
        }
    }

    private func failAll() {
        lock.lock()
        isStopped = true
        let waiting = pending
        pending.removeAll()
        lock.unlock()
        for continuation in waiting.values { continuation.resume(throwing: Failure.stopped) }
    }
}

// MARK: - Session

/// clangd for one project: opens files, keeps them in sync, asks for completions and
/// definitions, and collects the problems it reports.
@MainActor @Observable
final class ClangdSession {
    enum State: Equatable {
        case starting, ready, unavailable(String), failed(String)
    }

    let projectID: String
    private(set) var state: State = .starting
    /// Problems per file, as clangd last reported them.
    private(set) var issues: [URL: [CodeIssue]] = [:]

    @ObservationIgnored private var connection: LSPConnection?
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var versions: [URL: Int] = [:]
    @ObservationIgnored private var typedWhileStarting: [URL: String] = [:]

    init(project: Project) {
        projectID = project.id
        startup = Task { await start(project) }
    }

    /// clangd from Xcode or the Command Line Tools, or Homebrew's LLVM.
    /// Looked up off the main thread (xcrun can take a moment). Known places first; xcrun only
    /// when developer tools are installed: on a Mac without them, /usr/bin/xcrun pops up the
    /// "install the command line developer tools" dialog.
    nonisolated static let executable: URL? = {
        for path in ["/Library/Developer/CommandLineTools/usr/bin/clangd",
                     "/Applications/Xcode.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clangd"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return URL(filePath: path)
        }
        let select = Process()
        select.executableURL = URL(filePath: "/usr/bin/xcode-select")
        select.arguments = ["-p"]
        select.standardOutput = FileHandle.nullDevice
        select.standardError = FileHandle.nullDevice
        let hasTools = (try? select.run()) != nil && { select.waitUntilExit(); return select.terminationStatus == 0 }()
        let xcrun = Process()
        let output = Pipe()
        xcrun.executableURL = URL(filePath: "/usr/bin/xcrun")
        xcrun.arguments = ["--find", "clangd"]
        xcrun.standardOutput = output
        xcrun.standardError = FileHandle.nullDevice
        if hasTools, (try? xcrun.run()) != nil {
            let data = output.fileHandleForReading.readDataToEndOfFile()
            xcrun.waitUntilExit()
            let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if xcrun.terminationStatus == 0, FileManager.default.isExecutableFile(atPath: path) { return URL(filePath: path) }
        }
        for path in ["/opt/homebrew/opt/llvm/bin/clangd", "/usr/local/opt/llvm/bin/clangd"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return URL(filePath: path)
        }
        return nil
    }()

    private func start(_ project: Project) async {
        guard FileManager.default.fileExists(atPath: Paths.sdp.appending(path: "target/qnx/usr/include").path) else {
            state = .unavailable("Install QNX SDP 8.0 in Setup: clangd reads its headers.")
            return
        }
        guard let executable = await Task.detached(priority: .userInitiated, operation: { Self.executable }).value else {
            state = .unavailable("clangd not found. Install Xcode or the Command Line Tools (xcode-select --install).")
            return
        }
        do {
            let database = try await Task.detached { try QNXCompileFlags.writeDatabase(for: project) }.value
            let connection = try LSPConnection(
                executable: executable,
                arguments: ["--compile-commands-dir=\(database.path)", "--background-index=false",
                            "--header-insertion=never", "--completion-style=detailed",
                            "--pch-storage=memory", "--log=error"]) { [weak self] method, data in
                Task { @MainActor in self?.notification(method, data) }
            }
            // Stopped while starting (another project was chosen): don't leave clangd behind.
            if Task.isCancelled { connection.stop(); return }
            self.connection = connection
            _ = try await connection.request("initialize", [
                "processId": ProcessInfo.processInfo.processIdentifier,
                "rootUri": project.folder.absoluteString,
                "capabilities": [
                    "textDocument": [
                        "completion": ["completionItem": ["snippetSupport": false, "documentationFormat": ["plaintext"]]],
                        "publishDiagnostics": ["relatedInformation": false],
                        "definition": [:],
                        "synchronization": ["didSave": false],
                    ],
                ],
            ])
            connection.notify("initialized", [:])
            state = .ready
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    func stop() {
        startup?.cancel()
        connection?.stop()
        connection = nil
    }

    // MARK: Documents

    func open(_ url: URL, text: String) {
        Task {
            await startup?.value
            guard let connection, state == .ready else { return }
            versions[url] = 1
            // Edits made while clangd was starting: open with the text as it is now.
            let current = typedWhileStarting.removeValue(forKey: url) ?? text
            connection.notify("textDocument/didOpen", ["textDocument": [
                "uri": url.absoluteString, "languageId": Self.languageID(url), "version": 1, "text": current,
            ]])
        }
    }

    func change(_ url: URL, text: String) {
        guard let connection, state == .ready, let version = versions[url] else {
            typedWhileStarting[url] = text
            return
        }
        versions[url] = version + 1
        connection.notify("textDocument/didChange", [
            "textDocument": ["uri": url.absoluteString, "version": version + 1],
            "contentChanges": [["text": text]],
        ])
    }

    func close(_ url: URL) {
        guard let connection, versions.removeValue(forKey: url) != nil else { return }
        connection.notify("textDocument/didClose", ["textDocument": ["uri": url.absoluteString]])
        issues[url] = nil
    }

    // MARK: Questions

    func completions(_ url: URL, line: Int, character: Int) async -> [CompletionItem] {
        guard let connection, versions[url] != nil,
              let data = try? await connection.request("textDocument/completion", [
                  "textDocument": ["uri": url.absoluteString],
                  "position": ["line": line, "character": character],
              ]),
              let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return [] }
        let list = (json as? [String: Any])?["items"] as? [[String: Any]] ?? json as? [[String: Any]] ?? []
        return list.prefix(200).compactMap { item in
            guard let label = (item["label"] as? String)?.trimmingCharacters(in: .whitespaces) else { return nil }
            let edit = (item["textEdit"] as? [String: Any])?["newText"] as? String
            let doc: String? = (item["documentation"] as? String)
                ?? ((item["documentation"] as? [String: Any])?["value"] as? String)
            return CompletionItem(label: label,
                                  insertText: edit ?? item["insertText"] as? String ?? label,
                                  filterText: item["filterText"] as? String ?? label,
                                  detail: item["detail"] as? String,
                                  documentation: doc,
                                  kind: item["kind"] as? Int ?? 1)
        }
    }

    func definition(_ url: URL, line: Int, character: Int) async -> [SourceLocation] {
        guard let connection, versions[url] != nil,
              let data = try? await connection.request("textDocument/definition", [
                  "textDocument": ["uri": url.absoluteString],
                  "position": ["line": line, "character": character],
              ]),
              let json = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return [] }
        let list = json as? [[String: Any]] ?? (json as? [String: Any]).map { [$0] } ?? []
        return list.compactMap { location in
            guard let uri = (location["uri"] ?? location["targetUri"]) as? String, let target = URL(string: uri),
                  let range = (location["range"] ?? location["targetSelectionRange"]) as? [String: Any],
                  let start = range["start"] as? [String: Any],
                  let line = start["line"] as? Int, let character = start["character"] as? Int else { return nil }
            return SourceLocation(url: target, line: line, character: character)
        }
    }

    // MARK: Notifications

    private func notification(_ method: String, _ data: Data) {
        guard method == "textDocument/publishDiagnostics",
              let params = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let uri = params["uri"] as? String, let url = URL(string: uri),
              let list = params["diagnostics"] as? [[String: Any]] else { return }
        issues[url.standardizedFileURL] = list.compactMap { item in
            // clangd's include-cleaner notes ("header not used directly") are noise here.
            if let code = item["code"] as? String, code.hasSuffix("-includes") { return nil }
            guard let range = item["range"] as? [String: Any],
                  let start = range["start"] as? [String: Any], let end = range["end"] as? [String: Any],
                  let message = item["message"] as? String else { return nil }
            return CodeIssue(severity: CodeIssue.Severity(rawValue: item["severity"] as? Int ?? 1) ?? .error,
                             message: message,
                             line: start["line"] as? Int ?? 0, character: start["character"] as? Int ?? 0,
                             endLine: end["line"] as? Int ?? 0, endCharacter: end["character"] as? Int ?? 0)
        }
        .sorted { ($0.line, $0.character) < ($1.line, $1.character) }
    }

    func issues(for url: URL) -> [CodeIssue] { issues[url.standardizedFileURL] ?? [] }

    private static func languageID(_ url: URL) -> String {
        ["cpp", "cc", "cxx", "hpp"].contains(url.pathExtension.lowercased()) ? "cpp" : "c"
    }
}
