import Charts
import SwiftUI

/// Crash a driver and watch QNX carry on: the microkernel keeps everything else running and
/// the High Availability Manager brings the driver back.
struct ResilienceView: View {
    @Environment(ResilienceModel.self) private var model
    @Environment(TargetsModel.self) private var targets

    var body: some View {
        Group {
            if targets.targets.isEmpty {
                ContentUnavailableView("No targets yet", systemImage: "cpu",
                                       description: Text("Create a target in Targets first: the demo runs on it."))
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        comparison
                        controls
                        if model.state == .running || !model.outages.isEmpty {
                            stats
                            HStack(alignment: .top, spacing: 12) {
                                readsCard
                                servicesCard.frame(maxWidth: 400)
                            }
                            outagesCard
                            ResilienceCard(title: "Output", help: .console) {
                                ConsoleView(lines: model.log, placeholder: "")
                                    .frame(height: 130)
                                    .clipShape(.rect(cornerRadius: 8))
                            }
                        }
                    }
                    .padding(24)
                    .frame(maxWidth: 1100, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.never)
                .edgeFade()
            }
        }
        .sectionTitle("Resilience", help: .resilience)
        .onAppear {
            if model.targetID == nil || !targets.targets.contains(where: { $0.id == model.targetID }) {
                model.targetID = targets.targets.first(where: { targets.runtime($0).state == .ready })?.id
                    ?? targets.selection ?? targets.targets.first?.id
            }
        }
        .task { await debugLaunch() }
    }

    private var target: TargetConfig? { targets.targets.first { $0.id == model.targetID } }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Crash a driver. Watch QNX carry on.")
                .font(.title2.weight(.semibold))
            Text("A sensor driver serves /dev/qmora-sensor and an application reads it 50 times a second. Crash the driver and see what breaks, what doesn't, and how fast it comes back.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var comparison: some View {
        HStack(alignment: .top, spacing: 12) {
            Explainer(symbol: "square.stack.3d.down.forward", tint: .orange, title: "Monolithic kernel (Linux)",
                      text: "Drivers run inside the kernel, sharing its memory. A bad pointer in one driver can corrupt the kernel and take the whole machine down.")
            Explainer(symbol: "circle.grid.cross", tint: .green, title: "Microkernel (QNX)",
                      text: "The kernel only schedules and passes messages. Drivers are ordinary processes: if one crashes, only it dies, and it can be restarted while everything else keeps running.")
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(targets.targets) { target in
                        Button("\(target.name)  ·  \(targets.runtime(target).state.title)") { model.targetID = target.id }
                    }
                } label: {
                    if let target {
                        HStack(spacing: 6) { StatusDot(state: targets.runtime(target).state); Text(target.name) }
                    } else {
                        Text("Choose Target")
                    }
                }
                .fixedSize()
                .disabled(model.state.isActive)
                switch model.state {
                case .running:
                    Button("Stop Demo", systemImage: "stop.fill") { model.stop() }
                case .preparing(let step):
                    ProgressView().controlSize(.small)
                    Text(step).foregroundStyle(.secondary)
                    Button("Cancel") { model.stop() }
                case .idle, .failed:
                    Button("Start Demo", systemImage: "play.fill") {
                        if let target { model.start(on: target, targets: targets) }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(target == nil)
                }
                Spacer()
            }
            .controlSize(.large)
            if case .failed(let reason) = model.state {
                Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).textSelection(.enabled)
            }
            if model.state == .running {
                HStack(spacing: 12) {
                    Button {
                        model.crash()
                    } label: {
                        Label("Crash the Driver", systemImage: "bolt.trianglebadge.exclamationmark.fill")
                            .padding(.horizontal, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .disabled(!model.driverUp || model.isBusy)
                    HelpButton(.crash)
                    Divider().frame(height: 24)
                    Toggle(isOn: Binding(get: { model.guarded }, set: { model.setGuarded($0) })) {
                        Text("ham restarts the driver")
                    }
                    .toggleStyle(.switch)
                    .disabled(model.isBusy)
                    HelpButton(.ham)
                    if !model.driverUp && !model.guarded {
                        Button("Start Driver by Hand", systemImage: "hand.raised") { model.startDriverByHand() }
                            .disabled(model.isBusy)
                    }
                    Spacer()
                }
            }
        }
    }

    // MARK: Results

    private var stats: some View {
        HStack(spacing: 12) {
            Tile(title: "Driver", value: model.driverUp ? "Running" : "Down",
                 detail: model.driverUp ? "PID \(model.driverPID.map(String.init) ?? "?")" : "reads are failing",
                 symbol: model.driverUp ? "checkmark.circle.fill" : "xmark.octagon.fill",
                 tint: model.driverUp ? .green : .red)
            Tile(title: "Crashes", value: "\(model.outages.count)",
                 detail: model.guarded ? "ham is watching" : "nobody is watching",
                 symbol: "bolt.fill", tint: .orange)
            Tile(title: "Last recovery", value: model.lastRecovery?.downMS.map { "\($0) ms" } ?? "–",
                 detail: model.lastRecovery.map { $0.guarded ? "restarted by ham" : "started by hand" } ?? "no crash yet",
                 symbol: "arrow.clockwise.circle.fill", tint: .accentColor)
            Tile(title: "Reads lost", value: model.lastRecovery?.failedReads.map(String.init) ?? "–",
                 detail: "in the last outage", symbol: "doc.badge.ellipsis", tint: .secondary)
        }
    }

    private var readsCard: some View {
        ResilienceCard(title: "What the application sees", help: .crash) {
            let now = max(model.windows.last?.time ?? 0, 1)
            let start = max(0, now - 30)
            Chart {
                ForEach(model.windows.filter { $0.time >= start }) { window in
                    BarMark(x: .value("Time", window.time), y: .value("Reads", window.ok), width: .fixed(5))
                        .foregroundStyle(by: .value("Result", "Worked"))
                    BarMark(x: .value("Time", window.time), y: .value("Reads", window.failed), width: .fixed(5))
                        .foregroundStyle(by: .value("Result", "Failed"))
                }
                ForEach(model.outages.filter { $0.time >= start }) { outage in
                    RuleMark(x: .value("Crash", outage.time))
                        .foregroundStyle(.red.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .annotation(position: .top, alignment: .leading) {
                            Text(outage.downMS.map { "back in \($0) ms" } ?? "down").font(.caption2).foregroundStyle(.red)
                        }
                }
            }
            .chartForegroundStyleScale(["Worked": Color.green, "Failed": Color.red])
            .chartXScale(domain: start...max(now, start + 10))
            .chartXAxis {
                AxisMarks(values: .automatic(desiredCount: 6)) { value in
                    AxisGridLine()
                    AxisValueLabel { if let v = value.as(Double.self) { Text("\(Int(v)) s") } }
                }
            }
            .chartYAxisLabel("reads per ¼ s")
            .chartLegend(position: .top, alignment: .trailing)
            .frame(height: 200)
        }
    }

    private var servicesCard: some View {
        ResilienceCard(title: "Everything else kept running", help: .microkernel) {
            Text("System processes and their PIDs, live from pidin. Same PID = never restarted.")
                .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 7) {
                ForEach(model.services) { service in
                    GridRow {
                        Image(systemName: icon(for: service))
                            .foregroundStyle(color(for: service))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(service.name).font(.callout.monospaced())
                            Text(service.role).font(.caption2).foregroundStyle(.secondary)
                        }
                        Text(service.pid ?? "–").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func icon(for service: ResilienceModel.Service) -> String {
        if service.pid == nil { return "xmark.circle.fill" }
        return service.unchanged ? "checkmark.circle.fill" : "arrow.clockwise.circle.fill"
    }

    private func color(for service: ResilienceModel.Service) -> Color {
        if service.pid == nil { return .red }
        return service.unchanged ? .green : .orange
    }

    private var outagesCard: some View {
        ResilienceCard(title: "Crashes", help: .ham) {
            if model.outages.isEmpty {
                Text("No crash yet. Press Crash the Driver.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.outages.reversed()) { outage in
                HStack(spacing: 10) {
                    Image(systemName: outage.downMS == nil ? "xmark.octagon.fill" : "checkmark.circle.fill")
                        .foregroundStyle(outage.downMS == nil ? .red : .green)
                    Text(String(format: "%.1f s", outage.time)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    if let down = outage.downMS {
                        Text("Back in **\(down) ms** as PID \(outage.newPID.map(String.init) ?? "?"), \(outage.guarded ? "restarted by ham" : "started by hand"); \(outage.failedReads ?? 0) read\(outage.failedReads == 1 ? "" : "s") failed.")
                    } else {
                        Text(outage.guarded ? "Crashed; ham is restarting it…" : "Crashed and nobody restarts it: reads keep failing (\(outage.error)).")
                    }
                    Spacer()
                }
                .font(.callout)
            }
        }
    }

    /// `--args -qmoraArea resilience -qmoraResilienceDemo YES`: start, crash twice with ham,
    /// then once without it, then start the driver by hand.
    private func debugLaunch() async {
        guard UserDefaults.standard.bool(forKey: "qmoraResilienceDemo"), let target, !model.state.isActive else { return }
        model.start(on: target, targets: targets)
        func wait(_ seconds: Double) async { try? await Task.sleep(for: .seconds(seconds)) }
        while model.state != .running { if case .failed = model.state { return }; await wait(0.5) }
        await wait(3); model.crash()
        await wait(3); model.crash()
        await wait(3); model.setGuarded(false)
        await wait(2); model.crash()
        await wait(3); model.startDriverByHand()
        await wait(2); model.setGuarded(true)
    }
}

private struct Explainer: View {
    let symbol: String
    let tint: Color
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.title2).foregroundStyle(tint).frame(width: 30)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
    }
}

private struct Tile: View {
    let title: String
    let value: String
    let detail: String
    let symbol: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title.weight(.semibold).monospacedDigit()).foregroundStyle(tint)
                .contentTransition(.numericText()).lineLimit(1).minimumScaleFactor(0.6)
            Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 92, alignment: .topLeading)
        .background(.background.secondary, in: .rect(cornerRadius: 10))
        .animation(.smooth, value: value)
    }
}

private struct ResilienceCard<Content: View>: View {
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
        .background(.background.secondary, in: .rect(cornerRadius: 12))
    }
}
