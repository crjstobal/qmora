import Foundation

// GDB's machine interface (GDB/MI), the protocol IDEs use to drive GDB.
//
// Each line GDB prints is one record:
//   12^done,stack=[frame={level="0",func="main",line="23"}]   result of command 12
//   *stopped,reason="breakpoint-hit",frame={...}              the program stopped
//   @"server: listening\r\n"                                  the program's own output
//   ~"Breakpoint 1, main () at server.c:23\n"                 what GDB would print in a terminal

/// A value in a GDB/MI record: a string, a tuple of named values, or a list.
indirect enum MIValue: Sendable {
    case string(String)
    case tuple([(String, MIValue)])
    case list([MIValue])

    subscript(key: String) -> MIValue? {
        switch self {
        case .tuple(let fields): return fields.first { $0.0 == key }?.1
        case .list(let items):
            // Lists of results (`[frame={…},frame={…}]`) come through as tuples of one field.
            for item in items { if case .tuple(let fields) = item, let match = fields.first(where: { $0.0 == key }) { return match.1 } }
            return nil
        case .string: return nil
        }
    }

    var string: String? { if case .string(let value) = self { value } else { nil } }
    var int: Int? { string.flatMap { Int($0) } }

    /// The items of a list; a list of `name={…}` results gives the `{…}` values.
    var items: [MIValue] {
        guard case .list(let items) = self else { return [] }
        return items.map { item in
            if case .tuple(let fields) = item, fields.count == 1, case .tuple = fields[0].1 { return fields[0].1 }
            return item
        }
    }
}

/// One line of GDB/MI output.
struct MIRecord: Sendable {
    enum Kind: Sendable {
        case result(String)        // ^done, ^running, ^error, ^connected, ^exit
        case exec(String)          // *stopped, *running
        case notify(String)        // =breakpoint-modified, =thread-created…
        case console(String)       // ~"…"
        case target(String)        // @"…" the program's output
        case log(String)           // &"…"
        case prompt                // (gdb)
    }
    let token: Int?
    let kind: Kind
    let values: MIValue

    static func parse(_ line: Substring) -> MIRecord? {
        var scanner = MIScanner(line)
        if line.hasPrefix("(gdb)") { return MIRecord(token: nil, kind: .prompt, values: .tuple([])) }
        let token = scanner.readToken()
        guard let marker = scanner.next() else { return nil }
        switch marker {
        case "~", "@", "&":
            let text = scanner.readCString() ?? ""
            let kind: Kind = marker == "~" ? .console(text) : marker == "@" ? .target(text) : .log(text)
            return MIRecord(token: token, kind: kind, values: .tuple([]))
        case "^", "*", "=":
            let name = scanner.readWord()
            var fields: [(String, MIValue)] = []
            while scanner.peek() == "," {
                _ = scanner.next()
                guard let field = scanner.readResult() else { break }
                fields.append(field)
            }
            let kind: Kind = marker == "^" ? .result(name) : marker == "*" ? .exec(name) : .notify(name)
            return MIRecord(token: token, kind: kind, values: .tuple(fields))
        default:
            return nil
        }
    }
}

/// Reads GDB/MI syntax: c-strings, tuples `{…}`, lists `[…]`, `name=value` results.
private struct MIScanner {
    private let chars: [Character]
    private var index = 0

    init(_ text: Substring) { chars = Array(text) }

    func peek() -> Character? { index < chars.count ? chars[index] : nil }
    mutating func next() -> Character? {
        guard index < chars.count else { return nil }
        defer { index += 1 }
        return chars[index]
    }

    mutating func readToken() -> Int? {
        var digits = ""
        while let c = peek(), c.isNumber { digits.append(c); index += 1 }
        return Int(digits)
    }

    mutating func readWord() -> String {
        var word = ""
        while let c = peek(), c != ",", c != "=", c != "}", c != "]" { word.append(c); index += 1 }
        return word
    }

