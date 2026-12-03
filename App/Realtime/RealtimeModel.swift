import Foundation

/// The Real-time area: runs qmora-rt (and optionally qmora-load) on a target and keeps what
/// they report. See Agent/src for the programs themselves.
@MainActor @Observable
final class RealtimeModel: ConsoleSink {
    enum State: Equatable {
        case idle
        case preparing(String)
        case measuring
        case failed(String)

        var isActive: Bool {
            switch self {
            case .preparing, .measuring: true
            default: false
            }
        }
    }

    /// One report window from qmora-rt (a quarter of a second).
    struct Window: Identifiable {
        let id: Int
        /// Seconds since measuring started.
        let time: Double
        let count: Int
        let averageNS: Int
        let worstNS: Int
        let missed: Int
        let buckets: [Int]
        let phase: Int
    }

    /// A stretch of time with one setting: one row in the results.
    struct Phase: Identifiable {
        let id: Int
        let priority: Int
        let load: Bool
        let start: Double
        var end: Double?
        var count = 0
        var missed = 0
        var totalNS = 0.0
        var bestNS = Int.max
        var worstNS = 0
        var buckets = Array(repeating: 0, count: RealtimeModel.bucketTitles.count)

        var averageNS: Int { count > 0 ? Int(totalNS / Double(count)) : 0 }
        var missedFraction: Double { count > 0 ? Double(missed) / Double(count) : 0 }

        /// The histogram bound that 99 % of responses stay under. Unlike the worst case, a
        /// single hiccup of the emulator does not move it.
        var p99: String {
            guard count > 0 else { return "–" }
            var seen = 0
            for (index, value) in buckets.enumerated() {
                seen += value
                if Double(seen) >= Double(count) * 0.99 { return RealtimeModel.bucketBounds[index] }
            }
            return RealtimeModel.bucketBounds.last ?? "–"
        }
        var p99Late: Bool {
            guard count > 0 else { return false }
            let onTime = buckets.prefix(RealtimeModel.firstLateBucket).reduce(0, +)
            return Double(onTime) < Double(count) * 0.99
        }

        mutating func add(_ window: Window, minimumNS: Int) {
            guard window.count > 0 else { return }
            count += window.count
            missed += window.missed
            totalNS += Double(window.averageNS) * Double(window.count)
            bestNS = min(bestNS, minimumNS)
            worstNS = max(worstNS, window.worstNS)
            for (index, value) in window.buckets.enumerated() where index < buckets.count {
                buckets[index] += value
            }
        }
    }

    /// A row of `pidin` output: one thread on the target.
    struct ThreadRow: Identifiable, Hashable {
        let pid: String
        let tid: String
        let process: String
        let thread: String
        let priority: String
        let state: String
        let cpu: String
        var id: String { "\(pid)/\(tid)" }

        /// Priority without the policy letter (f = FIFO, r = round-robin, o = other).
        var priorityNumber: Int { Int(priority.filter(\.isNumber)) ?? 0 }
        var policy: String {
            switch priority.last {
            case "f": "FIFO"
            case "r": "Round-robin"
            case "o": "Sporadic/other"
            case "i": "Interrupt"
            default: ""
            }
        }
    }

    /// The guided experiment: four settings, a few seconds each.
    struct DemoStep {
        let priority: Int
        let load: Bool
        let caption: String
    }

    static let demoSteps = [
        DemoStep(priority: 63, load: false, caption: "1 of 4 · An idle machine: the control loop answers quickly."),
        DemoStep(priority: 63, load: true, caption: "2 of 4 · Busy threads on every CPU. The control loop is above them, so it still preempts them."),
        DemoStep(priority: 9, load: true, caption: "3 of 4 · Same priority as the busy threads: now it queues behind them and misses deadlines."),
        DemoStep(priority: 63, load: true, caption: "4 of 4 · Back above the load: on time again, with the load still running."),
    ]
    static let demoStepSeconds = 8.0

