import Charts
import SwiftUI

struct RealtimeView: View {
    @Environment(RealtimeModel.self) private var model
    @Environment(TargetsModel.self) private var targets

    var body: some View {
        Group {
            if targets.targets.isEmpty {
                ContentUnavailableView("No targets yet", systemImage: "cpu",
                                       description: Text("Create a target in Targets first: the measurements run on it."))
            } else {
                ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        controls
                        if let caption = model.demoCaption {
                            Label(caption, systemImage: "play.circle.fill")
                                .font(.callout.weight(.medium))
                                .padding(10)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color.qAccent.opacity(0.12), in: .rect(cornerRadius: 8))
                        }
                        content
                    }
                    .padding(24)
                    .frame(maxWidth: 1100, alignment: .leading)
                    .frame(maxWidth: .infinity)
                    Color.clear.frame(height: 1).id("bottom")
                }
                .scrollIndicators(.never)
                .edgeFade()
                .onChange(of: model.windows.count) {
                    // Debug: `-qmoraRealtimeScroll YES` keeps the bottom in view, for screenshots.
                    if LaunchArguments.shared.bool(forKey: "qmoraRealtimeScroll") { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                }
            }
        }
        .backdrop(Page.realtime.tint)
        .sectionTitle("Real-time", help: .realtime)
        .onAppear {
            if model.targetID == nil || !targets.targets.contains(where: { $0.id == model.targetID }) {
                model.targetID = targets.targets.first(where: { targets.runtime($0).state == .ready })?.id
                    ?? targets.selection ?? targets.targets.first?.id
            }
        }
        .task { await debugLaunch() }
    }

    private var target: TargetConfig? { targets.targets.first { $0.id == model.targetID } }

    // MARK: Header and controls

    private var header: some View {
        PageHeader(title: "Does the control loop react on time?", symbol: Page.realtime.symbol, tint: Page.realtime.tint,
                   subtitle: "A sensor fires every millisecond and a control loop on QNX must react to it. Add load, change the loop's priority, and watch its response time.", help: Page.realtime.help)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                targetPicker
                switch model.state {
                case .measuring:
                    Button("Stop", systemImage: "stop.fill") { model.stop() }
                    if model.isRunningDemo {
                        Button("Skip Experiment") { model.cancelDemo() }
                    } else {
                        Button("Run Experiment", systemImage: "play.square.stack") { model.runDemo() }
                    }
                    HelpButton(.experiment)
                case .preparing(let step):
                    ProgressView().controlSize(.small)
                    Text(step).foregroundStyle(.secondary)
                    Button("Cancel") { model.stop() }
                case .idle, .failed:
                    Button("Start Measuring", systemImage: "waveform.path.ecg") {
                        if let target { model.start(on: target, targets: targets) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(target == nil)
                    Button("Run Experiment", systemImage: "play.square.stack") {
                        if let target { model.start(on: target, targets: targets, demo: true) }
                    }
                    .disabled(target == nil)
                    HelpButton(.experiment)
                }
                Spacer()
            }
            .controlSize(.large)

            if case .failed(let reason) = model.state {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }

            HStack(alignment: .top, spacing: 12) {
                SettingCard(title: "Control loop priority", help: .controlPriority) {
                    Picker("Priority", selection: Binding(get: { model.priority }, set: { model.setPriority($0) })) {
                        ForEach(RealtimeModel.priorityChoices, id: \.0) { value, title in
                            Text(title).tag(value)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(model.isRunningDemo)
                }
                SettingCard(title: "CPU load", help: .cpuLoad) {
                    Toggle(isOn: Binding(get: { model.loadOn }, set: { model.setLoad($0) })) {
                        Text("Simulated AI: a busy thread on every CPU, priority 9")
                    }
                    .toggleStyle(.switch)
                    .disabled(model.isRunningDemo)
                }
                .frame(maxWidth: 360)
            }
        }
    }

    private var targetPicker: some View {
        Menu {
            ForEach(targets.targets) { target in
                Button("\(target.name)  ·  \(target.summary)  ·  \(targets.runtime(target).state.title)") {
                    model.targetID = target.id
                }
            }
        } label: {
            if let target {
                HStack(spacing: 6) {
                    StatusDot(state: targets.runtime(target).state)
                    Text(target.name)
                }
            } else {
                Text("Choose Target")
            }
        }
        .fixedSize()
        .disabled(model.state.isActive)
        .help("The QNX target to measure. qMora starts it if it is off.")
    }

    // MARK: Results

    @ViewBuilder private var content: some View {
        if model.phases.isEmpty && !model.state.isActive {
            ContentUnavailableView {
                Label("Not measuring", systemImage: "waveform.path.ecg")
            } description: {
                Text("Start Measuring builds qmora-rt, copies it to the target and runs it. Run Experiment does the same and then walks through four settings for you.")
            }
            .frame(minHeight: 260)
        } else {
            stats
            chartCard
            HStack(alignment: .top, spacing: 12) {
                histogramCard
                resultsCard
            }
            threadsCard
            Card(title: "Probe output", help: .console) {
                ConsoleView(lines: model.log, placeholder: "Messages from qmora-rt and qmora-load appear here.")
                    .frame(height: 140)
                    .clipShape(.rect(cornerRadius: 8))
            }
            emulationNote
        }
    }

    private var stats: some View {
        let phase = model.currentPhase
        let recent = model.windows.suffix(4)
        let rate = recent.isEmpty ? 0 : Double(recent.map(\.count).reduce(0, +)) / (Double(recent.count) * 0.25)
        return HStack(spacing: 12) {
            StatTile(title: "Average response", value: phase.map { $0.count == 0 ? "–" : Self.format($0.averageNS) } ?? "–",
                     symbol: "gauge.with.dots.needle.33percent", tint: .accentColor)
            StatTile(title: "99% respond within", value: phase?.p99 ?? "–",
                     symbol: "checkmark.seal", tint: (phase?.p99Late ?? false) ? .red : .green)
            StatTile(title: "Worst response", value: phase.map { $0.count == 0 ? "never ran" : Self.format($0.worstNS) } ?? "–",
                     symbol: "exclamationmark.arrow.triangle.2.circlepath",
                     tint: (phase?.worstNS ?? 0) > RealtimeModel.periodMS * 1_000_000 ? .red : .green)
            StatTile(title: "Missed 1 ms deadline",
                     value: phase.map { $0.events == 0 ? "–" : Self.percent($0) } ?? "–",
                     symbol: "clock.badge.exclamationmark",
                     tint: (phase?.missed ?? 0) > 0 ? .red : .green)
        }
        .overlay(alignment: .topTrailing) {
            Text(rate > 0 ? "Since the last change · \(Int(rate)) sensor events/s" : "Since the last change")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .offset(y: -16)
        }
    }

    private var chartCard: some View {
        Card(title: "Response latency over time", help: .responseLatency) {
            let windows = model.windows
            let phases = model.phases
            let now = max(model.windows.last?.time ?? 0, 1)
            let start = max(0, now - 60)
            Chart {
                // Only load phases still on screen: one that ended before `start` would give a
                // rectangle that runs backwards, and Charts draws it over the sidebar.
                ForEach(phases.filter { $0.load && ($0.end ?? now) > start }) { phase in
                    RectangleMark(xStart: .value("Start", max(phase.start, start)),
                                  xEnd: .value("End", phase.end ?? now))
                        .foregroundStyle(Color.orange.opacity(0.10))
                }
                RuleMark(y: .value("Deadline", 1000.0))
                    .foregroundStyle(.red.opacity(0.6))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .annotation(position: .top, alignment: .leading) {
                        Text("1 ms deadline").font(.caption2).foregroundStyle(.red)
                    }
                ForEach(windows.filter { $0.time >= start && $0.count > 0 }) { window in
                    LineMark(x: .value("Time", window.time), y: .value("µs", Self.micro(window.worstNS)),
                             series: .value("Series", "Worst"))
                        .foregroundStyle(by: .value("Series", "Worst"))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Time", window.time), y: .value("µs", Self.micro(window.averageNS)),
                             series: .value("Series", "Average"))
                        .foregroundStyle(by: .value("Series", "Average"))
                        .interpolationMethod(.monotone)
                }
            }
            .chartForegroundStyleScale(["Worst": Color.red, "Average": Color.qAccent])
            .chartPlotStyle { $0.clipped() }
            .chartXScale(domain: start...max(now, start + 10))
            .chartYScale(domain: 1...100_000, type: .log)
            .chartYAxis {
                AxisMarks(values: [1, 10, 100, 1_000, 10_000, 100_000]) { value in
                    AxisGridLine()
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(Self.axisLabel(v)) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v)) s") } }
                }
            }
            .chartLegend(position: .top, alignment: .trailing)
            .frame(height: 240)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(Color.orange.opacity(0.25)).frame(width: 14, height: 10)
                Text("CPU load on").font(.caption).foregroundStyle(.secondary)
                Text("· Log scale: each line is ten times the one below.").font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private var histogramCard: some View {
        Card(title: "How the responses spread", help: .responseLatency) {
            let buckets = model.currentPhase?.buckets ?? []
            let total = max(buckets.reduce(0, +), 1)
            Chart {
                ForEach(Array(buckets.enumerated()), id: \.offset) { index, value in
                    BarMark(x: .value("Latency", RealtimeModel.bucketTitles[index]),
                            y: .value("Share", Double(value) / Double(total)))
                        .foregroundStyle(index >= RealtimeModel.firstLateBucket ? Color.red : Color.green)
                }
            }
            .chartXScale(domain: RealtimeModel.bucketTitles)
            .chartYAxis {
                AxisMarks(format: FloatingPointFormatStyle<Double>.Percent().precision(.fractionLength(0)))
            }
            .frame(height: 180)
            Text("Upper bound of each bar (µ = µs, m = ms), since the last change. Red bars missed the 1 ms deadline.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var resultsCard: some View {
        Card(title: "Results", help: .experiment) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("Priority"); Text("Load"); Text("Average"); Text("99% within"); Text("Worst"); Text("Missed")
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                Divider()
                ForEach(model.phases.filter { $0.events > 0 }.suffix(8)) { phase in
                    GridRow {
                        Text("\(phase.priority)").monospacedDigit()
                        Text(phase.load ? "On" : "Off")
                        Text(phase.count == 0 ? "never ran" : Self.format(phase.averageNS)).monospacedDigit()
                        Text(phase.p99).monospacedDigit()
                            .foregroundStyle(phase.p99Late ? .red : .green)
                        Text(phase.count == 0 ? "–" : Self.format(phase.worstNS)).monospacedDigit()
                            .foregroundStyle(phase.worstNS > RealtimeModel.periodMS * 1_000_000 ? .red : .primary)
                        Text(Self.percent(phase)).monospacedDigit()
                            .foregroundStyle(phase.missed > 0 ? .red : .primary)
                    }
                    .font(.callout)
                    .fontWeight(phase.id == model.currentPhase?.id ? .semibold : .regular)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var threadsCard: some View {
        @Bindable var model = model
        return Card(title: "Threads on the target", help: .threadTable) {
            HStack {
                Text("Live from `pidin`, once a second.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Toggle("Show all processes", isOn: $model.showAllThreads).toggleStyle(.checkbox)
            }
            let rows = model.visibleThreads
            Table(rows) {
                TableColumn("Process") { Text($0.process).fontWeight($0.process.hasPrefix("qmora") ? .medium : .regular) }
                TableColumn("Thread") { row in
                    Text(row.thread)
                        .fontWeight(row.thread == "control-loop" ? .semibold : .regular)
                        .foregroundStyle(row.thread == "control-loop" ? Color.qAccent : .primary)
                }
                TableColumn("PID") { Text($0.pid).monospacedDigit() }.width(70)
                TableColumn("TID") { Text($0.tid).monospacedDigit() }.width(40)
                TableColumn("Priority") { row in
                    Text("\(row.priorityNumber)").monospacedDigit().fontWeight(.semibold)
                }.width(60)
                TableColumn("Policy") { Text($0.policy) }.width(90)
                TableColumn("State") { row in
                    Text(row.state).foregroundStyle(row.state == "READY" || row.state == "RUNNING" ? .orange : .secondary)
                }.width(100)
                TableColumn("CPU") { Text($0.cpu).monospacedDigit() }.width(40)
            }
            .frame(height: model.showAllThreads ? 320 : CGFloat(max(rows.count, 4)) * 26 + 32)
        }
    }

    private var emulationNote: some View {
        HStack(spacing: 6) {
            Image(systemName: "info.circle")
            Text(Paths.usesHardwareAcceleration
                 ? "Hardware-accelerated target: numbers are close to real hardware, except when macOS pauses the virtual CPU."
                 : "Emulated CPU: absolute numbers are higher than on real hardware. Compare the settings with each other.")
            HelpButton(.emulationTiming)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    // MARK: Formatting

    static func micro(_ ns: Int) -> Double { max(Double(ns) / 1000, 1) }

    static func format(_ ns: Int) -> String {
        if ns >= 1_000_000 { return String(format: "%.1f ms", Double(ns) / 1_000_000) }
        return "\(Int((Double(ns) / 1000).rounded())) µs"
    }

    /// Share of missed deadlines; a few misses never round down to a reassuring 0.0 %.
    static func percent(_ phase: RealtimeModel.Phase) -> String {
        if phase.missed > 0 && phase.missedFraction < 0.001 { return "<0.1%" }
        return phase.missedFraction.formatted(.percent.precision(.fractionLength(1)).locale(.qmora))
    }

    static func axisLabel(_ us: Double) -> String {
        us >= 1000 ? "\(Int(us / 1000)) ms" : "\(Int(us)) µs"
    }

    // MARK: Debug

    /// `--args -qmoraArea realtime -qmoraRealtimeStart YES` starts measuring on the selected
    /// target; `-qmoraRealtimeDemo YES` runs the experiment.
    private func debugLaunch() async {
        let defaults = LaunchArguments.shared
        let demo = defaults.bool(forKey: "qmoraRealtimeDemo")
        guard demo || defaults.bool(forKey: "qmoraRealtimeStart") else { return }
        defaults.removeObject(forKey: "qmoraRealtimeDemo")
        defaults.removeObject(forKey: "qmoraRealtimeStart")
        try? await Task.sleep(for: .milliseconds(500))
        if let target, !model.state.isActive { model.start(on: target, targets: targets, demo: demo) }
    }
}

// MARK: - Pieces

private struct Card<Content: View>: View {
    let title: String
    let help: HelpTopic
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(title).font(.headline)
                HelpButton(help)
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(12)
    }
}

private struct SettingCard<Content: View>: View {
    let title: String
    let help: HelpTopic
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).font(.subheadline.weight(.semibold))
                HelpButton(help)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(10)
    }
}

private struct StatTile: View {
    let title: String
    let value: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .contentTransition(.numericText())
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 80, alignment: .topLeading)
        .surface(10)
        .animation(.smooth, value: value)
    }
}
