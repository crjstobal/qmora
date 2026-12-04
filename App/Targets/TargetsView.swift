import SwiftUI

struct TargetsView: View {
    @Environment(TargetsModel.self) private var model
    @State private var sheet: SettingsSheetMode?
    @State private var confirmDelete: TargetConfig?

    var body: some View {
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
                    Button("Create Target") { sheet = .create }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                HStack(spacing: 0) {
                    sidebar
                    Divider()
                    detail
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .sectionTitle("Targets", help: .targets)
        .onAppear { if model.targets.isEmpty { model.load() } }
        .task { await debugLaunch() }
        .sheet(item: $sheet) { mode in
            TargetSettingsSheet(mode: mode) { name, cpus, memory in
                switch mode {
                case .create: model.create(name: name, cpus: cpus, memoryMB: memory)
                case .edit(let target): model.update(target, name: name, cpus: cpus, memoryMB: memory)
                }
                sheet = nil
            } onCancel: { sheet = nil }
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

    private var sidebar: some View {
        VStack(spacing: 0) {
            ColumnHeader(title: model.targets.count == 1 ? "1 target" : "\(model.targets.count) targets") {
                Button { sheet = .create } label: { Image(systemName: "plus") }
                    .disabled(!model.sdkInstalled)
                    .help("New target")
            }
            Divider()
            // Clicking empty space must not clear the selection (the detail would go blank).
            List(selection: Binding(get: { model.selection }, set: { if let id = $0 { model.selection = id } })) {
                ForEach(model.targets) { target in
                    TargetRow(target: target, runtime: model.runtime(target))
                        .tag(target.id)
                        .contextMenu {
                            Button("Settings…") { sheet = .edit(target) }
                                .disabled(model.runtime(target).state.isBusy)
                            Button("Delete…", role: .destructive) { confirmDelete = target }
                                .disabled(model.runtime(target).state.isBusy)
                        }
                }
            }
            Divider()
            HStack(spacing: 6) {
                Text("Raspberry Pi and other boards")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HelpButton(.realDevices).font(.caption)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .frame(width: 240)
    }

    @ViewBuilder private var detail: some View {
        if let id = model.selection, let target = model.targets.first(where: { $0.id == id }) {
            TargetDetail(target: target, runtime: model.runtime(target),
                         onSettings: { sheet = .edit(target) },
                         onDelete: { confirmDelete = target })
                .id(target.id)
        } else {
            ContentUnavailableView("Select a target", systemImage: "cpu")
        }
    }

    /// `open qMora.app --args -qmoraArea targets -qmoraStartTarget default,robot-arm -qmoraRunTest YES`
    /// starts those targets; the test program runs on the last one.
    private func debugLaunch() async {
        #if DEBUG
        let defaults = UserDefaults.standard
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

struct StatusDot: View {
    let state: TargetRuntime.State

    var body: some View {
        Circle()
            .fill(state.color)
            .frame(width: 9, height: 9)
            .overlay {
                if state == .booting || state == .building {
                    Circle().stroke(state.color.opacity(0.5), lineWidth: 2).scaleEffect(1.8)
                        .phaseAnimator([false, true]) { view, on in view.opacity(on ? 0 : 1) }
                }
            }
    }
}

extension TargetRuntime.State {
    var color: Color {
        switch self {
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
    let onSettings: () -> Void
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
            HStack(spacing: 6) {
                Text("Console").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HelpButton(.console).font(.caption)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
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
                    .background(runtime.state.color.opacity(0.15), in: .capsule)
                    .foregroundStyle(runtime.state.color)
            }
            HStack(spacing: 6) {
                Text(verbatim: "QNX 8.0 · \(TargetConfig.machineSummary)")
                HelpButton(.emulation)
                Text(verbatim: "· \(target.summary)")
                HelpButton(.targetSize)
                Text(verbatim: "· ssh localhost:\(target.sshPort)")
                HelpButton(.sshPort)
                if runtime.state == .ready {
                    Text(verbatim: "· iPhone \(PhoneLink.address(for: target))")
                        .textSelection(.enabled)
                    HelpButton(.iPhone)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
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
            HelpButton(.testProgram)
            Spacer()
            Menu {
                Button("Settings…", action: onSettings)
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Live from QNX").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                HelpButton(.vitals).font(.caption)
            }
            HStack(spacing: 12) {
                VitalCard(title: "Boot time", value: runtime.bootSeconds.map { String(format: "%.1f s", $0) } ?? "–",
                          symbol: "bolt")
                VitalCard(title: "Processes", value: info.map { "\($0.processes)" } ?? "–", symbol: "square.stack.3d.up")
                VitalCard(title: "Threads", value: info.map { "\($0.threads)" } ?? "–",
                          symbol: "point.3.connected.trianglepath.dotted")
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

/// A console: QNX output plus qMora's steps and program output, styled apart.
struct ConsoleView: View {
    let lines: [ConsoleLine]
    var placeholder = "The QNX console appears here when the target starts."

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
                    Text(placeholder)
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
            }
            .onChange(of: lines.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private func color(_ style: ConsoleLine.Style) -> Color {
        switch style {
        case .console: .primary.opacity(0.85)
        case .step: .accentColor
        case .program: .green
        case .error: .red
        }
    }
}

// MARK: - Create and edit

enum SettingsSheetMode: Identifiable {
    case create
    case edit(TargetConfig)

    var id: String {
        switch self {
        case .create: "create"
        case .edit(let target): target.id
        }
    }
}

private struct TargetSettingsSheet: View {
    let mode: SettingsSheetMode
    @State private var name: String
    @State private var cpus: Int
    @State private var memoryMB: Int
    let onSave: (String, Int, Int) -> Void
    let onCancel: () -> Void

    static let memoryChoices = [512, 1024, 2048, 3072, 4096, 6144, 8192]

    init(mode: SettingsSheetMode, onSave: @escaping (String, Int, Int) -> Void, onCancel: @escaping () -> Void) {
        self.mode = mode
        self.onSave = onSave
        self.onCancel = onCancel
        switch mode {
        case .create:
            _name = State(initialValue: "")
            _cpus = State(initialValue: TargetPreset.standard.cpus)
            _memoryMB = State(initialValue: TargetPreset.standard.memoryMB)
        case .edit(let target):
            _name = State(initialValue: target.name)
            _cpus = State(initialValue: target.cpus)
            _memoryMB = State(initialValue: target.memoryMB)
        }
    }

    private var isCreating: Bool { if case .create = mode { true } else { false } }
    private var matchingPreset: TargetPreset? {
        TargetPreset.allCases.first { $0.cpus == cpus && $0.memoryMB == memoryMB }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(isCreating ? "New Target" : "Target Settings").font(.title2.bold())
            if isCreating {
                Text("qMora builds a QNX 8.0 image for it and runs it in QEMU on this Mac. Each target has its own disk and can run at the same time as the others.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name", text: $name, prompt: Text("e.g. Robot Arm"))
                .textFieldStyle(.roundedBorder)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Size").font(.headline)
                    HelpButton(.targetSize)
                }
                HStack(spacing: 8) {
                    ForEach(TargetPreset.allCases) { preset in
                        PresetCard(preset: preset, isSelected: preset == matchingPreset)
                            .onTapGesture { cpus = preset.cpus; memoryMB = preset.memoryMB }
                    }
                    PresetCard(preset: nil, isSelected: matchingPreset == nil)
                }
                Text(matchingPreset?.purpose ?? "Custom: any number of cores and any amount of memory.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Form {
                Stepper(value: $cpus, in: 1...8) {
                    LabeledContent("CPU cores", value: "\(cpus)")
                }
                Picker("Memory", selection: $memoryMB) {
                    ForEach(Self.memoryChoices, id: \.self) { mb in
                        Text(mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB").tag(mb)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 110)

            HStack {
                if !isCreating {
                    Text("Takes effect the next time the target starts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                Button(isCreating ? "Create" : "Save") {
                    onSave(name.trimmingCharacters(in: .whitespaces), cpus, memoryMB)
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 520)
    }
}

private struct PresetCard: View {
    /// nil is the Custom card.
    let preset: TargetPreset?
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(preset?.title ?? "Custom").font(.headline)
            Text(verbatim: preset.map {
                TargetConfig(id: "", name: "", cpus: $0.cpus, memoryMB: $0.memoryMB, sshPort: 0).summary
            } ?? "Your values")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
        .background(isSelected ? Color.accentColor.opacity(0.12) : Color.clear, in: .rect(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10)
            .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.3)))
    }
}

// MARK: - Column header

/// The top of a list column: a count on the left, its actions on the right.
struct ColumnHeader<Actions: View>: View {
    let title: String
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 14) {
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            actions
        }
        .buttonStyle(.borderless)
        .labelStyle(.iconOnly)
        .font(.title3)
        .padding(.horizontal, 14)
        .frame(height: 40)
    }
}

// MARK: - Section title with help

extension View {
    /// Puts the section's name and a (?) button where the window title goes.
    func sectionTitle(_ title: String, help topic: HelpTopic) -> some View {
        navigationTitle(title)
            .toolbar(removing: .title)
            .toolbar {
                ToolbarItem(placement: .navigation) {
                    HStack(spacing: 6) {
                        Text(title).font(.title3.weight(.semibold))
                        HelpButton(topic)
                    }
                    .padding(.horizontal, 6)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarSpacer(.flexible)
            }
    }
}
