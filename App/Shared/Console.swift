import Foundation

/// One line in a qMora console: QNX output, a qMora step, a program's output or an error.
struct ConsoleLine: Identifiable {
    enum Style { case console, step, program, error }
    let id: Int
    let text: String
    let style: Style
}

/// Anything that shows a console and can take lines from a running command.
@MainActor
protocol ConsoleSink: AnyObject {
    func append(_ text: String, _ style: ConsoleLine.Style)
}

/// Runs scripts in the Linux build container, where the QNX SDP lives.
@MainActor
enum ContainerRunner {
    /// Makes sure the container runs, then runs `script` in it, streaming its output to `sink`.
    static func run(into sink: ConsoleSink, title: String, script: String,
                    outputStyle: ConsoleLine.Style = .console) async throws {
        guard let container = Paths.container else { throw InstallError.missingTool("Apple container") }
        for command in SDKContainer.prepareCommands(container: container) {
            let result = await Shell.run(command.executable, command.arguments)
            if !result.succeeded {
                sink.append(result.output, .error)
                throw InstallError.commandFailed(command.title, result.status)
            }
        }
        sink.append("$ \(title)", .step)
        let command = SDKContainer.exec(title, container: container, script: script)
        try await stream(command.executable, command.arguments, title: title, into: sink, style: outputStyle)
    }

    /// Streams any command into a console and throws if it fails.
    static func stream(_ executable: String, _ arguments: [String], title: String, input: URL? = nil,
                       into sink: ConsoleSink, style: ConsoleLine.Style = .console) async throws {
        var status: Int32 = -1
        for await event in Shell.stream(executable, arguments, input: input) {
            switch event {
            case .line(let line): sink.append(line, style)
            case .exit(let code): status = code
            }
        }
        try Task.checkCancellation()
        if status != 0 { throw InstallError.commandFailed(title, status) }
    }
}