    /// Upper bounds of qmora-rt's histogram buckets, in microseconds (see qmora-rt.c).
    nonisolated static let bucketTitles = ["10µ", "20µ", "50µ", "100µ", "200µ", "500µ", "1m", "2m", "5m", "5m+"]
    /// The same bounds written out, for text.
    nonisolated static let bucketBounds = ["10 µs", "20 µs", "50 µs", "100 µs", "200 µs", "500 µs",
                                           "1 ms", "2 ms", "5 ms", "over 5 ms"]
    /// Bucket index where responses start missing the 1 ms deadline.
    nonisolated static let firstLateBucket = 7
    static let periodMS = 1
    static let priorityChoices = [(63, "63 · above the load"), (9, "9 · same as the load"), (8, "8 · below the load")]
    /// The load runs just below ordinary programs (10), so the shell and SSH stay usable
    /// while it saturates every CPU: on QNX, keeping management above heavy work is a choice.
    static let loadPriority = 9

    var targetID: String?
    var priority = 63
    var loadOn = false
    var showAllThreads = false
    private(set) var state: State = .idle
    private(set) var windows: [Window] = []
    private(set) var phases: [Phase] = []
    private(set) var threads: [ThreadRow] = []
    private(set) var cpus = 0
    private(set) var demoCaption: String?
    private(set) var log: [ConsoleLine] = []

    private var startedAt = Date()
    private var nextWindowID = 0
    private var nextLineID = 0
    private var sessionTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?
    private var loadTask: Task<Void, Never>?
    private var threadsTask: Task<Void, Never>?
    private var demoTask: Task<Void, Never>?
    private var target: TargetConfig?

    var currentPhase: Phase? { phases.last }
    var isRunningDemo: Bool { demoTask != nil }
    var elapsed: Double { Date().timeIntervalSince(startedAt) }

    func append(_ text: String, _ style: ConsoleLine.Style) {
        #if DEBUG
        let logFile = Paths.home.appending(path: "Library/Logs/qMora/realtime.log")
        if let handle = try? FileHandle(forWritingTo: logFile) {
            handle.seekToEndOfFile(); handle.write(Data("\(Date()) \(text)\n".utf8)); try? handle.close()
        } else {
            try? Data("\(Date()) \(text)\n".utf8).write(to: logFile)
        }
        #endif
        log.append(ConsoleLine(id: nextLineID, text: text, style: style))
        nextLineID += 1
        if log.count > 500 { log.removeFirst(log.count - 500) }
    }

    // MARK: Starting and stopping

    /// Builds the probe if needed, boots the target if it is off, copies the probe over and
    /// starts measuring.
    func start(on target: TargetConfig, targets: TargetsModel, demo: Bool = false) {
        guard !state.isActive else { return }
        self.target = target
        targetID = target.id
        windows = []
        phases = []
        threads = []
        log = []
        state = .preparing("Building the probe…")
        sessionTask = Task {
            do {
                try await buildAgent()
                state = .preparing("Waiting for \(target.name)…")
                try await waitUntilReady(target, targets: targets)
                state = .preparing("Copying the probe to \(target.name)…")
                await target.openSharedConnection()
                // A target that just booted can drop an SSH connection: try again briefly.
                for attempt in 1...3 {
                    do { try await upload(to: target); break } catch where attempt < 3 && !(error is CancellationError) {
                        try await Task.sleep(for: .seconds(1))
                    }
                }
                startedAt = Date()
                state = .measuring
                beginPhase()
                startProbe()
                if loadOn { startLoad() }
                startThreadPolling()
                if demo { runDemo() }
            } catch is CancellationError {
                state = .idle
            } catch {
                append(error.localizedDescription, .error)
                fail(error.localizedDescription)
            }
        }
    }

    func stop() {
        demoTask?.cancel(); demoTask = nil
        demoCaption = nil
        sessionTask?.cancel(); sessionTask = nil
        probeTask?.cancel(); probeTask = nil
        threadsTask?.cancel(); threadsTask = nil
        stopLoadProcess()
        if let target { Task { try? await Task.sleep(for: .seconds(2)); await target.closeSharedConnection() } }
        if !phases.isEmpty { phases[phases.count - 1].end = elapsed }
        state = .idle
    }

    func setPriority(_ value: Int) {
        guard value != priority else { return }
        priority = value
        guard state == .measuring else { return }
        beginPhase()
        startProbe()
    }

    func setLoad(_ on: Bool) {
        guard on != loadOn else { return }
        loadOn = on
        guard state == .measuring else { return }
        beginPhase()
        if on { startLoad() } else { stopLoadProcess() }
    }

