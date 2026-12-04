import Foundation

/// Polls one target once a second and keeps the last two minutes for the charts.
@MainActor @Observable
final class TargetMonitor {
    struct LoadPoint: Identifiable { let id: Int; let time: Date; let load: Double }
    struct LatencyPoint: Identifiable { let id: Int; let time: Date; let avg: Double; let max: Double; let priority: Int }
    struct DriverPoint: Identifiable { let id: Int; let time: Date; let ok: Int; let failed: Int }

    let target: TargetEndpoint
    private(set) var status: TargetStatus?
    private(set) var lastUpdate: Date?
    private(set) var error: String?
    private(set) var load: [LoadPoint] = []
    private(set) var latency: [LatencyPoint] = []
    private(set) var driver: [DriverPoint] = []
    private var task: Task<Void, Never>?
    private var nextID = 0
    private static let keep = 120

    init(target: TargetEndpoint) { self.target = target }

    /// Live: answered in the last 3 seconds.
    func isLive(at now: Date) -> Bool { lastUpdate.map { now.timeIntervalSince($0) < 3 } ?? false }

    /// Screens showing this target: the dashboard and the threads list pushed from it. Polling
    /// runs while at least one is on screen, whatever order iOS reports them appearing in.
    private var viewers = 0

    func viewerAppeared() {
        viewers += 1
        start()
    }

    func viewerDisappeared() {
        viewers = max(0, viewers - 1)
        if viewers == 0 { stop() }
    }

    func start() {
        guard task == nil else { return }
        task = Task {
            while !Task.isCancelled {
                let started = Date()
                do {
                    let status = try await StatusClient.fetch(target.endpoint)
                    record(status)
                } catch is CancellationError {
                    return
                } catch {
                    self.error = error.localizedDescription
                }
                let elapsed = Date().timeIntervalSince(started)
                try? await Task.sleep(for: .seconds(max(0.2, 1 - elapsed)))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    private func record(_ status: TargetStatus) {
        let now = Date()
        self.status = status
        lastUpdate = now
        error = nil
        nextID += 1
        load.append(LoadPoint(id: nextID, time: now, load: status.averageLoad))
        if let rt = status.probes.realtime, rt.n > 0 {
            latency.append(LatencyPoint(id: nextID, time: now, avg: rt.avg, max: rt.max, priority: rt.prio))
        }
        if let r = status.probes.resilience {
            driver.append(DriverPoint(id: nextID, time: now, ok: r.ok, failed: r.err))
        }
        if load.count > Self.keep { load.removeFirst(load.count - Self.keep) }
        if latency.count > Self.keep { latency.removeFirst(latency.count - Self.keep) }
        if driver.count > Self.keep { driver.removeFirst(driver.count - Self.keep) }
    }
}
