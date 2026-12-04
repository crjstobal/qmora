import SwiftUI

/// What the debugger is doing, in the panel's header.
struct DebugStatus: View {
    let model: DebugModel

    var body: some View {
        HStack(spacing: 6) {
            switch model.state {
            case .starting(let step):
                ProgressView().controlSize(.mini)
                Text(step)
            case .running:
                Image(systemName: "circle.fill").foregroundStyle(.green).font(.system(size: 7))
                Text("\(model.program ?? "Program") is running")
            case .paused:
                Image(systemName: "pause.circle.fill").foregroundStyle(.orange)
                Text("Paused · \(model.stopReason ?? "")")
            case .finished(let text):
                Image(systemName: "flag.checkered")
                Text(text)
            case .failed(let reason):
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                Text(reason).lineLimit(1)
            case .idle:
                EmptyView()
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// The debugger's panel under the editor: call stack, variables of the selected frame, and the
/// program's output with GDB's messages.
struct DebugPanel: View {
    let model: DebugModel
    let onOpen: (URL, Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            stack
                .frame(width: 260)
            Divider()
            variables
                .frame(minWidth: 220, maxWidth: .infinity)
            Divider()
            ConsoleView(lines: model.console, placeholder: "Your program's output and GDB's messages appear here.")
                .frame(minWidth: 220, maxWidth: .infinity)
        }
    }

    private var stack: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Call Stack")
            if model.frames.isEmpty {
                placeholder(model.state == .running ? "Running. Pause, or wait for a breakpoint." : "Stops at breakpoints show the call stack here.")
            } else {
                List(model.frames) { frame in
                    Button {
                        model.selectFrame(frame.id)
                        if let file = frame.file, let line = frame.line, FileManager.default.fileExists(atPath: file.path) {
                            onOpen(file, line)
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text("\(frame.id)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(frame.function).font(.callout.monospaced().weight(frame.id == model.selectedFrame ? .semibold : .regular))
                                Text(frame.file.map { "\($0.lastPathComponent):\(frame.line ?? 0)" } ?? frame.address)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                        .opacity(frame.file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false ? 1 : 0.55)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(frame.id == model.selectedFrame ? Color.accentColor.opacity(0.15) : Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var variables: some View {
        VStack(alignment: .leading, spacing: 0) {
            header("Variables")
            if model.variables.isEmpty {
                placeholder(model.state == .paused ? "No local variables in this frame." : "")
            } else {
                List(model.variables) { variable in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(variable.name).font(.callout.monospaced().weight(.medium))
                        Text("=").foregroundStyle(.tertiary)
                        Text(variable.value)
                            .font(.callout.monospaced())
                            .foregroundStyle(.teal)
                            .lineLimit(2)
                            .truncationMode(.tail)
                            .textSelection(.enabled)
                        Spacer(minLength: 0)
                    }
                    .help(variable.value)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private func header(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }

    private func placeholder(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
