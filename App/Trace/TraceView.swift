import SwiftUI

/// Lab → Kernel Trace: what the QNX microkernel did, event by event. Which thread ran on each
/// CPU, why the others waited, and the messages between them.
struct TraceView: View {
    @Environment(TraceModel.self) private var model
    @Environment(TargetsModel.self) private var targets
    @Environment(RealtimeModel.self) private var realtime
    @State private var window: ClosedRange<Double> = 0...1
    @State private var selection: ThreadKey?
    @State private var showAllThreads = false

    private var target: TargetConfig? { targets.targets.first { $0.id == model.targetID } }

    /// The control-loop workload restarts qmora-rt, which would end a Real-time measurement.
    private var realtimeBusy: Bool {
        model.workload == .controlLoop && realtime.state.isActive && realtime.targetID == target?.id
    }

    var body: some View {
        Group {
            if targets.targets.isEmpty {
                ContentUnavailableView("No targets yet", systemImage: "cpu",
                                       description: Text("Create a target in Targets first: the trace is recorded on it."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        header
                        controls
                        if let trace = model.trace {
                            summary(trace)
                            timeline(trace)
                            if let selection, let thread = trace.threads[selection] { details(thread, in: trace) }
                        } else if !model.isWorking {
                            placeholder
                        }
                    }
                    .padding(24)
                }
                .scrollIndicators(.never)
            }
        }
        .backdrop(Page.trace.tint)
        .sectionTitle("Kernel Trace", help: .kernelTrace)
        .toolbar { ToolbarItem(placement: .primaryAction) { savedTraces } }
        .onAppear {
            if model.targetID == nil || !targets.targets.contains(where: { $0.id == model.targetID }) {
                model.targetID = targets.targets.first(where: { targets.runtime($0).state == .ready })?.id
                    ?? targets.selection ?? targets.targets.first?.id
            }
            if let trace = model.trace, window.upperBound > trace.duration { window = 0...trace.duration }
        }
        .onChange(of: model.file) {
            selection = nil
            if let trace = model.trace { window = 0...max(trace.duration, 1e-6) }
        }
        .task { await debugLaunch() }
    }

    // MARK: Header and controls

    private var header: some View {
        PageHeader(title: "What did the kernel do?", symbol: Page.trace.symbol, tint: Page.trace.tint,
                   subtitle: "QNX can log every scheduling decision of its microkernel: which thread ran on each CPU, why the others waited, every message and interrupt. Record a few seconds on a target and look at them on a timeline.", help: Page.trace.help)
    }

