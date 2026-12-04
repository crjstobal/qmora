import Foundation
import Observation

/// Debugging a project's program on a QNX target: breakpoints, stepping, the call stack and
/// variables, from the editor.
///
/// The pieces, all from the QNX SDP:
///  • pdebug, QNX's debug agent, runs on the target (copied to ~/qmora/bin) on port 8001.
///    (Port 8000 belongs to qconn, the agent QNX's own IDE talks to.)
///  • ntoaarch64-gdb, QNX's GDB, runs in qMora's Linux container (the SDP has no macOS tools).
///  • An SSH tunnel from the Mac joins them: it listens on the Mac's side of the container's
///    private network (192.168.64.1, never the LAN) and ends at pdebug inside the target.
///    The same works for a real board reachable over SSH.
@MainActor @Observable
final class DebugModel: ConsoleSink {
    enum State: Equatable {
        case idle
        case starting(String)
        case running
        case paused
        case finished(String)
        case failed(String)
    }

    struct Frame: Identifiable, Equatable {
        let id: Int          // level
        let function: String
        let file: URL?
        let line: Int?
        let address: String
    }

    struct Variable: Identifiable, Equatable {
        let id: String
        let name: String
        let type: String?
        let value: String
    }

    private(set) var state: State = .idle
    private(set) var projectID: String?
    private(set) var program: String?
    private(set) var frames: [Frame] = []
    private(set) var selectedFrame = 0
    private(set) var variables: [Variable] = []
    private(set) var console: [ConsoleLine] = []
    /// Why the program last stopped, in words.
    private(set) var stopReason: String?
    /// Breakpoints by file path (1-based lines), kept between launches.
    private(set) var breakpoints: [String: Set<Int>] = [:]

    @ObservationIgnored private var session: GDBSession?
    @ObservationIgnored private var tunnel: Process?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var gdbNumbers: [String: Int] = [:]   // "path:line" → GDB breakpoint number
    /// Bumped for every session: records from an earlier GDB are ignored.
    @ObservationIgnored private var sessionGeneration = 0

    static let agentPort = 8001
    private static let breakpointsKey = "breakpoints"

    init() {
        if let saved = UserDefaults.standard.dictionary(forKey: Self.breakpointsKey) as? [String: [Int]] {
            breakpoints = saved.mapValues(Set.init)
        }
    }

    var isActive: Bool {
        switch state {
        case .starting, .running, .paused: true
        default: false
        }
    }

    /// The line the program is stopped at, for the editor.
    var currentLocation: (file: URL, line: Int)? {
        guard state == .paused, selectedFrame < frames.count,
              let file = frames[selectedFrame].file, let line = frames[selectedFrame].line else { return nil }
        return (file, line)
    }

    func append(_ text: String, _ style: ConsoleLine.Style) {
        if batcher.add(text, style) { ConsoleBatcher.scheduleFlush { [weak self] in self?.flushConsole() } }
    }

    @ObservationIgnored private var batcher = ConsoleBatcher()
    private func flushConsole() { batcher.flush(into: &console, limit: 4000) }

    // MARK: Breakpoints

    func breakpoints(in file: URL) -> Set<Int> { breakpoints[file.standardizedFileURL.path] ?? [] }

    func toggleBreakpoint(_ file: URL, line: Int) {
        let path = file.standardizedFileURL.path
        var lines = breakpoints[path] ?? []
        let adding = !lines.contains(line)
        if adding { lines.insert(line) } else { lines.remove(line) }
        breakpoints[path] = lines.isEmpty ? nil : lines
        UserDefaults.standard.set(breakpoints.mapValues { Array($0) }, forKey: Self.breakpointsKey)
        guard let session, isActive else { return }
        Task {
            if adding {
                try? await insert(path, line, in: session)
            } else if let number = gdbNumbers.removeValue(forKey: "\(path):\(line)") {
                _ = try? await session.send("-break-delete \(number)")
            }
        }
    }

