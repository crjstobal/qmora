import Foundation

/// QNX-specific calls and names the Code view recognizes, each with a one-line explanation
/// for someone coming from Linux. POSIX calls QNX shares with Linux are left out on purpose:
/// the point is to show what is different.
struct QNXAPI: Identifiable, Hashable {
    enum Area: String {
        case messaging = "Message passing"
        case naming = "Finding servers"
        case resourceManager = "Resource managers"
        case scheduling = "Threads and priorities"
        case time = "Time and timers"
        case system = "System information"
        case hardware = "Hardware and interrupts"
    }

    let name: String
    let area: Area
    let header: String
    let summary: String

    var id: String { name }

    static let all: [QNXAPI] = [
        // Message passing
        .init(name: "ChannelCreate", area: .messaging, header: "sys/neutrino.h",
              summary: "Creates a channel: the mailbox a server receives messages and pulses on."),
        .init(name: "ChannelDestroy", area: .messaging, header: "sys/neutrino.h",
              summary: "Removes a channel; clients still connected get an error."),
        .init(name: "ConnectAttach", area: .messaging, header: "sys/neutrino.h",
              summary: "Connects to a channel (by process and channel ID) so you can send to it."),
        .init(name: "ConnectDetach", area: .messaging, header: "sys/neutrino.h",
              summary: "Closes a connection made with ConnectAttach."),
        .init(name: "MsgSend", area: .messaging, header: "sys/neutrino.h",
              summary: "Sends a message and blocks until the server replies. The server works at the sender's priority (priority inheritance)."),
        .init(name: "MsgReceive", area: .messaging, header: "sys/neutrino.h",
              summary: "Waits for the next message or pulse on a channel. Returns a receive ID to reply to."),
        .init(name: "MsgReply", area: .messaging, header: "sys/neutrino.h",
              summary: "Answers a message and unblocks its sender."),
        .init(name: "MsgError", area: .messaging, header: "sys/neutrino.h",
              summary: "Answers a message with an error code instead of data; the sender's MsgSend fails with it."),
        .init(name: "MsgSendPulse", area: .messaging, header: "sys/neutrino.h",
              summary: "Sends a pulse: a tiny message (a code and a value) that never blocks the sender."),
        .init(name: "MsgReceivePulse", area: .messaging, header: "sys/neutrino.h",
              summary: "Like MsgReceive, but only accepts pulses."),
        .init(name: "MsgRead", area: .messaging, header: "sys/neutrino.h",
              summary: "Reads more of a message than fit in the receive buffer, straight from the sender."),
        .init(name: "MsgWrite", area: .messaging, header: "sys/neutrino.h",
              summary: "Writes reply data into the sender's buffer before replying."),
        .init(name: "_PULSE_CODE_MINAVAIL", area: .messaging, header: "sys/neutrino.h",
              summary: "First pulse code free for your own use; lower codes belong to the system."),
        .init(name: "_PULSE_CODE_DISCONNECT", area: .messaging, header: "sys/neutrino.h",
              summary: "Pulse the kernel sends a server when a client goes away, so it can clean up."),
        .init(name: "_IO_CONNECT", area: .messaging, header: "sys/iomsg.h",
              summary: "Message a client sends when it opens a name: servers made with name_attach must answer it."),
        // Naming
        .init(name: "name_attach", area: .naming, header: "sys/dispatch.h",
              summary: "Registers a name (under /dev/name/local) and creates a channel, so clients can find this server."),
        .init(name: "name_detach", area: .naming, header: "sys/dispatch.h",
              summary: "Removes a name registered with name_attach."),
        .init(name: "name_open", area: .naming, header: "sys/dispatch.h",
              summary: "Finds a server by name and connects to it. Returns a connection for MsgSend."),
        .init(name: "name_close", area: .naming, header: "sys/dispatch.h",
              summary: "Closes a connection opened with name_open."),
        // Resource managers
        .init(name: "dispatch_create", area: .resourceManager, header: "sys/dispatch.h",
              summary: "Creates the dispatch layer: the loop that receives messages and calls your handlers."),
        .init(name: "dispatch_context_alloc", area: .resourceManager, header: "sys/dispatch.h",
              summary: "Allocates the context one thread uses to receive and handle messages."),
        .init(name: "dispatch_block", area: .resourceManager, header: "sys/dispatch.h",
              summary: "Waits for the next message for the resource manager."),
        .init(name: "dispatch_handler", area: .resourceManager, header: "sys/dispatch.h",
              summary: "Calls the right handler (open, read, write...) for the message just received."),
        .init(name: "resmgr_attach", area: .resourceManager, header: "sys/resmgr.h",
              summary: "Takes over a path, such as /dev/qmora: open, read and write on it now come to this process."),
        .init(name: "resmgr_detach", area: .resourceManager, header: "sys/resmgr.h",
              summary: "Gives a path back; it disappears from the file system."),
        .init(name: "iofunc_func_init", area: .resourceManager, header: "sys/iofunc.h",
              summary: "Fills the handler tables with QNX's defaults, so you only write the ones you need."),
        .init(name: "iofunc_attr_init", area: .resourceManager, header: "sys/iofunc.h",
              summary: "Sets up the attributes of the path you serve: type, permissions, size."),
        .init(name: "iofunc_read_verify", area: .resourceManager, header: "sys/iofunc.h",
              summary: "Checks that a read request is allowed before you answer it."),
        .init(name: "iofunc_write_verify", area: .resourceManager, header: "sys/iofunc.h",
              summary: "Checks that a write request is allowed before you accept it."),
        .init(name: "resmgr_msgget", area: .resourceManager, header: "sys/resmgr.h",
              summary: "Copies the data of a client's write into your buffer."),
        .init(name: "_IO_SET_READ_NBYTES", area: .resourceManager, header: "sys/iofunc.h",
              summary: "Tells the client how many bytes its read() returned."),
        .init(name: "_IO_SET_WRITE_NBYTES", area: .resourceManager, header: "sys/iofunc.h",
              summary: "Tells the client how many bytes its write() accepted."),
        .init(name: "SETIOV", area: .resourceManager, header: "sys/neutrino.h",
              summary: "Points an I/O vector at a buffer: QNX replies with vectors to avoid copying."),
        // Scheduling
        .init(name: "SCHED_FIFO", area: .scheduling, header: "sched.h",
              summary: "Policy: the thread runs until it blocks or a higher priority thread is ready."),
        .init(name: "SCHED_RR", area: .scheduling, header: "sched.h",
              summary: "Policy: like FIFO, but threads of equal priority take turns in time slices."),
        .init(name: "SCHED_SPORADIC", area: .scheduling, header: "sched.h",
              summary: "Policy: a budget of CPU time at high priority, then a lower priority until it refills."),
        .init(name: "pthread_setschedprio", area: .scheduling, header: "pthread.h",
              summary: "Changes a thread's priority (1 to 255 on QNX; programs start at 10)."),
        .init(name: "pthread_setschedparam", area: .scheduling, header: "pthread.h",
              summary: "Changes a thread's policy and priority together."),
        .init(name: "pthread_getschedparam", area: .scheduling, header: "pthread.h",
              summary: "Reads a thread's policy and priority, including any it inherited from a message."),
        .init(name: "pthread_attr_setschedpolicy", area: .scheduling, header: "pthread.h",
              summary: "Chooses the policy a new thread starts with (with PTHREAD_EXPLICIT_SCHED)."),
        .init(name: "pthread_attr_setinheritsched", area: .scheduling, header: "pthread.h",
              summary: "PTHREAD_EXPLICIT_SCHED: the new thread uses the attributes' priority, not its creator's."),
        .init(name: "pthread_setname_np", area: .scheduling, header: "pthread.h",
              summary: "Names a thread; the name shows in pidin and the IDE."),
        .init(name: "ThreadCtl", area: .scheduling, header: "sys/neutrino.h",
              summary: "Thread controls such as I/O privileges (_NTO_TCTL_IO) or CPU affinity."),
        // Time
        .init(name: "ClockCycles", area: .time, header: "sys/neutrino.h",
              summary: "Reads the free-running cycle counter: the finest timestamp available."),
        .init(name: "ClockPeriod", area: .time, header: "sys/neutrino.h",
              summary: "Reads the kernel's clock tick, which sets the resolution of timers."),
        .init(name: "SIGEV_PULSE_INIT", area: .time, header: "sys/siginfo.h",
              summary: "Describes an event delivered as a pulse, for example when a timer fires."),
        .init(name: "TimerTimeout", area: .time, header: "sys/neutrino.h",
              summary: "Puts a time limit on the next blocking kernel call, such as MsgSend."),
        // System
        .init(name: "_syspage_ptr", area: .system, header: "sys/syspage.h",
              summary: "The system page: a read-only table describing the machine (CPUs, memory, clock)."),
        .init(name: "SYSPAGE_ENTRY", area: .system, header: "sys/syspage.h",
              summary: "Reads one section of the system page, such as qtime (clock) or cpuinfo."),
        .init(name: "procmgr_ability", area: .system, header: "sys/procmgr.h",
              summary: "Grants or drops abilities (privileges) for this process, one by one."),
        // Hardware
        .init(name: "InterruptAttach", area: .hardware, header: "sys/neutrino.h",
              summary: "Runs a handler in the kernel when a hardware interrupt fires."),
        .init(name: "InterruptAttachEvent", area: .hardware, header: "sys/neutrino.h",
              summary: "Turns a hardware interrupt into an event (often a pulse) for a normal thread."),
        .init(name: "InterruptWait", area: .hardware, header: "sys/neutrino.h",
              summary: "Blocks a thread until its interrupt fires."),
        .init(name: "mmap_device_memory", area: .hardware, header: "sys/mman.h",
              summary: "Maps a device's registers into this process, so a user-space driver can reach them."),
    ]