    private var controls: some View {
        @Bindable var model = model
        return HStack(spacing: 10) {
            Picker("Target", selection: $model.targetID) {
                ForEach(targets.targets) { target in
                    Text("\(target.name)  ·  \(targets.runtime(target).state.title)").tag(Optional(target.id))
                }
            }
            .labelsHidden()
            .fixedSize()
            Picker("Length", selection: $model.seconds) {
                Text("1 s").tag(1)
                Text("2 s").tag(2)
                Text("5 s").tag(5)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .help("How long to record. Two seconds is already hundreds of thousands of events.")
            Picker("While recording", selection: $model.workload) {
                ForEach(TraceModel.Workload.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            .help("Run qMora's control loop at priority 63 and a CPU hog at 9 during the recording, to see priorities at work.")
            switch model.state {
            case .working(let step):
                ProgressView().controlSize(.small)
                Text(step).foregroundStyle(.secondary).lineLimit(1)
                Button("Cancel") { model.cancel() }
            case .idle, .failed:
                Button("Record", systemImage: "record.circle") {
                    if let target { model.record(on: target, targets: targets) }
                }
                .buttonStyle(.borderedProminent)
                .disabled(target == nil || realtimeBusy)
                .help(realtimeBusy ? "Real-time is measuring this target: stop it first, the recording restarts the same programs." : "")
            }
            Spacer(minLength: 0)
        }
        .overlay(alignment: .bottomLeading) {
            if case .failed(let reason) = model.state {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.callout)
                    .offset(y: 26)
            }
        }
        .padding(.bottom, model.state.isFailed ? 22 : 0)
    }

    private var savedTraces: some View {
        let files = ((try? FileManager.default.contentsOfDirectory(at: TraceModel.folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "txt" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        return Menu {
            ForEach(files.prefix(20), id: \.self) { file in
                Button(file.deletingPathExtension().lastPathComponent) { model.open(file) }
            }
            if files.isEmpty { Text("No saved traces yet") }
            Divider()
            Button("Show in Finder") {
                try? Paths.ensure(TraceModel.folder)
                NSWorkspace.shared.open(TraceModel.folder)
            }
        } label: {
            Label("Saved Traces", systemImage: "clock.arrow.circlepath")
        }
        .fixedSize()
        .help("Every trace is kept in ~/.qmora/traces, with its .kev for QNX's own tools")
    }

    private var placeholder: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Try it with the control loop", systemImage: "lightbulb")
                .font(.headline)
            Text("With “Control loop (63) + load (9)”, the trace shows QNX's scheduler at work: the load keeps a CPU busy all the time, yet every millisecond the control loop takes the CPU at once, because its priority is higher. Zoom in until single runs show up.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: 900, alignment: .leading)
        .surface(12)
    }

    // MARK: Summary

    private func summary(_ trace: TraceData) -> some View {
        let switches = trace.cpuSlices.reduce(0) { $0 + $1.count }
        let messages = trace.messages.filter { $0.kind != .reply }.count
        let interrupts = trace.interrupts.reduce(0) { $0 + $1.count }
        let stats = HStack(alignment: .top, spacing: 12) {
            stat(TraceTimeline.duration(trace.duration), "recorded on \(model.targetName ?? trace.nodeName)")
            stat(trace.eventCount.formatted(.number.locale(.qmora)), "kernel events")
            stat(switches.formatted(.number.locale(.qmora)), "context switches")
            stat(messages.formatted(.number.locale(.qmora)), "messages and pulses")
            stat(interrupts.formatted(.number.locale(.qmora)), "interrupts")
        }
        let load = VStack(alignment: .leading, spacing: 4) {
                    ForEach(trace.processLoad.prefix(4), id: \.pid) { item in
                    HStack(spacing: 6) {
                        Circle().fill(TraceColors.color(for: trace.processName(item.pid))).frame(width: 8, height: 8)
                        Text(trace.processName(item.pid)).font(.caption).lineLimit(1)
                        Spacer(minLength: 8)
                        Text(TraceTimeline.duration(Double(item.time) / trace.cyclesPerSecond))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 210)
            .padding(12)
            .surface(10)
            .help("CPU time per process over the whole trace")
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) { stats; load }
            VStack(alignment: .leading, spacing: 12) { stats; load }
        }
    }

    private func stat(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value).font(.title3.weight(.semibold).monospacedDigit())
            Text(label).font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(minWidth: 110, alignment: .leading)
        .surface(10)
    }

    // MARK: Timeline

    /// Rows depend only on the trace and "show all": built once, not on every zoom or pan frame
    /// (busy fractions walk every CPU slice of the trace).
    @State private var rowCache = RowCache()

    final class RowCache {
        var key = ""
        var rows: [TimelineRow] = []
    }

    private func rows(_ trace: TraceData) -> [TimelineRow] {
        let key = "\(model.file?.path ?? "")|\(showAllThreads)|\(trace.duration)"
        if rowCache.key == key { return rowCache.rows }
        let rows = buildRows(trace)
        rowCache.key = key
        rowCache.rows = rows
        return rows
    }

    private func buildRows(_ trace: TraceData) -> [TimelineRow] {
        var rows = (0..<trace.cpuCount).map { cpu in
            TimelineRow(id: "cpu\(cpu)", kind: .cpu(cpu), title: "CPU \(cpu)",
                        subtitle: trace.cpuBusyFraction(cpu).formatted(.percent.precision(.fractionLength(0)).locale(.qmora)) + " busy",
                        color: .gray)
        }
        let threads = trace.threads.values
            .filter { $0.runTime > 0 && !trace.isIdle($0.key) }
            .sorted { ($0.highestPriority, $0.runTime) > ($1.highestPriority, $1.runTime) }
        for thread in threads.prefix(showAllThreads ? 400 : 28) {
            let process = trace.processName(thread.key.pid)
            let name = thread.name.map { "\(process) · \($0)" } ?? "\(process) · \(thread.key.tid)"
            rows.append(TimelineRow(id: "\(thread.key.pid).\(thread.key.tid)", kind: .thread(thread.key), title: name,
                                    subtitle: "prio \(thread.highestPriority)", color: TraceColors.color(for: process)))
        }
        return rows
    }

    private func timeline(_ trace: TraceData) -> some View {
        let rows = rows(trace)
        let shown = rows.count - trace.cpuCount
        let total = trace.threads.values.filter { $0.runTime > 0 && !trace.isIdle($0.key) }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("Timeline").font(.headline)
                HelpButton(.traceTimeline)
                Text(TraceTimeline.duration(window.upperBound - window.lowerBound) + " shown")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                legend
                Divider().frame(height: 16)
                Button("Zoom In", systemImage: "plus.magnifyingglass") { zoom(0.25, trace) }
                Button("Zoom Out", systemImage: "minus.magnifyingglass") { zoom(4, trace) }
                Button("Whole Trace", systemImage: "arrow.left.and.right") { window = 0...max(trace.duration, 1e-6) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            TraceTimeline(trace: trace, rows: rows, window: $window, selection: $selection)
                // A new view per trace: its trackpad monitor captures the trace it was made with.
                .id(model.file)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.secondary.opacity(0.25)))
            HStack {
                Text("Threads that ran, highest priority first. Pinch or ⌘-scroll to zoom, scroll sideways or drag to move, double-click to zoom in, click a thread for its details.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if total > 28 {
                    Toggle(showAllThreads ? "All \(total) threads" : "Showing \(shown) of \(total) threads", isOn: $showAllThreads)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
            }
        }
    }

    private var legend: some View {
        HStack(spacing: 12) {
            legendItem(Rectangle().fill(.secondary).frame(width: 14, height: 9), "running")
            legendItem(Rectangle().fill(.secondary.opacity(0.3)).frame(width: 14, height: 6), "ready")
            legendItem(Rectangle().fill(.secondary.opacity(0.4)).frame(width: 14, height: 2), "blocked")
            legendItem(Rectangle().fill(.orange).frame(width: 14, height: 2), "message")
            legendItem(Rectangle().fill(.purple).frame(width: 14, height: 2), "pulse")
            legendItem(Rectangle().fill(.yellow).frame(width: 2, height: 8), "interrupt")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendItem(_ swatch: some View, _ label: String) -> some View {
        HStack(spacing: 4) { swatch; Text(label) }
    }

    private func zoom(_ factor: Double, _ trace: TraceData) {
        let span = window.upperBound - window.lowerBound
        let center = (window.lowerBound + window.upperBound) / 2
        let newSpan = min(max(span * factor, 2e-6), trace.duration)
        let lower = min(max(center - newSpan / 2, 0), max(trace.duration - newSpan, 0))
        window = lower...(lower + newSpan)
    }

    // MARK: Thread details

    private func details(_ thread: TraceThread, in trace: TraceData) -> some View {
        var byState: [ThreadState: UInt64] = [:]
        var priorities = Set<UInt8>()
        for span in thread.spans {
            byState[span.state, default: 0] += span.end - span.start
            if span.state == .running || span.state == .ready { priorities.insert(span.priority) }
        }
        let total = max(byState.values.reduce(0, +), 1)
        let sent = trace.messages.filter { $0.from == thread.key && $0.kind != .reply }.count
        let received = trace.messages.filter { $0.to == thread.key && $0.kind != .reply }.count
        let runs = thread.spans.filter { $0.state == .running }.count
        let readyWaits = thread.spans.filter { $0.state == .ready }.map { Double($0.end - $0.start) / trace.cyclesPerSecond }
        let worstWait = readyWaits.max() ?? 0
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(TraceColors.color(for: trace.processName(thread.key.pid))).frame(width: 10, height: 10)
                Text(trace.threadName(thread.key)).font(.headline)
                Text("pid \(thread.key.pid) · tid \(thread.key.tid)").font(.caption.monospaced()).foregroundStyle(.secondary)
                Spacer()
                Button("Close", systemImage: "xmark") { selection = nil }.labelStyle(.iconOnly).buttonStyle(.borderless)
            }
            HStack(alignment: .top, spacing: 12) {
                stat(priorities.sorted().map(String.init).joined(separator: ", "), priorities.count > 1 ? "priorities (inherited or changed)" : "priority")
                stat(runs.formatted(.number.locale(.qmora)), "times it ran")
                stat(TraceTimeline.duration(Double(thread.runTime) / trace.cyclesPerSecond), "on a CPU")
                stat(TraceTimeline.duration(worstWait), "longest wait for a CPU")
                stat("\(sent) / \(received)", "messages sent / received")
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(byState.sorted { $0.value > $1.value }.prefix(6), id: \.key) { state, time in
                    HStack(spacing: 8) {
                        Text(state.title).font(.caption).frame(width: 300, alignment: .leading)
                        ProgressView(value: Double(time) / Double(total)).frame(width: 160)
                        Text((Double(time) / Double(total)).formatted(.percent.precision(.fractionLength(1)).locale(.qmora)))
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .padding(16)
        .surface(12)
    }

    /// `--args -qmoraArea trace -qmoraOpenTrace /path/to/trace.txt` opens a saved trace;
    /// `-qmoraTraceWindow 0.5:0.52` zooms to that range (seconds), `-qmoraTraceSelect pid.tid` selects a thread.
    private func debugLaunch() async {
        #if DEBUG
        let defaults = LaunchArguments.shared
        // `-qmoraRecordTrace YES`: what the Record button does, on the chosen target.
        if defaults.bool(forKey: "qmoraRecordTrace"), let target {
            model.record(on: target, targets: targets)
            while model.isWorking || model.trace == nil {
                if case .failed = model.state { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        if let path = defaults.string(forKey: "qmoraOpenTrace") {
            model.open(URL(filePath: path))
            while model.trace == nil || model.isWorking { try? await Task.sleep(for: .milliseconds(200)) }
        }
        if let range = defaults.string(forKey: "qmoraTraceWindow")?.split(separator: ":").compactMap({ Double($0) }), range.count == 2 {
            try? await Task.sleep(for: .milliseconds(300))
            window = range[0]...range[1]
        }
        // `-qmoraTraceSelect control-loop`: the first thread whose name contains that.
        if let name = defaults.string(forKey: "qmoraTraceSelect"), let trace = model.trace {
            selection = trace.threads.values.filter { trace.threadName($0.key).contains(name) }
                .max { $0.runTime < $1.runTime }?.key
        }
        #endif
    }
}

private extension TraceModel.State {
    var isFailed: Bool { if case .failed = self { true } else { false } }
}
