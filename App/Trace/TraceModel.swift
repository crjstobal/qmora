import Foundation
import Observation

/// Lab → Kernel Trace: records the QNX microkernel's own event log on a target for a few
/// seconds and brings it to the Mac to draw.
///
/// tracelogger and traceprinter come from the SDP (aarch64le), so nothing has to be in the
/// target's image. traceprinter runs on the target too: QNX has no macOS host tools, and the
/// text it prints is all the viewer needs. The binary .kev is kept as well, for QNX's own tools.
@MainActor @Observable
final class TraceModel: ConsoleSink {
    enum State: Equatable {
        case idle
        case working(String)
        case failed(String)
    }

    /// What runs on the target while it records.
    enum Workload: String, CaseIterable, Identifiable {
        case none, controlLoop
        var id: String { rawValue }
        var title: String {
            switch self {
            case .none: "Whatever is running"
            case .controlLoop: "Control loop (63) + load (9)"
            }
        }
    }

    var state: State = .idle
    var targetID: String?
    var seconds = 2
    var workload: Workload = .controlLoop
    private(set) var trace: TraceData?
    /// The trace on disk (traceprinter's text), and its .kev beside it.
    private(set) var file: URL?
    /// The qMora target the trace came from (QEMU images have no node name).
    private(set) var targetName: String?
    private(set) var log: [ConsoleLine] = []
    @ObservationIgnored private var task: Task<Void, Never>?

    static var folder: URL { Paths.support.appending(path: "traces", directoryHint: .isDirectory) }
    private static let remote = "qmora/trace"

    func append(_ text: String, _ style: ConsoleLine.Style) {
        log.append(ConsoleLine(id: log.count, text: text, style: style))
    }

    var isWorking: Bool { if case .working = state { true } else { false } }

    // MARK: Recording

    func record(on target: TargetConfig, targets: TargetsModel) {
        task?.cancel()
        log = []
        let seconds = seconds
        let workload = workload
        task = Task {
            do {
                state = .working("Waiting for \(target.name)…")
                try await waitUntilReady(target, targets: targets)
                state = .working("Copying tracelogger to \(target.name)…")
                let tools = Paths.sdp.appending(path: "target/qnx/aarch64le", directoryHint: .isDirectory)
                var files = [tools.appending(path: "usr/sbin/tracelogger"),
                             tools.appending(path: "usr/bin/traceprinter"),
                             tools.appending(path: "usr/lib/libtraceparser.so.1")]
                if workload == .controlLoop {
                    try await AgentPrograms.build(into: self)
                    files += AgentPrograms.files(["qmora-rt", "qmora-load"])
                }
                guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) else {
                    throw InstallError.needsManualStep("tracelogger is missing from the QNX SDP. Install the SDP in Setup.")
                }
                try await AgentPrograms.upload(files, to: target, into: self)

                state = .working("Recording \(seconds) s of kernel events on \(target.name)…")
                let bin = AgentPrograms.remoteFolder
                var script = "export LD_LIBRARY_PATH=$PWD/\(bin); mkdir -p \(Self.remote); "
                if workload == .controlLoop {
                    script += "slay -f -Q qmora-rt qmora-load >/dev/null 2>&1; "
                    script += "\(bin)/qmora-rt -p 63 -w 250 >/dev/null 2>&1 & R=$!; "
                    script += "\(bin)/qmora-load -p 9 >/dev/null 2>&1 & L=$!; sleep 1; "
                }
                script += "\(bin)/tracelogger -w -n 0 -s \(seconds) -f \(Self.remote)/qmora.kev >/dev/null 2>&1; S=$?; "
                if workload == .controlLoop { script += "kill $R $L >/dev/null 2>&1; " }
                script += "[ $S -eq 0 ] || { echo \"tracelogger failed ($S)\"; exit 1; }; "
                script += "\(bin)/traceprinter -f \(Self.remote)/qmora.kev > \(Self.remote)/qmora.txt && echo recorded"
                let result = await Shell.run("/usr/bin/ssh", target.sshArguments(script, shared: true))
                guard result.succeeded, result.output.contains("recorded") else {
                    throw InstallError.needsManualStep(result.output.isEmpty ? "tracelogger did not run on \(target.name)." : result.output)
                }

                state = .working("Bringing the trace to the Mac…")
                try Paths.ensure(Self.folder)
                let stamp = Self.stamp.string(from: Date())
                let text = Self.folder.appending(path: "\(target.id)-\(stamp).txt")
                try await download("\(Self.remote)/qmora.txt", from: target, to: text)
                try? await download("\(Self.remote)/qmora.kev", from: target, to: text.deletingPathExtension().appendingPathExtension("kev"))
                _ = await Shell.run("/usr/bin/ssh", target.sshArguments("rm -rf \(Self.remote)", shared: true))
                try await load(text)
                targetName = target.name
            } catch is CancellationError {
                state = .idle
            } catch {
                state = .failed(error.localizedDescription)
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
        state = .idle
    }

    /// Opens a trace saved earlier (traceprinter's text).
    func open(_ url: URL) {
        task?.cancel()
        task = Task {
            do { try await load(url) } catch { state = .failed(error.localizedDescription) }
        }
    }

    private func load(_ url: URL) async throws {
        state = .working("Reading \(url.lastPathComponent)…")
        let parsed = try await Task.detached(priority: .userInitiated) {
            try TraceParser.parse(String(contentsOf: url, encoding: .utf8))
        }.value
        trace = parsed
        file = url
        // Saved as <target id>-yyyy-MM-dd-HHmmss.txt.
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-")
        targetName = parts.count > 4 ? parts.dropLast(4).joined(separator: "-") : nil
        state = .idle
    }

    /// Copies a file from the target with `ssh cat`, straight to disk. Cancelling stops the
    /// copy and deletes the partial file.
    private func download(_ remote: String, from target: TargetConfig, to local: URL) async throws {
        let arguments = target.sshArguments("cat \(remote)", shared: true)
        let process = Process()
        try await withTaskCancellationHandler {
            try await Task.detached {
                FileManager.default.createFile(atPath: local.path, contents: nil)
                let handle = try FileHandle(forWritingTo: local)
                defer { try? handle.close() }
                process.executableURL = URL(filePath: "/usr/bin/ssh")
                process.arguments = arguments
                process.standardOutput = handle
                process.standardError = FileHandle.nullDevice
                try process.run()
                process.waitUntilExit()
                if Task.isCancelled || process.terminationReason == .uncaughtSignal {
                    try? FileManager.default.removeItem(at: local)
                    throw CancellationError()
                }
                if process.terminationStatus != 0 { throw InstallError.needsManualStep("Could not copy \(remote) from the target.") }
            }.value
        } onCancel: {
            if process.isRunning { process.terminate() }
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

    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return formatter
    }()
}