    /// Lines were added or removed in a file: its breakpoints below the edit move with their code.
    func shiftBreakpoints(in file: URL, from old: String, to new: String) {
        let path = file.standardizedFileURL.path
        guard let lines = breakpoints[path], !lines.isEmpty else { return }
        let delta = new.utf8.count(where: { $0 == 0x0A }) - old.utf8.count(where: { $0 == 0x0A })
        guard delta != 0 else { return }
        let common = zip(old.utf8, new.utf8).prefix { $0 == $1 }.count
        let editLine = old.utf8.prefix(common).count(where: { $0 == 0x0A }) + 1
        let moved = Set(lines.map { $0 > editLine ? max(editLine, $0 + delta) : $0 })
        guard moved != lines else { return }
        breakpoints[path] = moved
        UserDefaults.standard.set(breakpoints.mapValues { Array($0) }, forKey: Self.breakpointsKey)
    }

    private func insert(_ path: String, _ line: Int, in session: GDBSession) async throws {
        let record = try await session.send("-break-insert -f \(Self.quote("\(path):\(line)"))")
        if let number = record.values["bkpt"]?["number"]?.int { gdbNumbers["\(path):\(line)"] = number }
    }

    // MARK: Session

    /// Builds `project` for debugging, copies it to its target and runs `program` under GDB.
    func start(_ project: Project, program: String, projects: ProjectsModel, targets: TargetsModel) {
        guard !isActive else { return }
        guard let target = targets.targets.first(where: { $0.id == project.targetID }) else {
            state = .failed("Choose a target for \(project.name) first.")
            return
        }
        console = []
        batcher.discardPending()
        frames = []
        variables = []
        stopReason = nil
        projectID = project.id
        self.program = program
        task = Task {
            do {
                guard let container = Paths.container else { throw InstallError.missingTool("Apple container") }
                state = .starting("Building \(project.name) with debug information…")
                try await projects.compile(project, into: self, debug: true)
                state = .starting("Waiting for \(target.name)…")
                try await projects.waitUntilReady(target, targets: targets, console: self)
                state = .starting("Copying \(project.name) to \(target.name)…")
                try await projects.upload(project, to: target, console: self)

                state = .starting("Starting QNX's debug agent (pdebug) on \(target.name)…")
                // pdebug stays running between sessions: copy it only when it is not listening yet.
                let listening = await Shell.run("/usr/bin/ssh", target.sshArguments("netstat -an | grep -q '[.]\(Self.agentPort) '"))
                if !listening.succeeded {
                    let pdebug = Paths.sdp.appending(path: "target/qnx/aarch64le/usr/bin/pdebug")
                    try await AgentPrograms.upload([pdebug], to: target, into: self)
                }
                let home = await Shell.run("/usr/bin/ssh", target.sshArguments(
                    "netstat -an | grep -q '[.]\(Self.agentPort) ' || (nohup \(AgentPrograms.remoteFolder)/pdebug \(Self.agentPort) >/tmp/pdebug.log 2>&1 &); sleep 0.5; pwd"))
                let remoteHome = home.output.split(separator: "\n").last.map(String.init) ?? "/data/home/root"

                state = .starting("Connecting GDB to \(target.name)…")
                for command in SDKContainer.prepareCommands(container: container) {
                    _ = await Shell.run(command.executable, command.arguments)
                }
                let gateway = try await Self.containerGateway(container)
                let port = 18001 + (target.sshPort - 2222)
                try await openTunnel(to: target, from: gateway, port: port)

                let binary = project.uploadList.first { $0.remote == program }?.local ?? project.buildFolder.appending(path: program)
                sessionGeneration += 1
                let generation = sessionGeneration
                let session = try GDBSession(container: container, binary: binary) { [weak model = self] record in
                    Task { @MainActor in
                        guard let model, model.sessionGeneration == generation else { return }
                        model.handle(record)
                    }
                }
                self.session = session
                try await session.send("-gdb-set confirm off")
                try await session.send("-gdb-set print pretty off")
                try await session.send("-target-select qnx \(gateway):\(port)")
                let remoteFolder = "\(remoteHome)/\(project.remoteFolder)"
                // -gdb-set keeps quotes as part of the value: the path goes as is (no spaces on the target).
                try await session.send("-gdb-set nto-executable \(remoteFolder)/\(program)")
                try await session.console("set nto-cwd \(remoteFolder)")
                gdbNumbers = [:]
                for (path, lines) in breakpoints where project.files.contains(where: { $0.standardizedFileURL.path == path }) {
                    for line in lines { try? await insert(path, line, in: session) }
                }
                append("$ \(program)   (on \(target.name), under GDB)", .step)
                state = .running
                try await session.send("-exec-run")
            } catch is CancellationError {
                stop()
            } catch {
                append(error.localizedDescription, .error)
                state = .failed(error.localizedDescription)
                session?.terminate()
                teardown()
            }
        }
    }

