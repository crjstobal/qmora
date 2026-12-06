import Foundation

/// The Resilience area: a driver (qmora-sensor) that you can crash, a client (qmora-reader)
/// that depends on it, and QNX's High Availability Manager (ham) bringing it back.
@MainActor @Observable
final class ResilienceModel: ConsoleSink {
    enum State: Equatable {
        case idle, preparing(String), running, failed(String)
        var isActive: Bool { if case .preparing = self { true } else { self == .running } }
    }

    /// A quarter of a second of reads.
    struct Window: Identifiable {
        let id: Int
        let time: Double
        let ok: Int
        let failed: Int
    }

    /// One crash and what happened next.
    struct Outage: Identifiable {
        let id: Int
        let time: Double
        let error: String
        var guarded: Bool
        var downMS: Int?
        var failedReads: Int?
        var newPID: Int?
        /// ham brought the driver back between two reads: no read failed, and downMS is only
        /// the gap between those reads, an upper bound.
        var downIsUpperBound = false

        /// "21 ms", or "under 21 ms" when the outage fell between two reads.
        var recoveryText: String? { downMS.map { downIsUpperBound ? "under \($0) ms" : "\($0) ms" } }
    }

    /// A system process watched to show it kept running.
    struct Service: Identifiable {
        let name: String
        let role: String
        var pid: String?
        var firstPID: String?
        var id: String { name }
        var unchanged: Bool { pid != nil && pid == firstPID }
    }

    static let services: [(String, String)] = [
        ("procnto-smp-instr", "Microkernel and process manager"),
        ("devb-virtio", "Disk driver"),
        ("io-sock", "Network stack"),
        ("pipe", "Pipes"),
        ("slogger2", "System log"),
        ("sshd", "SSH server"),
        ("ham", "High Availability Manager"),
        ("qmora-sensor", "The demo driver"),
    ]

    var targetID: String?
    private(set) var state: State = .idle
    private(set) var guarded = true
    private(set) var driverPID: Int?
    private(set) var driverUp = false
    private(set) var value: Double?
    private(set) var windows: [Window] = []
    private(set) var outages: [Outage] = []
    private(set) var services: [Service] = ResilienceModel.services.map { Service(name: $0.0, role: $0.1) }
    private(set) var log: [ConsoleLine] = []
    private(set) var isBusy = false

    private var target: TargetConfig?
    private var startedAt = Date()
    private var nextID = 0
    private var readerTask: Task<Void, Never>?
    private var servicesTask: Task<Void, Never>?
    private var sessionTask: Task<Void, Never>?

    var elapsed: Double { Date().timeIntervalSince(startedAt) }
    var lastRecovery: Outage? { outages.last { $0.downMS != nil } }

    func append(_ text: String, _ style: ConsoleLine.Style) {
        log.append(ConsoleLine(id: nextID, text: text, style: style))
        nextID += 1
        if log.count > 400 { log.removeFirst(log.count - 400) }
    }

    // MARK: Session

    func start(on target: TargetConfig, targets: TargetsModel) {
        guard !state.isActive else { return }
        self.target = target
        targetID = target.id
        windows = []; outages = []; log = []
        services = Self.services.map { Service(name: $0.0, role: $0.1) }
        guarded = true
        state = .preparing("Building the demo programs…")
        sessionTask = Task {
            do {
                try await AgentPrograms.build(into: self)
                state = .preparing("Waiting for \(target.name)…")
                try await waitUntilReady(target, targets: targets)
                state = .preparing("Copying the driver, the reader and ham to \(target.name)…")
                await target.openSharedConnection(for: "resilience")
                try await AgentPrograms.upload(try Self.uploads(), to: target, into: self)
                state = .preparing("Starting ham and the driver…")
                try await run("""
                    cd \(AgentPrograms.remoteFolder); export LD_LIBRARY_PATH=$PWD
                    if ! pidin -F "%N" | grep -q "^ham"; then ./ham > ham.log 2>&1 & sleep 1; fi
                    ./qmora-guard off >/dev/null 2>&1; slay -f -Q qmora-sensor qmora-reader >/dev/null 2>&1
                    ./qmora-guard on $PWD/qmora-sensor
                    sleep 0.5; ls /dev/qmora-sensor
                    """, title: "Starting ham and guarding qmora-sensor")
                startedAt = Date()
                state = .running
                startReader()
                startWatchingServices()
            } catch is CancellationError {
                state = .idle
            } catch {
                append(error.localizedDescription, .error)
                stop()
                state = .failed(error.localizedDescription)
            }
        }
    }

    func stop() {
        sessionTask?.cancel(); sessionTask = nil
        readerTask?.cancel(); readerTask = nil
        servicesTask?.cancel(); servicesTask = nil
        if let target, state == .running {
            let script = "cd \(AgentPrograms.remoteFolder); export LD_LIBRARY_PATH=$PWD; ./qmora-guard off; slay -f -Q qmora-sensor qmora-reader; true"
            Task.detached {
                _ = await Shell.run("/usr/bin/ssh", target.sshArguments(script, shared: true))
                await target.closeSharedConnection(for: "resilience", after: .seconds(2))
            }
        }
        state = .idle
    }

