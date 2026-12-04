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
            let ending = StreamEnding {
                splitter.flush()
                continuation.yield(.exit($0))
                continuation.finish()
            }
            let handle = pipe.fileHandleForReading
            // Everything is read here, in order; an empty read is the end of the output.
            handle.readabilityHandler = { handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    ending.outputEnded()
                } else {
                    splitter.append(data)
                }
            }
            process.terminationHandler = { finished in
                ending.processExited(finished.terminationStatus)
            }
            continuation.onTermination = { reason in
                // Stop the whole tree: `sh script` or `ssh` leave children (make, compilers) behind.
                if case .cancelled = reason, process.isRunning { Shell.terminateTree(process.processIdentifier) }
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

    /// Sends SIGTERM to a process and all its descendants, children first.
    static func terminateTree(_ pid: Int32) {
        for child in children(of: pid) { terminateTree(child) }
        kill(pid, SIGTERM)
    }

    private static func children(of pid: Int32) -> [Int32] {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-P", String(pid)]
        let pipe = Pipe()
        pgrep.standardOutput = pipe
        pgrep.standardError = FileHandle.nullDevice
        guard (try? pgrep.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        pgrep.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { Int32($0) }
    }

    /// Remote shell command that writes stdin to folder/name as an executable. It goes to a
    /// temporary file that is then renamed: writing over a program that is running fails with
    /// "text file busy" on QNX, renaming over it does not.
    static func installCommand(_ name: String, in folder: String) -> String {
        let path = quote("\(folder)/\(name)")
        let temporary = quote("\(folder)/.\(name).new")
        return "cat > \(temporary) && chmod +x \(temporary) && mv -f \(temporary) \(path)"
    }

    /// Single-quotes a value for /bin/sh.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// Finishes a stream once the process has exited and its output has ended. A grandchild that
/// keeps the pipe open (a backgrounded daemon) must not hold the exit back: after the exit,
/// the output gets two seconds more.
private final class StreamEnding: @unchecked Sendable {
    private let lock = NSLock()
    private var status: Int32?
    private var outputDone = false
    private var finished = false
    private let finish: @Sendable (Int32) -> Void

    init(finish: @escaping @Sendable (Int32) -> Void) { self.finish = finish }

    func outputEnded() {
        lock.lock(); outputDone = true; lock.unlock()
        finishIfReady(force: false)
    }

    func processExited(_ code: Int32) {
        lock.lock(); status = code; lock.unlock()
        finishIfReady(force: false)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [self] in finishIfReady(force: true) }
    }

    private func finishIfReady(force: Bool) {
        lock.lock()
        guard !finished, let status, outputDone || force else { lock.unlock(); return }
        finished = true
        lock.unlock()
        finish(status)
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
