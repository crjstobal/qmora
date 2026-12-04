import SwiftUI

/// Every thread on the target, as QNX schedules them: highest priority first.
struct ThreadsView: View {
    let monitor: TargetMonitor
    @State private var search = ""
    @State private var grouping = Grouping.priority

    enum Grouping: String, CaseIterable, Identifiable {
        case priority = "By priority"
        case process = "By process"
        var id: String { rawValue }
    }

    var body: some View {
        let processes = monitor.status?.processes ?? []
        List {
            Section {
                Picker("Grouping", selection: $grouping) {
                    ForEach(Grouping.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                Text("QNX always runs the highest-priority thread that is ready. 255 and 254 are the kernel's own interrupt and clock threads; 0 is the idle thread of each CPU.")
            }
            switch grouping {
            case .priority:
                Section {
                    ForEach(rows(processes)) { ThreadLine(row: $0) }
                }
            case .process:
                ForEach(processes.filter(matches).sorted { $0.name < $1.name }) { process in
                    Section("\(process.name) · PID \(process.pid)") {
                        ForEach(process.threads.map { ThreadRow(process: process, thread: $0) }) { ThreadLine(row: $0, showsProcess: false) }
                    }
                }
            }
        }
        .navigationTitle("Threads")
        .searchable(text: $search, prompt: "Process or thread")
        .onAppear { monitor.viewerAppeared() }
        .onDisappear { monitor.viewerDisappeared() }
    }

    private func rows(_ processes: [TargetStatus.Process]) -> [ThreadRow] {
        processes.flatMap { p in p.threads.map { ThreadRow(process: p, thread: $0) } }
            .filter { search.isEmpty || $0.process.name.localizedCaseInsensitiveContains(search) || $0.title.localizedCaseInsensitiveContains(search) }
            .sorted { ($0.thread.priority, $1.process.name) > ($1.thread.priority, $0.process.name) }
    }

    private func matches(_ process: TargetStatus.Process) -> Bool {
        search.isEmpty || process.name.localizedCaseInsensitiveContains(search)
            || process.threads.contains { $0.name.localizedCaseInsensitiveContains(search) }
    }
}

/// A priority badge, the thread and its process, its policy and what it is doing.
struct ThreadLine: View {
    let row: ThreadRow
    var showsProcess = true

    var body: some View {
        HStack(spacing: 12) {
            Text("\(row.thread.priority)")
                .font(.callout.weight(.bold).monospacedDigit())
                .frame(width: 44, height: 30)
                .background(tint.opacity(0.18), in: .rect(cornerRadius: 8))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(showsProcess ? row.process.name : row.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(showsProcess ? "\(row.title) · \(row.thread.policy)" : "\(row.thread.policy) · tid \(row.thread.tid)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(row.thread.state)
                .font(.caption2.weight(.semibold).monospaced())
                .foregroundStyle(row.thread.state == "RUNNING" ? .green : .secondary)
        }
    }

    /// Kernel threads, real-time (above the default 10) and ordinary threads.
    private var tint: Color {
        switch row.thread.priority {
        case 254...: .gray
        case 50...: .red
        case 11...: .orange
        case 0: .gray
        default: .blue
        }
    }
}
