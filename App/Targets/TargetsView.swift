import SwiftUI

struct TargetsView: View {
    @Environment(TargetsModel.self) private var model
    @State private var isCreating = false
    @State private var confirmDelete: TargetConfig?

    var body: some View {
        @Bindable var model = model
        Group {
            if !model.sdkInstalled {
                ContentUnavailableView {
                    Label("QNX is not installed yet", systemImage: "cpu")
                } description: {
                    Text("Install QNX SDP 8.0 in Setup, then create a target here.")
                }
            } else if model.targets.isEmpty {
                ContentUnavailableView {
                    Label("No targets", systemImage: "cpu")
                } description: {
                    Text("A target is a QNX 8.0 machine your programs run on. qMora emulates it with QEMU on this Mac.")
                } actions: {
                    Button("Create Target") { isCreating = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                HStack(spacing: 0) {
                    List(selection: $model.selection) {
                        ForEach(model.targets) { target in
                            TargetRow(target: target, runtime: model.runtime(target))
                                .tag(target.id)
                                .contextMenu {
                                    Button("Delete…", role: .destructive) { confirmDelete = target }
                                        .disabled(model.runtime(target).state.isBusy)
                                }
                        }
                    }
                    .frame(width: 230)
                    Divider()
                    if let id = model.selection, let target = model.targets.first(where: { $0.id == id }) {
                        TargetDetail(target: target, runtime: model.runtime(target),
                                     onDelete: { confirmDelete = target })
                            .id(target.id)
                    } else {
                        ContentUnavailableView("Select a target", systemImage: "cpu")
                    }
                }
            }
        }
        .navigationTitle("Targets")
        .toolbar {
            ToolbarItem {
                Button("New Target", systemImage: "plus") { isCreating = true }
                    .disabled(!model.sdkInstalled)
            }
        }
        .onAppear { if model.targets.isEmpty { model.load() } }
        .task {
            #if DEBUG
            // `open qMora.app --args -qmoraArea targets -qmoraStartTarget default -qmoraRunTest YES`
            let defaults = UserDefaults.standard
            // Several targets: -qmoraStartTarget default,robot-arm (the test runs on the last one).
            let ids = (defaults.string(forKey: "qmoraStartTarget") ?? "").split(separator: ",").map(String.init)
            let chosen = ids.compactMap { id in model.targets.first { $0.id == id } }
            guard let target = chosen.last else { return }
            for other in chosen { model.start(other) }
            model.selection = target.id
            guard defaults.bool(forKey: "qmoraRunTest") else { return }
            let runtime = model.runtime(target)
            while runtime.state != .ready {
                if case .failed = runtime.state { return }
                try? await Task.sleep(for: .seconds(1))
            }
            try? await Task.sleep(for: .seconds(4))
            model.runTestProgram(target)
            #endif
        }
        .sheet(isPresented: $isCreating) {
            NewTargetSheet { name, preset in
                model.create(name: name, preset: preset)
                isCreating = false
            } onCancel: { isCreating = false }
        }
        .confirmationDialog("Delete \(confirmDelete?.name ?? "")?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { target in
            Button("Delete", role: .destructive) { model.delete(target) }
        } message: { _ in
            Text("Deletes this target's disk image and everything saved on it.")
        }
        .alert("qMora", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: {
            Text(model.message ?? "")
        }
    }
}

// MARK: - List row

private struct TargetRow: View {
    let target: TargetConfig
    let runtime: TargetRuntime

    var body: some View {
        HStack(spacing: 10) {
            StatusDot(state: runtime.state)
            VStack(alignment: .leading, spacing: 2) {
                Text(target.name).font(.headline)
                Text(verbatim: "\(target.summary) · \(runtime.state.title)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct StatusDot: View {
    let state: TargetRuntime.State

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: 9, height: 9)
            .overlay {
                if state == .booting || state == .building {
                    Circle().stroke(color.opacity(0.5), lineWidth: 2).scaleEffect(1.8)
                        .phaseAnimator([false, true]) { view, on in view.opacity(on ? 0 : 1) }
                }
            }
    }

    private var color: Color {
        switch state {
        case .off: .secondary
        case .building, .booting, .stopping: .orange
        case .ready: .green
        case .failed: .red
        }
    }
}

// MARK: - Detail

private struct TargetDetail: View {
    @Environment(TargetsModel.self) private var model
    let target: TargetConfig
    let runtime: TargetRuntime
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 20) {
                header
                actions
                if case .failed(let reason) = runtime.state {
                    Label(reason, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                vitals
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            ConsoleView(lines: runtime.console)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(target.name).font(.largeTitle.bold())
                Text(runtime.state.title)
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 10).padding(.vertical, 3)
                    .background(stateColor.opacity(0.15), in: .capsule)
                    .foregroundStyle(stateColor)
            }
            Text(verbatim: "QNX 8.0 · QEMU aarch64le · \(target.summary) · ssh localhost:\(target.sshPort)")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    private var stateColor: Color {
        switch runtime.state {
        case .off: .secondary
        case .building, .booting, .stopping: .orange
        case .ready: .green
        case .failed: .red
        }
    }

    private var actions: some View {
        HStack(spacing: 10) {
            if runtime.state.isRunning {
                Button("Stop", systemImage: "stop.fill") { model.stop(target) }
                    .disabled(runtime.state == .stopping)
            } else {
                Button(target.hasImage ? "Start" : "Build Image", systemImage: "play.fill") { model.start(target) }
                    .buttonStyle(.borderedProminent)
                    .disabled(runtime.state == .building)
            }
            Button("Open Terminal", systemImage: "terminal") { model.openTerminal(target) }
                .disabled(runtime.state != .ready)
            Button {
                model.runTestProgram(target)
            } label: {
                if runtime.isRunningTest {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Running…") }
                } else {
                    Label("Run Test Program", systemImage: "checkmark.seal")
                }
            }
            .disabled(runtime.state != .ready || runtime.isRunningTest)
            Spacer()
            Menu {
                Button("Rebuild Image") { model.build(target) }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([target.folder]) }
                Divider()
                Button("Delete…", role: .destructive, action: onDelete)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(runtime.state.isBusy)
        }
        .controlSize(.large)
    }

    @ViewBuilder private var vitals: some View {
        let info = runtime.info
        HStack(spacing: 12) {
            VitalCard(title: "Boot time", value: runtime.bootSeconds.map { String(format: "%.1f s", $0) } ?? "–",
                      symbol: "bolt")
            VitalCard(title: "Processes", value: info.map { "\($0.processes)" } ?? "–", symbol: "square.stack.3d.up")
            VitalCard(title: "Threads", value: info.map { "\($0.threads)" } ?? "–", symbol: "point.3.connected.trianglepath.dotted")
            VitalCard(title: "Memory used", value: info.map { "\($0.usedMB) / \($0.totalMB) MB" } ?? "–",
                      symbol: "memorychip",
                      fraction: info.flatMap { $0.totalMB > 0 ? Double($0.usedMB) / Double($0.totalMB) : nil })
            VitalCard(title: "CPUs", value: info.map { "\($0.cpus)" } ?? "–", symbol: "cpu")
        }
        if let system = info?.system, !system.isEmpty {
            Text(verbatim: system)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }
}

private struct VitalCard: View {
    let title: String
    let value: String
    let symbol: String
    var fraction: Double? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.semibold).monospacedDigit())
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let fraction {
                ProgressView(value: fraction).controlSize(.mini)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 10))
        .animation(.smooth, value: value)
    }
}

/// The target's serial console plus qMora's own steps and the test program's output.
private struct ConsoleView: View {
    let lines: [TargetRuntime.Line]

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(lines) { line in
                        Text(verbatim: line.text.isEmpty ? " " : line.text)
                            .font(.system(size: 11.5, weight: line.style == .console ? .regular : .semibold,
                                          design: .monospaced))
                            .foregroundStyle(color(line.style))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(line.id)
                    }
                }
                .padding(12)
                .textSelection(.enabled)
            }
            .scrollIndicators(.never)
            .background(Color(nsColor: .textBackgroundColor))
            .overlay {
                if lines.isEmpty {
                    Text("The QNX console appears here when the target starts.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }
            .onChange(of: lines.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private func color(_ style: TargetRuntime.Line.Style) -> Color {
        switch style {
        case .console: .primary.opacity(0.85)
        case .step: .accentColor
        case .program: .green
        case .error: .red
        }
    }
}

// MARK: - New target

private struct NewTargetSheet: View {
    @State private var name = ""
    @State private var preset: TargetPreset = .standard
    let onCreate: (String, TargetPreset) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("New Target").font(.title2.bold())
            Text("qMora builds a QNX 8.0 image for it and runs it in QEMU on this Mac. Each target has its own disk and can run at the same time as the others.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 440, alignment: .leading)
            TextField("Name", text: $name, prompt: Text("e.g. Robot Arm"))
                .textFieldStyle(.roundedBorder)
            VStack(spacing: 8) {
                ForEach(TargetPreset.allCases) { option in
                    PresetCard(preset: option, isSelected: option == preset)
                        .onTapGesture { preset = option }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                Button("Create") { onCreate(name, preset) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 488)
    }
}

private struct PresetCard: View {
    let preset: TargetPreset
    let isSelected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(preset.title).font(.headline)
                    Text(verbatim: TargetConfig(id: "", name: "", cpus: preset.cpus,
                                                memoryMB: preset.memoryMB, sshPort: 0).summary)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Text(preset.purpose).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .contentShape(.rect)
        .background(isSelected ? Color.accentColor.opacity(0.1) : Color.clear, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.3)))
    }
}
