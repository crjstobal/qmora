import Foundation

// A QNX kernel trace, read from traceprinter's text output.
//
// tracelogger -w records every scheduling decision of the microkernel: which thread runs on
// which CPU, every state change (ready, blocked on a message, on a mutex…) with the thread's
// priority, every message and pulse, every interrupt. traceprinter turns the binary .kev file
// into lines like:
//
//   t:0xf4a186503 CPU:00 THREAD          :THRUNNING          pid:8052762 tid:1 priority:10 policy:2
//   t:0xf4a19ee98 CPU:01 COMM            :SND_MESSAGE        rcvid:0x00000001 pid:1699864
//
// This file turns those lines into intervals that can be drawn: what ran on each CPU, what
// state each thread was in, and who sent a message to whom.

struct ThreadKey: Hashable, Sendable, Comparable {
    let pid: Int32
    let tid: Int32
    static func < (a: ThreadKey, b: ThreadKey) -> Bool { (a.pid, a.tid) < (b.pid, b.tid) }
}

enum ThreadState: UInt8, Sendable, CaseIterable {
    case running, ready, receive, reply, send, semaphore, sleep, mutex, condvar, interrupt, join, stopped, dead, other

    init(event: Substring) {
        switch event {
        case "THRUNNING": self = .running
        case "THREADY": self = .ready
        case "THRECEIVE": self = .receive
        case "THREPLY": self = .reply
        case "THSEND": self = .send
        case "THSEM": self = .semaphore
        case "THNANOSLEEP": self = .sleep
        case "THMUTEX": self = .mutex
        case "THCONDVAR": self = .condvar
        case "THINTR": self = .interrupt
        case "THJOIN": self = .join
        case "THSTOPPED": self = .stopped
        case "THDEAD", "THDESTROY": self = .dead
        default: self = .other
        }
    }

    var title: String {
        switch self {
        case .running: "Running"
        case .ready: "Ready (waiting for a CPU)"
        case .receive: "Blocked in MsgReceive (waiting for a message)"
        case .reply: "Blocked waiting for a reply"
        case .send: "Blocked sending (server busy)"
        case .semaphore: "Waiting on a semaphore"
        case .sleep: "Sleeping"
        case .mutex: "Waiting on a mutex"
        case .condvar: "Waiting on a condition variable"
        case .interrupt: "Waiting for an interrupt"
        case .join: "Waiting to join a thread"
        case .stopped: "Stopped"
        case .dead: "Dead"
        case .other: "Blocked"
        }
    }
}

/// A stretch of time a thread spent in one state.
struct StateSpan: Sendable {
    var start: UInt64
    var end: UInt64
    let state: ThreadState
    let priority: UInt8
    let cpu: UInt8
}

/// A stretch of time one thread ran on a CPU.
struct CPUSlice: Sendable {
    var start: UInt64
    var end: UInt64
    let thread: ThreadKey
    let priority: UInt8
}

struct TraceMessage: Sendable {
    enum Kind: Sendable { case message, pulse, reply }
    let kind: Kind
    let sent: UInt64
    let from: ThreadKey
    let received: UInt64
    let to: ThreadKey
}

struct TraceThread: Sendable, Identifiable {
    let key: ThreadKey
    var name: String?
    var spans: [StateSpan] = []
    var runTime: UInt64 = 0
    var highestPriority: UInt8 = 0
    var id: ThreadKey { key }
}

struct TraceData: Sendable {
    var cyclesPerSecond: Double = 1
    var cpuCount = 1
    var start: UInt64 = 0
    var end: UInt64 = 0
    var nodeName = ""
    var release = ""
    var eventCount = 0
    var processNames: [Int32: String] = [:]
    var threads: [ThreadKey: TraceThread] = [:]
    var cpuSlices: [[CPUSlice]] = []
    var messages: [TraceMessage] = []
    var interrupts: [[UInt64]] = []

    var duration: Double { Double(end &- start) / cyclesPerSecond }
    func seconds(_ time: UInt64) -> Double { Double(Int64(bitPattern: time &- start)) / cyclesPerSecond }

    func processName(_ pid: Int32) -> String {
        guard let path = processNames[pid] else { return "pid \(pid)" }
        let name = path.split(separator: "/").last.map(String.init) ?? path
        return name.hasPrefix("procnto") ? "procnto" : name
    }

    func threadName(_ key: ThreadKey) -> String {
        let process = processName(key.pid)
        if let name = threads[key]?.name, !name.isEmpty { return "\(process) · \(name)" }
        return "\(process) · thread \(key.tid)"
    }

