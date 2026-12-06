import Charts
import SwiftUI

/// One target, live: the system, CPU load, the Real-time and Resilience demos, and its threads.
struct DashboardView: View {
    @State private var monitor: TargetMonitor

    init(target: TargetEndpoint) {
        _monitor = State(initialValue: TargetMonitor(target: target))
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            ScrollView {
                VStack(spacing: 16) {
                    ConnectionBanner(monitor: monitor, now: context.date)
                    if let status = monitor.status {
                        SystemCard(status: status)
                        LoadCard(status: status, points: monitor.load)
                        RealtimeCard(probe: status.probes.realtime, points: monitor.latency)
                        ResilienceCard(probe: status.probes.resilience, points: monitor.driver)
                        NavigationLink {
                            ThreadsView(monitor: monitor)
                        } label: {
                            ThreadsCard(status: status)
                        }
                        .buttonStyle(.plain)
                        Text("Read from qmora-status (PID \(status.server.pid), priority \(status.server.priority)) on the target. It only reads, and below any control loop.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                    } else if monitor.error == nil {
                        ProgressView("Connecting…").padding(.top, 60)
                    }
                }
                .padding()
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(monitor.target.source == .bonjour || monitor.status?.host == "noname" ? monitor.target.name : (monitor.status?.host ?? monitor.target.name))
        .navigationBarTitleDisplayMode(.large)
        .onAppear { monitor.viewerAppeared() }
        .onDisappear { monitor.viewerDisappeared() }
    }
}

// MARK: - Cards

struct Card<Content: View>: View {
    let title: String
    let symbol: String
    var trailing: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(title, systemImage: symbol).font(.headline)
                Spacer()
                if let trailing { Text(trailing).font(.subheadline).foregroundStyle(.secondary) }
            }
            content
        }
        .padding()
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 22))
    }
}

private struct ConnectionBanner: View {
    let monitor: TargetMonitor
    let now: Date

    var body: some View {
        let live = monitor.isLive(at: now)
        HStack(spacing: 8) {
            Circle().fill(live ? .green : (monitor.lastUpdate == nil ? .gray : .red)).frame(width: 9, height: 9)
            if live {
                Text("Live").fontWeight(.semibold)
                Text("· updated every second").foregroundStyle(.secondary)
            } else if let last = monitor.lastUpdate {
                Text("No answer for \(Int(now.timeIntervalSince(last))) s").fontWeight(.semibold).foregroundStyle(.red)
            } else if let error = monitor.error {
                Text(error).foregroundStyle(.secondary)
            } else {
                Text("Connecting to \(monitor.target.detail)").foregroundStyle(.secondary)
            }
            Spacer()
        }
        .font(.subheadline)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .capsule)
    }
}

private struct SystemCard: View {
    let status: TargetStatus

    var body: some View {
        Card(title: "\(status.system) \(status.release)", symbol: "server.rack", trailing: status.machine) {
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 10) {
                GridRow {
                    Stat(title: "Up for", value: status.uptimeS.uptimeText)
                    Stat(title: "CPUs", value: "\(status.cpus)")
                }
                GridRow {
                    Stat(title: "Processes", value: "\(status.processes.count)")
                    Stat(title: "Free memory", value: ByteCountFormatter.string(fromByteCount: status.freeMemory, countStyle: .memory))
                }
            }
        }
    }
}

