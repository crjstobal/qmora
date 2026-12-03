import Foundation

/// What `qmora-status` returns from `GET /status` on a QNX 8.0 target (see Agent/src/qmora-status.c).
struct TargetStatus: Decodable, Sendable {
    let host: String
    let system: String
    let release: String
    let machine: String
    let cpus: Int
    let uptimeS: Double
    let freeMemory: Int64
    let cpuLoad: [Double]
    let server: Server
    let probes: Probes
    let processes: [Process]

    struct Server: Decodable, Sendable {
        let pid: Int
        let priority: Int
    }

    struct Probes: Decodable, Sendable {
        let realtime: Realtime?
        let resilience: Resilience?
    }

    /// The latest window of qmora-rt (times in nanoseconds).
    struct Realtime: Decodable, Sendable {
        let prio: Int
        let n: Int
        let min: Double
        let avg: Double
        let max: Double
        let miss: Int
        var missedShare: Double { n > 0 ? Double(miss) / Double(n) : 0 }
    }

    /// The latest state of qmora-reader, the client of the Resilience demo's driver.
    struct Resilience: Decodable, Sendable {
        let up: Int
        let ok: Int
        let err: Int
        let pid: Int
        let value: Double
        let outages: Int
        let lastDownMs: Double
        var isUp: Bool { up == 1 }
    }

    struct Process: Decodable, Sendable, Identifiable {
        let pid: Int
        let name: String
        let path: String
        let threads: [Thread]
        var id: Int { pid }
    }

    struct Thread: Decodable, Sendable {
        let tid: Int
        let name: String
        let priority: Int
        let policy: String
        let state: String
        let cpu: Int
        let runtimeMs: Double
    }

    var averageLoad: Double { cpuLoad.isEmpty ? 0 : cpuLoad.reduce(0, +) / Double(cpuLoad.count) }
    var threadCount: Int { processes.reduce(0) { $0 + $1.threads.count } }

    static func decode(_ data: Data) throws -> TargetStatus {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(TargetStatus.self, from: data)
    }
}

/// One thread with the process it belongs to, for the flat threads list.
struct ThreadRow: Identifiable, Sendable {
    let process: TargetStatus.Process
    let thread: TargetStatus.Thread
    var id: String { "\(process.pid).\(thread.tid)" }
    var title: String { thread.name.isEmpty ? "thread \(thread.tid)" : thread.name }
}

extension TimeInterval {
    /// 3 h 12 min, 4 min 10 s, 12 s.
    var uptimeText: String {
        let seconds = Int(self)
        if seconds >= 3600 { return "\(seconds / 3600) h \(seconds % 3600 / 60) min" }
        if seconds >= 60 { return "\(seconds / 60) min \(seconds % 60) s" }
        return "\(seconds) s"
    }
}

extension Double {
    /// Nanoseconds as µs or ms, whichever reads better.
    var latencyText: String {
        self >= 1_000_000 ? String(format: "%.1f ms", self / 1_000_000) : String(format: "%.0f µs", self / 1000)
    }
}