    /// procnto's idle threads ("idle_cpu_0"…): what a CPU runs when nothing else wants it.
    func isIdle(_ key: ThreadKey) -> Bool {
        key.pid == 1 && (threads[key]?.name?.hasPrefix("idle") ?? false)
    }

    /// Busy time per process over the whole trace, idle excluded, largest first.
    var processLoad: [(pid: Int32, time: UInt64)] {
        var load: [Int32: UInt64] = [:]
        for slices in cpuSlices {
            for slice in slices where !isIdle(slice.thread) { load[slice.thread.pid, default: 0] += slice.end - slice.start }
        }
        return load.map { ($0.key, $0.value) }.sorted { $0.time > $1.time }
    }

    func cpuBusyFraction(_ cpu: Int) -> Double {
        guard cpu < cpuSlices.count, end > start else { return 0 }
        let busy = cpuSlices[cpu].reduce(UInt64(0)) { isIdle($1.thread) ? $0 : $0 + ($1.end - $1.start) }
        return Double(busy) / Double(end - start)
    }
}

enum TraceParser {
    enum Failure: LocalizedError {
        case empty
        var errorDescription: String? { "The trace has no kernel events. Was tracelogger able to run on the target?" }
    }

    static func parse(_ text: String) throws -> TraceData {
        var data = TraceData()
        var cpuCount = 1
        var current: [ThreadKey?] = Array(repeating: nil, count: 64)  // running thread per CPU
        var openSlice: [CPUSlice?] = Array(repeating: nil, count: 64)
        var openSpan: [ThreadKey: StateSpan] = [:]
        var pendingSend: [UInt64: [(UInt64, ThreadKey)]] = [:]         // rcvid → sends not yet received
        var pendingPulse: [String: [(UInt64, ThreadKey)]] = [:]
        var slices: [[CPUSlice]] = Array(repeating: [], count: 64)
        var interrupts: [[UInt64]] = Array(repeating: [], count: 64)
        var lastTime: UInt64 = 0
        var first: UInt64?
        // PROCCREATE_NAME and PROCTHREAD_NAME continue on the next lines.
        var naming: (kind: Substring, pid: Int32, tid: Int32)?

        func value(_ field: Substring, _ key: String) -> Substring? {
            guard field.hasPrefix(key) else { return nil }
            return field.dropFirst(key.count)
        }

        /// "scoid/pid" of a pulse event, the connection it went through.
        func pulseChannel(_ fields: [Substring]) -> String {
            var scoid: Substring = "", pid: Substring = ""
            for field in fields.dropFirst(4) {
                if let v = value(field, "scoid:") { scoid = v } else if let v = value(field, "pid:") { pid = v }
            }
            return "\(scoid)/\(pid)"
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.drop { $0 == " " }
            if !line.hasPrefix("t:0x") {
                // Header ("TRACE_CPU_NUM:: 2") or a continuation line of a naming event.
                if let colon = line.range(of: ":: ") {
                    let key = line[..<colon.lowerBound]
                    let rest = line[colon.upperBound...].trimmingCharacters(in: .whitespaces)
                    switch key {
                    case "TRACE_CYCLES_PER_SEC": data.cyclesPerSecond = Double(rest) ?? 1
                    case "TRACE_CPU_NUM": cpuCount = max(1, Int(rest) ?? 1)
                    case "TRACE_NODENAME": data.nodeName = rest
                    case "TRACE_SYS_RELEASE": data.release = rest
                    default: break
                    }
                } else if var name = naming {
                    if let v = value(line, "pid:") { name.pid = Int32(v) ?? 0 }
                    else if let v = value(line, "tid:") { name.tid = Int32(v) ?? 0 }
                    else if let v = value(line, "name:") {
                        if name.kind == "PROCCREATE_NAME" { data.processNames[name.pid] = String(v) }
                        else {
                            let key = ThreadKey(pid: name.pid, tid: name.tid)
                            data.threads[key, default: TraceThread(key: key)].name = String(v)
                        }
                    }
                    naming = name
                }
                continue
            }
            naming = nil
            let fields = line.split(separator: " ", omittingEmptySubsequences: true)
            guard fields.count >= 4, let time = UInt64(fields[0].dropFirst(4), radix: 16),
                  let cpu = Int(fields[1].dropFirst(4)), cpu < 64, fields[3].hasPrefix(":") else { continue }
            let eventClass = fields[2]
            let event = fields[3].dropFirst()
            data.eventCount += 1
            if first == nil { first = time }
            lastTime = max(lastTime, time)

            switch eventClass {
            case "THREAD":
                var pid: Int32 = 0, tid: Int32 = 0, priority: UInt8 = 0
                for field in fields.dropFirst(4) {
                    if let v = value(field, "pid:") { pid = Int32(v) ?? 0 }
                    else if let v = value(field, "tid:") { tid = Int32(v) ?? 0 }
                    else if let v = value(field, "priority:") { priority = UInt8(clamping: Int(v) ?? 0) }
                }
                let key = ThreadKey(pid: pid, tid: tid)
                if event == "THCREATE" { data.threads[key, default: TraceThread(key: key)].highestPriority = 0; continue }
                let state = ThreadState(event: event)
                if var span = openSpan[key] {
                    span.end = time
                    data.threads[key, default: TraceThread(key: key)].spans.append(span)
                }
                openSpan[key] = StateSpan(start: time, end: time, state: state, priority: priority, cpu: UInt8(cpu))
                if priority > (data.threads[key]?.highestPriority ?? 0) {
                    data.threads[key, default: TraceThread(key: key)].highestPriority = priority
                }
                if state == .running {
                    if var slice = openSlice[cpu] { slice.end = time; slices[cpu].append(slice) }
                    openSlice[cpu] = CPUSlice(start: time, end: time, thread: key, priority: priority)
                    current[cpu] = key
                }
            case "COMM":
                guard let running = current[cpu] else { continue }
                switch event {
                case "SND_MESSAGE":
                    if let id = fields.dropFirst(4).lazy.compactMap({ value($0, "rcvid:0x") }).first.flatMap({ UInt64($0, radix: 16) }) {
                        pendingSend[id, default: []].append((time, running))
                    }
                case "REC_MESSAGE":
                    if let id = fields.dropFirst(4).lazy.compactMap({ value($0, "rcvid:0x") }).first.flatMap({ UInt64($0, radix: 16) }),
                       var queue = pendingSend[id], !queue.isEmpty {
                        let (sent, from) = queue.removeFirst()
                        pendingSend[id] = queue
                        data.messages.append(TraceMessage(kind: .message, sent: sent, from: from, received: time, to: running))
                    }
                case "SND_PULSE", "SND_PULSE_EXE", "SND_PULSE_DIS", "SND_PULSE_DEA", "SND_PULSE_UN", "SND_PULSE_QUN":
                    // Matched by connection (scoid and pid): with several CPUs, pulses to
                    // different channels interleave, and one queue for all would cross them.
                    let channel = pulseChannel(fields)
                    pendingPulse[channel, default: []].append((time, running))
                    if pendingPulse[channel]!.count > 256 { pendingPulse[channel]!.removeFirst() }
                case "REC_PULSE":
                    let channel = pulseChannel(fields)
                    if var queue = pendingPulse[channel], !queue.isEmpty {
                        let (sent, from) = queue.removeFirst()
                        pendingPulse[channel] = queue
                        data.messages.append(TraceMessage(kind: .pulse, sent: sent, from: from, received: time, to: running))
                    }
                case "REPLY_MESSAGE":
                    var pid: Int32 = 0, tid: Int32 = 0
                    for field in fields.dropFirst(4) {
                        if let v = value(field, "pid:") { pid = Int32(v) ?? 0 }
                        else if let v = value(field, "tid:") { tid = Int32(v) ?? 0 }
                    }
                    data.messages.append(TraceMessage(kind: .reply, sent: time, from: running, received: time,
                                                      to: ThreadKey(pid: pid, tid: tid)))
                default: break
                }
            case "INTERRUPT":
                if event == "INT_DELIVER" || event == "INT_ENTR" { interrupts[cpu].append(time) }
            case "PROCESS":
                if event == "PROCCREATE_NAME" || event == "PROCTHREAD_NAME" { naming = (event, 0, 0) }
            default:
                break
            }
        }

        guard let first, data.eventCount > 0 else { throw Failure.empty }
        data.start = first
        data.end = lastTime
        cpuCount = max(cpuCount, (0..<64).last { !slices[$0].isEmpty || openSlice[$0] != nil }.map { $0 + 1 } ?? 1)
        data.cpuCount = cpuCount
        for cpu in 0..<cpuCount {
            if var slice = openSlice[cpu] { slice.end = lastTime; slices[cpu].append(slice) }
        }
        for (key, var span) in openSpan {
            span.end = lastTime
            data.threads[key, default: TraceThread(key: key)].spans.append(span)
        }
        data.cpuSlices = Array(slices.prefix(cpuCount))
        data.interrupts = Array(interrupts.prefix(cpuCount))
        for cpu in 0..<cpuCount {
            for slice in data.cpuSlices[cpu] { data.threads[slice.thread, default: TraceThread(key: slice.thread)].runTime += slice.end - slice.start }
        }
        for key in data.threads.keys { data.threads[key]?.spans.sort { $0.start < $1.start } }
        return data
    }
}