struct Stat: View {
    let title: String
    let value: String
    var tint: Color = .primary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct LoadCard: View {
    let status: TargetStatus
    let points: [TargetMonitor.LoadPoint]

    var body: some View {
        Card(title: "CPU load", symbol: "cpu", trailing: status.averageLoad.formatted(.percent.precision(.fractionLength(0)).locale(.qmora))) {
            VStack(spacing: 6) {
                ForEach(Array(status.cpuLoad.enumerated()), id: \.offset) { index, load in
                    HStack(spacing: 10) {
                        Text("CPU \(index)").font(.caption.monospaced()).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                        ProgressView(value: min(max(load, 0), 1)).tint(load > 0.9 ? .orange : .accentColor)
                        Text(load.formatted(.percent.precision(.fractionLength(0)).locale(.qmora)))
                            .font(.caption.monospacedDigit()).frame(width: 38, alignment: .trailing)
                    }
                }
            }
            Chart(points) {
                AreaMark(x: .value("Time", $0.time), y: .value("Load", $0.load))
                    .foregroundStyle(.tint.opacity(0.25))
                LineMark(x: .value("Time", $0.time), y: .value("Load", $0.load))
            }
            .chartYScale(domain: 0...1)
            .chartYAxis { AxisMarks(values: [0, 0.5, 1]) { AxisGridLine(); AxisValueLabel(format: Decimal.FormatStyle.Percent.percent) } }
            .chartXAxis(.hidden)
            .frame(height: 80)
        }
    }
}

private struct RealtimeCard: View {
    let probe: TargetStatus.Realtime?
    let points: [TargetMonitor.LatencyPoint]

    var body: some View {
        Card(title: "Real-time", symbol: "stopwatch", trailing: probe.map { "control loop at \($0.prio)" }) {
            if let probe {
                HStack {
                    Stat(title: "Average", value: probe.avg.latencyText)
                    Stat(title: "Worst", value: probe.max.latencyText)
                    Stat(title: "Missed", value: probe.missedShare.formatted(.percent.precision(.fractionLength(0)).locale(.qmora)),
                         tint: probe.miss > 0 ? .red : .green)
                }
                Chart(points) {
                    LineMark(x: .value("Time", $0.time), y: .value("µs", $0.max / 1000), series: .value("Kind", "Worst"))
                        .foregroundStyle(.orange)
                    LineMark(x: .value("Time", $0.time), y: .value("µs", $0.avg / 1000), series: .value("Kind", "Average"))
                        .foregroundStyle(.tint)
                }
                .chartYScale(type: .log)
                .chartXAxis(.hidden)
                .chartYAxisLabel("µs")
                .frame(height: 110)
                Text("How long the control loop takes to react to each sensor reading, measured on the target with ClockCycles.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Not running. Start the Real-time experiment in qMora on your Mac, or run qmora-rt on the board, and its latencies show up here.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ResilienceCard: View {
    let probe: TargetStatus.Resilience?
    let points: [TargetMonitor.DriverPoint]

    var body: some View {
        Card(title: "Resilience", symbol: "bolt.heart", trailing: probe.map { $0.isUp ? "driver up" : "driver down" }) {
            if let probe {
                HStack {
                    Stat(title: "Driver", value: probe.isUp ? "PID \(probe.pid)" : "Down", tint: probe.isUp ? .green : .red)
                    Stat(title: "Crashes", value: "\(probe.outages)")
                    Stat(title: "Last recovery", value: probe.lastDownMs >= 0 ? "\(Int(probe.lastDownMs)) ms" : "–")
                }
                Chart(points) {
                    BarMark(x: .value("Time", $0.time), y: .value("Reads", $0.ok)).foregroundStyle(.green.opacity(0.6))
                    BarMark(x: .value("Time", $0.time), y: .value("Reads", $0.failed)).foregroundStyle(.red)
                }
                .chartXAxis(.hidden)
                .chartYAxis(.hidden)
                .frame(height: 60)
                Text("Reads of /dev/qmora-sensor: green worked, red failed while the driver was down.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else {
                Text("Not running. Start the Resilience demo in qMora on your Mac to watch the driver crash and come back.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ThreadsCard: View {
    let status: TargetStatus

    var body: some View {
        let top = status.processes.flatMap { p in p.threads.map { ThreadRow(process: p, thread: $0) } }
            .filter { $0.thread.priority < 254 && $0.process.pid != 1 }
            .sorted { $0.thread.priority > $1.thread.priority }
            .prefix(4)
        Card(title: "Threads", symbol: "point.3.connected.trianglepath.dotted", trailing: "\(status.threadCount)") {
            VStack(spacing: 8) {
                ForEach(Array(top)) { ThreadLine(row: $0) }
            }
            HStack {
                Text("All threads by priority")
                Spacer()
                Image(systemName: "chevron.right")
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.tint)
        }
        .contentShape(.rect)
    }
}
