import AppKit
import Foundation
import Observation

/// Checks and installs everything needed to develop for QNX 8.0, one requirement at a time,
/// streaming every command's output to the log.
@MainActor
@Observable
final class SetupModel {
    struct LogLine: Identifiable {
        enum Style { case step, output, success, failure }
        let id: Int
        let text: String
        let style: Style
    }

    enum ResetScope { case qnx, everything }

    private(set) var requirements: [Requirement] = Requirement.Kind.allCases.map { Requirement(kind: $0) }
    private(set) var isChecking = false
    private(set) var installing: Requirement.Kind?
    private(set) var log: [LogLine] = []
    private(set) var downloadProgress: Double?
    private(set) var failure: String?
    var credentials: Credentials? = Credentials.load()
    var isAskingForCredentials = false

    private var installTask: Task<Void, Never>?
    private var pendingAfterCredentials: (@MainActor () -> Void)?
    private var nextLogID = 0

    var readyCount: Int { requirements.filter(\.isReady).count }
    var isBusy: Bool { installing != nil || isChecking }
    var allReady: Bool { readyCount == requirements.count }

    func requirement(_ kind: Requirement.Kind) -> Requirement {
        requirements.first { $0.kind == kind }!
    }

    /// A requirement can be installed once everything before it is ready.
    func canInstall(_ kind: Requirement.Kind) -> Bool {
        guard !isBusy, !requirement(kind).isReady else { return false }
        return requirements.prefix { $0.kind != kind }.allSatisfy(\.isReady)
    }

    // MARK: Checking

    func refresh() async {
        isChecking = true
        defer { isChecking = false }
        for index in requirements.indices { requirements[index].status = .checking }
        for index in requirements.indices {
            requirements[index].status = await Requirement.check(requirements[index].kind)
        }
    }

    private func recheck(_ kind: Requirement.Kind) async {
        guard let index = requirements.firstIndex(where: { $0.kind == kind }) else { return }
        requirements[index].status = await Requirement.check(kind)
    }

    // MARK: Installing

    func install(_ kind: Requirement.Kind) {
        if requirement(kind).needsCredentials, credentials?.isComplete != true {
            askForCredentials { [weak self] in self?.install(kind) }
            return
        }
        start { model in _ = await model.perform(kind) }
    }

    func installAll() {
        let missing = requirements.filter { !$0.isReady }.map(\.kind)
        if missing.contains(where: { Requirement(kind: $0).needsCredentials }), credentials?.isComplete != true {
            askForCredentials { [weak self] in self?.installAll() }
            return
        }
        start { model in
            for kind in missing where !model.requirement(kind).isReady {
                guard await model.perform(kind) else { return }
            }
            model.append("Everything is ready. QNX 8.0 is set up on this Mac.", .success)
        }
    }

    func cancel() {
        installTask?.cancel()
    }

    func saveCredentials(_ new: Credentials) {
        do {
            try new.save()
            credentials = new
            isAskingForCredentials = false
            let next = pendingAfterCredentials
            pendingAfterCredentials = nil
            next?()
        } catch {
            failure = "Could not save to the keychain: \(error.localizedDescription)"
        }
    }

    func dismissCredentials() {
        isAskingForCredentials = false
        pendingAfterCredentials = nil
    }

    private func askForCredentials(then next: @escaping @MainActor () -> Void) {
        pendingAfterCredentials = next
        isAskingForCredentials = true
    }

    private func start(_ work: @escaping @MainActor (SetupModel) async -> Void) {
        guard installTask == nil else { return }
        failure = nil
        installTask = Task { [weak self] in
            guard let self else { return }
            await work(self)
            self.installing = nil
            self.downloadProgress = nil
            self.installTask = nil
        }
    }

    /// Installs one requirement and checks it again. Returns whether it is now ready.
    private func perform(_ kind: Requirement.Kind) async -> Bool {
        installing = kind
        append(requirement(kind).title, .step)
        do {
            try await InstallSteps(model: self).install(kind)
            await recheck(kind)
            if requirement(kind).isReady {
                append("\(requirement(kind).title): done.", .success)
                return true
            }
            fail("\(requirement(kind).title) finished, but the check still fails. See the log above.")
        } catch is CancellationError {
            fail("Cancelled.")
        } catch {
            fail(error.localizedDescription)
        }
        await recheck(kind)
        return false
    }

    private func fail(_ message: String) {
        failure = message
        append(message, .failure)
    }

    // MARK: Reset

    /// Removes what qMora installed, so setup can run again from scratch.
    func reset(_ scope: ResetScope) {
        start { model in
            model.append(scope == .everything ? "Removing everything qMora installed" : "Removing QNX files", .step)
            do {
                try await InstallSteps(model: model).reset(scope)
                if scope == .everything {
                    Credentials.delete()
                    model.credentials = nil
                }
                model.append("Reset finished.", .success)
            } catch {
                model.fail(error.localizedDescription)
            }
            await model.refresh()
        }
    }

    // MARK: Plumbing used by InstallSteps

    func append(_ text: String, _ style: LogLine.Style = .output) {
        log.append(LogLine(id: nextLogID, text: text, style: style))
        LogFile.shared.write(text, style: style)
        nextLogID += 1
        if log.count > 3000 { log.removeFirst(log.count - 3000) }
    }

    func setDownloadProgress(_ value: Double?) { downloadProgress = value }

    /// Runs a command, streaming its output to the log. Throws if it exits with an error.
    func run(_ command: Command, allowFailure: Bool = false) async throws {
        append("$ " + command.title, .step)
        var status: Int32 = -1
        for await event in Shell.stream(command.executable, command.arguments, environment: command.environment) {
            switch event {
            case .line(let line): append(line)
            case .exit(let code): status = code
            }
        }
        try Task.checkCancellation()
        if status != 0 && !allowFailure {
            throw InstallError.commandFailed(command.title, status)
        }
    }
}

enum InstallError: LocalizedError {
    case commandFailed(String, Int32)
    case missingTool(String)
    case needsManualStep(String)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let title, let status): "\(title) failed (exit code \(status))."
        case .missingTool(let name): "\(name) is not installed yet."
        case .needsManualStep(let message): message
        }
    }
}

/// Mirrors the setup log to ~/Library/Logs/qMora/setup.log, so a long unattended install can be
/// followed (and debugged) from outside the app.
final class LogFile: @unchecked Sendable {
    static let shared = LogFile()
    static let url = Paths.home.appending(path: "Library/Logs/qMora/setup.log")
    private let handle: FileHandle?
    private let formatter = ISO8601DateFormatter()

    private init() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !fm.fileExists(atPath: Self.url.path) { fm.createFile(atPath: Self.url.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: Self.url)
        _ = try? handle?.seekToEnd()
    }

    func write(_ text: String, style: SetupModel.LogLine.Style) {
        let tag = switch style { case .step: "STEP"; case .output: "    "; case .success: "DONE"; case .failure: "FAIL" }
        let line = "\(formatter.string(from: Date())) \(tag) \(text)\n"
        try? handle?.write(contentsOf: Data(line.utf8))
    }
}