    /// Closes a finished session's panel.
    func dismiss() {
        guard !isActive else { return }
        state = .idle
        projectID = nil
    }

    func resume() { run("-exec-continue") }
    func stepOver() { run("-exec-next") }
    func stepInto() { run("-exec-step") }
    func stepOut() { run(selectedFrame + 1 < frames.count ? "-exec-finish" : "-exec-next") }

    func pause() {
        guard state == .running else { return }
        session?.interrupt()
    }

    /// Ends the session. The program is killed through GDB before the tunnel to pdebug closes:
    /// closed first, `kill` would never reach the target.
    func stop() {
        task?.cancel()
        let session = self.session
        let tunnel = self.tunnel
        let wasRunning = state == .running
        self.session = nil
        self.tunnel = nil
        sessionGeneration += 1
        if isActive { state = .finished("Stopped") }
        frames = []
        variables = []
        guard let session else { tunnel?.terminate(); return }
        Task {
            if wasRunning {
                session.interrupt()
                try? await Task.sleep(for: .milliseconds(400))
            }
            // If GDB does not answer within three seconds, ending it fails the pending `kill`.
            let deadline = Task {
                try await Task.sleep(for: .seconds(3))
                session.terminate()
            }
            _ = try? await session.console("kill")
            deadline.cancel()
            session.terminate()
            tunnel?.terminate()
        }
    }

    func selectFrame(_ level: Int) {
        guard state == .paused, level < frames.count, let session else { return }
        selectedFrame = level
        Task {
            _ = try? await session.send("-stack-select-frame \(level)")
            await loadVariables(session)
        }
    }

    private func run(_ command: String) {
        guard state == .paused, let session else { return }
        state = .running
        Task { try? await session.send(command) }
    }

    private func teardown() {
        session = nil
        tunnel?.terminate()
        tunnel = nil
        frames = []
        variables = []
    }

    // MARK: GDB events