    /// A C string as GDB writes it. Bytes outside ASCII come as octal escapes (\\303\\251 for é):
    /// they are gathered as bytes and decoded as UTF-8 at the end.
    mutating func readCString() -> String? {
        guard next() == "\"" else { return nil }
        var bytes: [UInt8] = []
        while let c = next() {
            if c == "\"" { return String(decoding: bytes, as: UTF8.self) }
            if c == "\\", let escaped = next() {
                switch escaped {
                case "n": bytes.append(0x0A)
                case "t": bytes.append(0x09)
                case "r": bytes.append(0x0D)
                case "e": bytes.append(0x1B)
                case "a": bytes.append(0x07)
                case "b": bytes.append(0x08)
                case "f": bytes.append(0x0C)
                case "v": bytes.append(0x0B)
                case "0"..."7":
                    var value = Int(String(escaped))!
                    for _ in 0..<2 {
                        guard let digit = peek(), let octal = Int(String(digit)), octal < 8 else { break }
                        value = value * 8 + octal
                        index += 1
                    }
                    bytes.append(UInt8(truncatingIfNeeded: value))
                default: bytes.append(contentsOf: Array(String(escaped).utf8))
                }
            } else {
                bytes.append(contentsOf: Array(String(c).utf8))
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    mutating func readResult() -> (String, MIValue)? {
        let name = readWord()
        guard next() == "=", let value = readValue() else { return nil }
        return (name, value)
    }

    mutating func readValue() -> MIValue? {
        switch peek() {
        case "\"": return readCString().map(MIValue.string)
        case "{":
            _ = next()
            var fields: [(String, MIValue)] = []
            while let c = peek(), c != "}" {
                if c == "," { _ = next(); continue }
                guard let field = readResult() else { return nil }
                fields.append(field)
            }
            _ = next()
            return .tuple(fields)
        case "[":
            _ = next()
            var items: [MIValue] = []
            while let c = peek(), c != "]" {
                if c == "," { _ = next(); continue }
                if c == "\"" || c == "{" || c == "[" {
                    guard let value = readValue() else { return nil }
                    items.append(value)
                } else {
                    guard let field = readResult() else { return nil }
                    items.append(.tuple([field]))
                }
            }
            _ = next()
            return .list(items)
        default:
            return nil
        }
    }
}

/// QNX's GDB (ntoaarch64-gdb) running in qMora's Linux container, driven over GDB/MI.
/// It runs in synchronous mode: commands sent while the program runs wait until it stops,
/// and Pause is a SIGINT to GDB itself (the way a terminal's ⌃C works). Asynchronous mode
/// loses the program over QNX's debug agent, and signals sent to the program would cut
/// its blocking kernel calls (MsgReceive returns EINTR).
final class GDBSession: @unchecked Sendable {
    enum Failure: LocalizedError {
        case stopped, gdb(String)
        var errorDescription: String? {
            switch self {
            case .stopped: "The debugger stopped."
            case .gdb(let message): message
            }
        }
    }

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let lock = NSLock()
    private var nextToken = 1
    private var pending: [Int: CheckedContinuation<MIRecord, Error>] = [:]
    private var buffer = Data()
    private var finished = false
    private let onRecord: @Sendable (MIRecord) -> Void
    private let container: String
    /// Inside the container, where GDB writes its process ID (for Pause).
    static let pidFile = "/tmp/qmora-gdb.pid"

    init(container: String, binary: URL, onRecord: @escaping @Sendable (MIRecord) -> Void) throws {
        self.container = container
        self.onRecord = onRecord
        let script = """
            source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
            echo $$ > \(Self.pidFile)
            exec ntoaarch64-gdb --interpreter=mi3 -q -nx \(Shell.quote(binary.path))
            """
        process.executableURL = URL(filePath: container)
        process.arguments = ["exec", "-i", "-e", "HOME=\(Paths.home.path)", SDKContainer.name, "/bin/bash", "-c", script]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; self?.failAll(); return }
            self?.receive(data)
        }
        process.terminationHandler = { [weak self] _ in self?.failAll() }
        try process.run()
    }

    /// Sends an MI command and waits for its result record (^done, ^running, ^error…).
    @discardableResult
    func send(_ command: String) async throws -> MIRecord {
        let token: Int? = lock.withLock {
            guard !finished else { return nil }
            defer { nextToken += 1 }
            return nextToken
        }
        guard let token else { throw Failure.stopped }
        let record = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<MIRecord, Error>) in
            // GDB may have ended between taking the token and getting here: nothing would answer.
            let ended = lock.withLock {
                if finished { return true }
                pending[token] = continuation
                return false
            }
            if ended { continuation.resume(throwing: Failure.stopped); return }
            write("\(token)\(command)\n")
        }
        if case .result("error") = record.kind { throw Failure.gdb(record.values["msg"]?.string ?? "GDB error") }
        return record
    }

    /// A console command (`upload`, `set nto-cwd …`) through MI.
    @discardableResult
    func console(_ command: String) async throws -> MIRecord {
        let quoted = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return try await send("-interpreter-exec console \"\(quoted)\"")
    }

    /// Stops the running program: SIGINT to GDB, which asks QNX's debug agent to stop it.
    func interrupt() {
        let interrupt = Process()
        interrupt.executableURL = URL(filePath: container)
        interrupt.arguments = ["exec", SDKContainer.name, "/bin/bash", "-c", "kill -INT $(cat \(Self.pidFile))"]
        interrupt.standardOutput = FileHandle.nullDevice
        interrupt.standardError = FileHandle.nullDevice
        try? interrupt.run()
    }

    func terminate() {
        write("-gdb-exit\n")
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [process] in
            if process.isRunning { process.terminate() }
        }
    }

    private func write(_ text: String) {
        lock.withLock {
            guard !finished else { return }
            try? input.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        }
    }

    private func receive(_ data: Data) {
        var records: [MIRecord] = []
        lock.withLock {
            buffer.append(data)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                if let record = MIRecord.parse(Substring(line.trimmingCharacters(in: .init(charactersIn: "\r")))) {
                    records.append(record)
                } else if !line.isEmpty {
                    records.append(MIRecord(token: nil, kind: .log(line + "\n"), values: .tuple([])))
                }
            }
        }
        for record in records {
            if let token = record.token, case .result = record.kind {
                let continuation = lock.withLock { pending.removeValue(forKey: token) }
                continuation?.resume(returning: record)
            }
            onRecord(record)
        }
    }

    private func failAll() {
        let waiting: [CheckedContinuation<MIRecord, Error>] = lock.withLock {
            finished = true
            defer { pending.removeAll() }
            return Array(pending.values)
        }
        for continuation in waiting { continuation.resume(throwing: Failure.stopped) }
        onRecord(MIRecord(token: nil, kind: .result("exit"), values: .tuple([])))
    }
}