    /// Steps through the four settings automatically.
    func runDemo() {
        guard state == .measuring, demoTask == nil else { return }
        demoTask = Task {
            defer { demoTask = nil; demoCaption = nil }
            for step in Self.demoSteps {
                demoCaption = step.caption
                setLoad(step.load)
                setPriority(step.priority)
                do { try await Task.sleep(for: .seconds(Self.demoStepSeconds)) } catch { return }
            }
        }
    }

    func cancelDemo() {
        demoTask?.cancel()
    }

    // MARK: Phases and samples

    private func beginPhase() {
        let now = elapsed
        if !phases.isEmpty { phases[phases.count - 1].end = now }
        phases.append(Phase(id: phases.count, priority: priority, load: loadOn, start: now))
    }

    private func record(_ line: String) {
        let fields = Self.fields(line)
        if line.hasPrefix("I ") {
            cpus = Int(fields["cpus"] ?? "") ?? cpus
            append(line, .program)
            return
        }
        guard line.hasPrefix("S "), let phase = phases.indices.last,
              let count = Int(fields["n"] ?? ""), let average = Int(fields["avg"] ?? ""),
              let worst = Int(fields["max"] ?? ""), let minimum = Int(fields["min"] ?? "") else {
            if !line.hasPrefix("S ") { append(line, .console) }
            return
        }
        let buckets = (fields["b"] ?? "").split(separator: ",").compactMap { Int($0) }
        let window = Window(id: nextWindowID, time: elapsed, count: count, averageNS: average,
                            worstNS: worst, missed: Int(fields["miss"] ?? "") ?? 0,
                            buckets: buckets, phase: phases[phase].id)
        nextWindowID += 1
        windows.append(window)
        if windows.count > 480 { windows.removeFirst(windows.count - 480) }
        phases[phase].add(window, minimumNS: minimum)
    }

    /// `key=value` pairs of one qmora-rt line.
    nonisolated static func fields(_ line: String) -> [String: String] {
        var result: [String: String] = [:]
        for part in line.split(separator: " ") {
            let pair = part.split(separator: "=", maxSplits: 1)
            if pair.count == 2 { result[String(pair[0])] = String(pair[1]) }
        }
        return result
    }

    // MARK: Processes on the target

    private func startProbe() {
        guard let target else { return }
        probeTask?.cancel()
        let priority = priority
        let command = "slay -f -Q qmora-rt >/dev/null 2>&1; exec qmora/bin/qmora-rt -p \(priority) -w 250"
        probeTask = Task {
            let failure = await runRemote(command, on: target, startMarker: "I ") { [weak self] line in
                self?.record(line)
            }
            guard let failure, !Task.isCancelled, state == .measuring else { return }
            append(failure, .error)
            fail("The probe stopped on \(target.name): \(failure)")
        }
    }

    private func startLoad() {
        guard let target else { return }
        loadTask?.cancel()
        let command = "slay -f -Q qmora-load >/dev/null 2>&1; exec qmora/bin/qmora-load -p \(Self.loadPriority)"
        loadTask = Task {
            let failure = await runRemote(command, on: target, startMarker: "L ") { [weak self] line in
                if !line.hasPrefix("L alive") { self?.append(line, .program) }
            }
            if let failure, !Task.isCancelled, state == .measuring { append("qmora-load: \(failure)", .error) }
        }
    }