    private func handle(_ record: MIRecord) {
        switch record.kind {
        case .target(let text):
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) where !line.isEmpty {
                append(line.trimmingCharacters(in: .init(charactersIn: "\r")), .program)
            }
        case .console(let text):
            let line = text.trimmingCharacters(in: .newlines)
            if !line.isEmpty && !line.hasPrefix("Loading ") { append(line, .console) }
        case .exec("running"):
            if isActive { state = .running }
        case .exec("stopped"):
            stopped(record.values)
        case .result("exit"):
            if isActive { state = .finished("The debugger stopped"); teardown() }
        default:
            break
        }
    }

    private func stopped(_ values: MIValue) {
        guard isActive else { return }
        let reason = values["reason"]?.string ?? ""
        if reason.hasPrefix("exited") {
            let code = values["exit-code"]?.string.flatMap { Int($0, radix: 8) } ?? 0
            let text = reason == "exited-signalled" ? "Killed by \(values["signal-name"]?.string ?? "a signal")" : "Exited with status \(code)"
            append(text, .step)
            state = .finished(text)
            session?.terminate()
            teardown()
            return
        }
        stopReason = switch reason {
        case "breakpoint-hit": "Breakpoint \(values["bkptno"]?.string ?? "")"
        case "end-stepping-range": "Stepped"
        case "function-finished": "Returned from function"
        case "signal-received":
            values["signal-name"]?.string == "0" ? "Paused" : "Signal \(values["signal-name"]?.string ?? "") (\(values["signal-meaning"]?.string ?? ""))"
        default: reason.isEmpty ? "Paused" : reason
        }
        state = .paused
        guard let session else { return }
        Task {
            if let record = try? await session.send("-stack-list-frames 0 40") {
                frames = (record.values["stack"]?.items ?? []).map { frame in
                    Frame(id: frame["level"]?.int ?? 0,
                          function: frame["func"]?.string ?? "??",
                          file: frame["fullname"]?.string.map { URL(filePath: $0) },
                          line: frame["line"]?.int,
                          address: frame["addr"]?.string ?? "")
                }
            }
            // Start on the first frame with source in the project: stopping inside a QNX
            // library (MsgReceive) shows the caller's line.
            selectedFrame = frames.firstIndex { $0.file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false } ?? 0
            if selectedFrame > 0 { _ = try? await session.send("-stack-select-frame \(selectedFrame)") }
            await loadVariables(session)
        }
    }

    private func loadVariables(_ session: GDBSession) async {
        guard let record = try? await session.send("-stack-list-variables --all-values") else { variables = []; return }
        variables = (record.values["variables"]?.items ?? []).map { item in
            let name = item["name"]?.string ?? "?"
            var value = item["value"]?.string ?? ""
            if value.count > 300 { value = String(value.prefix(300)) + "…" }
            return Variable(id: name, name: name, type: item["type"]?.string, value: value)
        }
    }

    // MARK: Plumbing

    /// The Mac's address on the container's private network (the container's default route).
    private static func containerGateway(_ container: String) async throws -> String {
        let result = await Shell.run(container, ["exec", SDKContainer.name, "cat", "/proc/net/route"])
        for line in result.output.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
            guard fields.count > 2, fields[1] == "00000000", let hex = UInt32(fields[2], radix: 16), hex != 0 else { continue }
            return (0..<4).map { String((hex >> (8 * $0)) & 0xFF) }.joined(separator: ".")
        }
        throw InstallError.needsManualStep("Could not find the build container's network. Is the container running?")
    }

    private func openTunnel(to target: TargetConfig, from address: String, port: Int) async throws {
        tunnel?.terminate()
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/ssh")
        var arguments = target.sshArguments()
        arguments.insert(contentsOf: ["-N", "-o", "ExitOnForwardFailure=yes",
                                      "-L", "\(address):\(port):127.0.0.1:\(Self.agentPort)"], at: 0)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        tunnel = process
        // Ready once the port answers.
        for _ in 0..<40 {
            try await Task.sleep(for: .milliseconds(150))
            if !process.isRunning { throw InstallError.needsManualStep("The SSH tunnel to \(target.name)'s debug agent did not open (port \(port) busy?).") }
            if Self.isListening(address, port) { return }
        }
        throw InstallError.needsManualStep("The SSH tunnel to \(target.name)'s debug agent did not open.")
    }

    /// Whether something listens there, found by trying to bind the port ourselves: connecting
    /// would open a debug session with pdebug through the tunnel.
    nonisolated private static func isListening(_ address: String, _ port: Int) -> Bool {
        let socket = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard socket >= 0 else { return false }
        defer { close(socket) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(UInt16(port).bigEndian)
        inet_pton(AF_INET, address, &addr.sin_addr)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result != 0 && errno == EADDRINUSE
    }

    static func quote(_ text: String) -> String { "\"\(text.replacingOccurrences(of: "\"", with: "\\\""))\"" }
}