    static let byName: [String: QNXAPI] = Dictionary(uniqueKeysWithValues: all.map { ($0.name, $0) })

    /// One regular expression alternative per name, longest first so prefixes do not win.
    static let pattern = all.map(\.name).sorted { $0.count > $1.count }
        .map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
}

/// A QNX call found in a file: where it first appears and how often.
struct QNXUse: Identifiable {
    let api: QNXAPI
    let firstLine: Int
    let count: Int
    var id: String { api.name }

    static func find(in text: String) -> [QNXUse] {
        guard let regex = try? NSRegularExpression(pattern: "\\b(\(QNXAPI.pattern))\\b") else { return [] }
        // Names inside comments are explanations, not uses: blank them out, keeping line breaks.
        let ns = NSMutableString(string: text)
        if let comments = try? NSRegularExpression(pattern: "//[^\\n]*|/\\*[\\s\\S]*?\\*/") {
            for match in comments.matches(in: text, range: NSRange(location: 0, length: ns.length)).reversed() {
                let blank = ns.substring(with: match.range).map { $0 == "\n" ? "\n" : " " }.joined()
                ns.replaceCharacters(in: match.range, with: blank)
            }
        }
        let text = ns as String
        var first: [String: Int] = [:]
        var counts: [String: Int] = [:]
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range)
            counts[name, default: 0] += 1
            if first[name] == nil {
                let prefix = ns.substring(to: match.range.location)
                first[name] = prefix.reduce(1) { $1 == "\n" ? $0 + 1 : $0 }
            }
        }
        return first.compactMap { name, line in
            QNXAPI.byName[name].map { QNXUse(api: $0, firstLine: line, count: counts[name] ?? 1) }
        }
        .sorted { $0.firstLine < $1.firstLine }
    }
}