    /// ham, hamctrl and libham come from the SDP (package com.qnx.qnx800.target.os_services.ham).
    private static func uploads() throws -> [URL] {
        let sdp = Paths.sdp.appending(path: "target/qnx/aarch64le", directoryHint: .isDirectory)
        let ham = ["usr/sbin/ham", "usr/sbin/hamctrl", "usr/lib/libham.so.2"].map { sdp.appending(path: $0) }
        guard ham.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
            throw InstallError.needsManualStep("ham is not in your QNX SDP yet. Open Setup and run Install again: it adds the High Availability Manager package.")
        }
        return AgentPrograms.files(["qmora-sensor", "qmora-reader", "qmora-guard"]) + ham
    }

    // MARK: Actions

    /// Kills the driver as a crash would: SIGSEGV, as if it had touched bad memory.
    func crash() {
        guard state == .running, driverUp else { return }
        append("$ slay -s SIGSEGV qmora-sensor   (the driver crashes)", .step)
        perform("slay -s SIGSEGV -f -Q qmora-sensor; true")
    }

    func setGuarded(_ on: Bool) {
        guard state == .running, on != guarded else { return }
        guarded = on
        if on {
            append("$ qmora-guard on   (ham will restart the driver when it dies)", .step)
            // Adopt the driver if it is running (slay -p prints its PID), start it otherwise.
            perform("export LD_LIBRARY_PATH=$PWD; ./qmora-guard on $PWD/qmora-sensor $(slay -p qmora-sensor 2>/dev/null | head -1)")
        } else {
            append("$ qmora-guard off   (nobody watches the driver now)", .step)
            perform("export LD_LIBRARY_PATH=$PWD; ./qmora-guard off")
        }
    }

    /// Without ham, someone has to start the driver again by hand.
    func startDriverByHand() {
        guard state == .running, !driverUp else { return }
        append("$ qmora-sensor &   (started by hand)", .step)
        perform("nohup ./qmora-sensor > /dev/null 2>&1 & sleep 0.2; true")
    }

    private func perform(_ script: String) {
        guard let target else { return }
        isBusy = true
        Task {
            defer { isBusy = false }
            let result = await Shell.run("/usr/bin/ssh", target.sshArguments("cd \(AgentPrograms.remoteFolder); \(script)", shared: true))
            for line in result.output.split(separator: "\n") { append(String(line), result.succeeded ? .program : .error) }
        }
    }

    private func run(_ script: String, title: String) async throws {
        guard let target else { return }
        append("$ \(title)", .step)
        try await ContainerRunner.stream("/usr/bin/ssh", target.sshArguments(script, shared: true),
                                         title: title, into: self, style: .program)
    }

    // MARK: Streams

    private func startReader() {
        guard let target else { return }
        readerTask = Task {
            let command = "cd \(AgentPrograms.remoteFolder); slay -f -Q qmora-reader >/dev/null 2>&1; exec ./qmora-reader -i 20"
            for await event in Shell.stream("/usr/bin/ssh", target.sshArguments(command, shared: true)) {
                if case .line(let line) = event { record(line) }
            }
            if !Task.isCancelled && state == .running { append("The reader stopped. Is the target still running?", .error) }
        }
    }

    private func record(_ line: String) {
        let fields = RealtimeModel.fields(line)
        switch line.first {
        case "H":
            let ok = Int(fields["ok"] ?? "") ?? 0, failed = Int(fields["err"] ?? "") ?? 0
            windows.append(Window(id: nextID, time: elapsed, ok: ok, failed: failed))
            nextID += 1
            if windows.count > 240 { windows.removeFirst(windows.count - 240) }
            if let pid = Int(fields["pid"] ?? ""), pid > 0 { driverPID = pid; driverUp = true }
            value = Double(fields["value"] ?? "") ?? value
        case "D":
            driverUp = false
            let error = line.components(separatedBy: "error=").last ?? "?"
            outages.append(Outage(id: outages.count, time: elapsed, error: error, guarded: guarded))
            append(error == "restarted between reads"
                   ? "Driver crashed: a new process answered before any read failed"
                   : "Driver down: reads fail with \"\(error)\"", .error)
        case "U":
            driverUp = true
            let down = Int(fields["down_ms"] ?? ""), failed = Int(fields["failed"] ?? ""), pid = Int(fields["pid"] ?? "")
            driverPID = pid ?? driverPID
            if !outages.isEmpty {
                outages[outages.count - 1].downMS = down
                outages[outages.count - 1].failedReads = failed
                outages[outages.count - 1].newPID = pid
                outages[outages.count - 1].downIsUpperBound = fields["max"] == "1"
            }
            append("Driver back after \(fields["max"] == "1" ? "under " : "")\(down ?? 0) ms as PID \(pid ?? 0)\(outages.last?.guarded == true ? ", restarted by ham" : "")", .step)
        default:
            break
        }
    }

    private func startWatchingServices() {
        guard let target else { return }
        servicesTask = Task {
            while !Task.isCancelled {
                let result = await Shell.run("/usr/bin/ssh", target.sshArguments(#"pidin -F "%a|%N""#, shared: true))
                if result.succeeded {
                    var pids: [String: String] = [:]
                    for line in result.output.split(separator: "\n") {
                        let parts = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
                        if parts.count == 2, pids[parts[1]] == nil { pids[parts[1]] = parts[0] }
                    }
                    for index in services.indices {
                        let pid = pids[services[index].name]
                        services[index].pid = pid
                        if services[index].firstPID == nil { services[index].firstPID = pid }
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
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
}