    /// Runs a long-lived command on the target over SSH, passing each output line on, until
    /// it ends or the task is cancelled. Returns why it ended, or nil if it was cancelled.
    /// A freshly booted target's SSH server sometimes drops a connection when several arrive
    /// at once, so a connection that fails before the program starts is retried a few times.
    private func runRemote(_ command: String, on target: TargetConfig, startMarker: String,
                           onLine: @escaping (String) -> Void) async -> String? {
        for attempt in 1...5 {
            var started = false
            var status: Int32 = -1
            var lastLine = ""
            for await event in Shell.stream("/usr/bin/ssh", target.sshArguments(command, shared: true)) {
                switch event {
                case .line(let line):
                    if line.hasPrefix(startMarker) { started = true }
                    if started { onLine(line) } else { lastLine = line }
                case .exit(let code):
                    status = code
                }
            }
            if Task.isCancelled { return nil }
            if started { return "it exited with status \(status)." }
            if attempt < 5 {
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return nil }
                continue
            }
            return lastLine.isEmpty ? "SSH failed with status \(status)." : lastLine
        }
        return nil
    }

    /// Stops everything but keeps the results on screen, with the reason.
    private func fail(_ reason: String) {
        stop()
        state = .failed(reason)
    }

    private func stopLoadProcess() {
        loadTask?.cancel(); loadTask = nil
        guard let target else { return }
        // Closing SSH stops qmora-load within a second; slay stops it now.
        Task.detached { _ = await Shell.run("/usr/bin/ssh", target.sshArguments("slay -f -Q qmora-load", shared: true)) }
    }

    private func startThreadPolling() {
        guard let target else { return }
        threadsTask?.cancel()
        threadsTask = Task {
            while !Task.isCancelled {
                let result = await Shell.run("/usr/bin/ssh",
                                             target.sshArguments(#"pidin -F "%a|%b|%N|%h|%p|%J|%l""#, shared: true))
                if result.succeeded { threads = Self.parseThreads(result.output) }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    var visibleThreads: [ThreadRow] {
        showAllThreads ? threads : threads.filter { $0.process.hasPrefix("qmora") }
    }

    nonisolated static func parseThreads(_ text: String) -> [ThreadRow] {
        text.split(separator: "\n").dropFirst().compactMap { line in
            let columns = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard columns.count >= 7, Int(columns[0]) != nil else { return nil }
            return ThreadRow(pid: columns[0], tid: columns[1], process: columns[2], thread: columns[3],
                             priority: columns[4], state: columns[5], cpu: columns[6])
        }
    }

    // MARK: Preparing

    /// Copies the probe's sources out of the app (the build container only sees the home
    /// folder) and builds them with qcc when they changed.
    private func buildAgent() async throws {
        let fm = FileManager.default
        guard let bundled = Bundle.main.resourceURL?.appending(path: "Agent", directoryHint: .isDirectory) else { return }
        let source = Paths.agent.appending(path: "src", directoryHint: .isDirectory)
        let binaries = Paths.agent.appending(path: "aarch64le", directoryHint: .isDirectory)
        let sameSources = fm.contentsEqual(atPath: bundled.path, andPath: source.path)
        let built = ["qmora-rt", "qmora-load"].allSatisfy { fm.fileExists(atPath: binaries.appending(path: $0).path) }
        if sameSources && built { return }
        try? fm.removeItem(at: source)
        try Paths.ensure(Paths.agent)
        try fm.copyItem(at: bundled, to: source)
        try await ContainerRunner.run(into: self, title: "make   (qmora-rt and qmora-load for QNX 8.0, aarch64le)", script: """
            source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh >/dev/null
            cd \(Shell.quote(source.path))
            make BUILD=\(Shell.quote(binaries.path))
            """)
    }

    private func waitUntilReady(_ target: TargetConfig, targets: TargetsModel) async throws {
        if targets.runtime(target).state == .ready { return }
        if !targets.runtime(target).state.isRunning { targets.start(target) }
        let deadline = Date().addingTimeInterval(180)
        while targets.runtime(target).state != .ready {
            try Task.checkCancellation()
            if case .failed(let reason) = targets.runtime(target).state { throw InstallError.needsManualStep(reason) }
            if Date() > deadline { throw InstallError.needsManualStep("\(target.name) did not finish booting.") }
            try await Task.sleep(for: .milliseconds(500))
        }
    }

    private func upload(to target: TargetConfig) async throws {
        try await ContainerRunner.stream("/usr/bin/ssh", target.sshArguments("mkdir -p qmora/bin", shared: true),
                                         title: "Creating qmora/bin on the target", into: self)
        for name in ["qmora-rt", "qmora-load"] {
            let file = Paths.agent.appending(path: "aarch64le/\(name)")
            try await ContainerRunner.stream("/usr/bin/ssh",
                                             target.sshArguments("cat > qmora/bin/\(name) && chmod +x qmora/bin/\(name)", shared: true),
                                             title: "Copying \(name)", input: file, into: self)
        }
    }
}
