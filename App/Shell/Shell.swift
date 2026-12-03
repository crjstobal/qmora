import Foundation

/// Runs command-line tools for the app.
enum Shell {
    struct Result: Sendable {
        let status: Int32
        let output: String
        var succeeded: Bool { status == 0 }
    }

    enum Event: Sendable {
        case line(String)
        case exit(Int32)
    }

    /// Runs an executable and returns its combined output once it finishes. For quick checks.
    static func run(_ executable: String, _ arguments: [String] = [],
                    environment: [String: String]? = nil, input: URL? = nil) async -> Result {
        var lines: [String] = []
        var status: Int32 = -1
        for await event in stream(executable, arguments, environment: environment, input: input) {
            switch event {
            case .line(let line): lines.append(line)
            case .exit(let code): status = code
            }
        }
        return Result(status: status, output: lines.joined(separator: "\n"))
    }

    /// Runs an executable and yields its output line by line, in order, then its exit status.
    /// Carriage returns count as line breaks so progress bars show up as they change.
    /// Cancelling the consuming task terminates the process. `input`, if given, is fed to stdin.
    static func stream(_ executable: String, _ arguments: [String] = [],
                       environment: [String: String]? = nil,
                       directory: URL? = nil,
                       input: URL? = nil) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            if let environment {
                process.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
            }
            if let directory { process.currentDirectoryURL = directory }
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            if let input, let file = try? FileHandle(forReadingFrom: input) {
                process.standardInput = file
            } else {
                process.standardInput = FileHandle.nullDevice
            }

            let splitter = LineSplitter { continuation.yield(.line($0)) }
            let handle = pipe.fileHandleForReading
            handle.readabilityHandler = { handle in
                let data = handle.availableData
                if !data.isEmpty { splitter.append(data) }
            }
            process.terminationHandler = { finished in
                handle.readabilityHandler = nil
                splitter.append(handle.readDataToEndOfFile())
                splitter.flush()
                continuation.yield(.exit(finished.terminationStatus))
                continuation.finish()
            }
            continuation.onTermination = { reason in
                if case .cancelled = reason, process.isRunning { process.terminate() }
            }
            do {
                try process.run()
            } catch {
                continuation.yield(.line(error.localizedDescription))
                continuation.yield(.exit(-1))
                continuation.finish()
            }
        }
    }

    /// First existing path among candidates, for tools that live in different places
    /// depending on how they were installed (Homebrew, pkg installer...).
    static func locate(_ candidates: [String]) -> String? {
        candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Single-quotes a value for /bin/sh.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Turns chunks of bytes into whole lines. Called from the pipe's background queue.
private final class LineSplitter: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private let emit: @Sendable (String) -> Void

    init(emit: @escaping @Sendable (String) -> Void) { self.emit = emit }

    func append(_ data: Data) {
        lock.lock(); defer { lock.unlock() }
        buffer.append(data)
        while let index = buffer.firstIndex(where: { $0 == 0x0A || $0 == 0x0D }) {
            let line = buffer[buffer.startIndex..<index]
            buffer.removeSubrange(buffer.startIndex...index)
            if !line.isEmpty { emit(String(decoding: line, as: UTF8.self)) }
        }
    }

    func flush() {
        lock.lock(); defer { lock.unlock() }
        if !buffer.isEmpty { emit(String(decoding: buffer, as: UTF8.self)) }
        buffer.removeAll()
    }
}
