import AppKit
import Foundation

/// The tools qmora-mcp offers. Each works on the same files and targets as the qMora app:
/// targets in ~/.qmora/targets, projects in ~/Developer/qMora, the SDP in ~/qnx800.
struct Tools {
    struct Outcome {
        let text: String
        var isError = false
    }

    nonisolated(unsafe) static let definitions: [[String: Any]] = [
        tool("qnx_status",
             "Overview of the QNX setup on this Mac: whether the QNX SDP is installed, each target (emulated QNX 8.0 machine) and whether it is running, the projects, and the documentation index. Call this first.",
             [:]),
        tool("start_target",
             "Boots a QNX target in qMora (QEMU, aarch64) and waits until it accepts SSH. Takes 10 to 60 seconds. Not needed for run_project, which starts its target itself.",
             ["target": string("Target ID from qnx_status, e.g. \"default\". Optional when there is only one.")]),
        tool("run_on_target",
             "Runs a shell command as root on a running QNX target over SSH and returns its output and exit status. QNX has its own tools: pidin (processes and threads), slay (kill by name; exits with the number of processes stopped), sloginfo (system log), use <program> (usage). /bin/sh is a POSIX shell.",
             ["target": string("Target ID. Optional when only one is running."),
              "command": string("Shell command to run on the target."),
              "timeout_seconds": integer("Stop waiting after this long (default 60, at most 600).")],
             required: ["command"]),
        tool("list_threads",
             "Lists the threads on a running QNX target with pidin: process, thread name, priority and policy (f = FIFO, r = round-robin), state (READY, RUNNING, RECEIVE, REPLY...) and the CPU it last ran on.",
             ["target": string("Target ID. Optional when only one is running."),
              "process": string("Only threads of processes whose name contains this text.")]),
        tool("list_projects",
             "Lists the qMora projects in ~/Developer/qMora: folder, how each builds, what it copies to the target and the target it runs on.",
             [:]),
        tool("create_project",
             "Creates a project from one of qMora's templates: hello-qnx (build and system page), message-passing (MsgSend/MsgReceive, priority inheritance) or resource-manager (a /dev entry served by a process).",
             ["template": string("hello-qnx, message-passing or resource-manager."),
              "name": string("Project name; the folder is derived from it.")],
             required: ["template", "name"]),
        tool("build_project",
             "Builds a project for QNX 8.0 aarch64 with the QNX SDP (qcc) in qMora's Linux container. Returns the compiler output; on failure, the errors.",
             ["project": string("Project folder name from list_projects.")],
             required: ["project"]),
        tool("run_project",
             "Builds a project, starts its target if needed, copies its programs to the target and runs its run.sh there. Returns the build result and the program's output.",
             ["project": string("Project folder name from list_projects."),
              "target": string("Target ID; defaults to the project's own target."),
              "timeout_seconds": integer("Stop waiting for the program after this long (default 120).")],
             required: ["project"]),
        tool("measure_latency",
             "Measures real-time behaviour on a target with qMora's probe: how fast a control loop at a given priority reacts to a 1 ms sensor event, optionally while busy threads (simulated AI load, priority 9) saturate every CPU. Returns average, 99th percentile and worst response, and missed 1 ms deadlines.",
             ["target": string("Target ID. Optional when only one is running."),
              "priority": integer("Control loop priority, 1 to 199 (default 63). The load runs at 9."),
              "load": boolean("Saturate every CPU with busy threads while measuring (default false)."),
              "seconds": integer("How long to measure, 2 to 60 (default 5).")]),
        tool("list_samples",
             "Lists QNX's official sample apps known to qMora (gitlab.com/qnx, github.com/qnx), with what each needs and whether qMora can run it on the emulator. Import them from qMora's Projects > QNX Samples.",
             ["category": string("Only this category, e.g. \"System & IPC\".")]),
        tool("search_qnx_docs",
             "Searches the official QNX 8.0 documentation installed with the SDP (library reference, programmer's guide, system architecture, resource managers, utilities...). Combines keyword and semantic search. Use it before relying on memory for a QNX API.",
             ["query": string("A function name (MsgSend), a utility (pidin) or a question in plain words."),
              "limit": integer("Number of results (default 6, at most 20).")],
             required: ["query"]),
        tool("read_qnx_doc",
             "Reads one page of the QNX documentation as text, by the path search_qnx_docs returned.",
             ["path": string("Page path from search_qnx_docs.")],
             required: ["path"]),
    ]

    func call(_ name: String, _ arguments: [String: Any]) async -> Outcome {
        do {
            switch name {
            case "qnx_status": return try await status()
            case "start_target": return try await startTarget(arguments)
            case "run_on_target": return try await runOnTarget(arguments)
            case "list_threads": return try await listThreads(arguments)
            case "list_projects": return listProjects()
            case "create_project": return try createProject(arguments)
            case "build_project": return try await buildProject(arguments)
            case "run_project": return try await runProject(arguments)
            case "measure_latency": return try await measureLatency(arguments)
            case "list_samples": return listSamples(arguments)
            case "search_qnx_docs": return try searchDocs(arguments)
            case "read_qnx_doc": return try readDoc(arguments)
            default: return Outcome(text: "Unknown tool \(name).", isError: true)
            }
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
    }

    // MARK: Status

    private func status() async throws -> Outcome {
        var lines: [String] = []
        let sdp = FileManager.default.fileExists(atPath: Paths.sdp.appending(path: "qnxsdp-env.sh").path)
        lines.append("QNX SDP 8.0: \(sdp ? "installed at ~/qnx800" : "not installed; open qMora > Setup")")
        let targets = QNX.targets()
        lines.append("")
        lines.append("Targets (QEMU, aarch64le):")
        if targets.isEmpty { lines.append("  none; create one in qMora > Targets") }
        for target in targets {
            let state = QNX.isRunning(target) ? (await QNX.sshReady(target) ? "running, SSH ready" : "booting") : "off"
            lines.append("  \(target.id)  \"\(target.name)\"  \(target.summary)  SSH port \(target.sshPort)  \(state)")
        }
        let projects = QNX.projects()
        lines.append("")
        lines.append("Projects (~/Developer/qMora):")
        if projects.isEmpty { lines.append("  none; use create_project or qMora > Projects") }
        for project in projects {
            lines.append("  \(project.id)  \"\(project.name)\"  \(project.isSample ? "QNX sample" : "template \(project.template)")  target: \(project.targetID ?? "none")")
        }
        lines.append("")
        lines.append("Documentation index: \(DocsIndex.statusLine())")
        return Outcome(text: lines.joined(separator: "\n"))
    }

    // MARK: Targets

    private func startTarget(_ arguments: [String: Any]) async throws -> Outcome {
        let target = try QNX.target(arguments["target"] as? String, running: false)
        if await QNX.sshReady(target) { return Outcome(text: "\(target.name) is already running.") }
        try await QNX.start(target)
        return Outcome(text: "\(target.name) is running and accepts SSH on port \(target.sshPort).")
    }

    private func runOnTarget(_ arguments: [String: Any]) async throws -> Outcome {
        guard let command = arguments["command"] as? String, !command.isEmpty else {
            return Outcome(text: "command is required.", isError: true)
        }
        let target = try QNX.target(arguments["target"] as? String, running: true)
        let timeout = min(max(arguments["timeout_seconds"] as? Int ?? 60, 1), 600)
        let result = try await QNX.ssh(target, command, timeout: .seconds(timeout))
        return Outcome(text: "$ \(command)   (on \(target.name), exit status \(result.status))\n\(QNX.clip(result.output))",
                       isError: false)
    }

    private func listThreads(_ arguments: [String: Any]) async throws -> Outcome {
        let target = try QNX.target(arguments["target"] as? String, running: true)
        let result = try await QNX.ssh(target, #"pidin -F "%a|%b|%N|%h|%p|%J|%l""#, timeout: .seconds(30))
        guard result.succeeded else { return Outcome(text: result.output, isError: true) }
        let filter = (arguments["process"] as? String)?.lowercased()
        var rows = ["PID       TID  PROCESS            THREAD               PRIO   STATE          CPU"]
        for line in result.output.split(separator: "\n").dropFirst() {
            let c = line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard c.count >= 7 else { continue }
            if let filter, !c[2].lowercased().contains(filter) { continue }
            rows.append([c[0].padding(toLength: 9, withPad: " ", startingAt: 0), c[1].padding(toLength: 4, withPad: " ", startingAt: 0),
                         c[2].padding(toLength: 18, withPad: " ", startingAt: 0), c[3].padding(toLength: 20, withPad: " ", startingAt: 0),
                         c[4].padding(toLength: 6, withPad: " ", startingAt: 0), c[5].padding(toLength: 14, withPad: " ", startingAt: 0), c[6]]
                .joined(separator: " "))
        }
        return Outcome(text: "Threads on \(target.name) (priority letter: f FIFO, r round-robin):\n" + QNX.clip(rows.joined(separator: "\n")))
    }

    // MARK: Projects

    private func listProjects() -> Outcome {
        let projects = QNX.projects()
        guard !projects.isEmpty else { return Outcome(text: "No projects yet. Use create_project.") }
        return Outcome(text: projects.map { project in
            """
            \(project.id): "\(project.name)"
              folder: \(project.folder.path)
              kind: \(project.isSample ? "QNX sample from \(project.sourceURL ?? "?")" : "qMora template \(project.template)")
              build: \(project.buildScript ?? "make")
              copies to target: \(project.uploadList.map(\.remote).joined(separator: ", "))
              runs: \(project.canRun ? "run.sh on target \(project.targetID ?? "none")" : "not on the emulator (see its README)")
            """
        }.joined(separator: "\n\n"))
    }

    private func createProject(_ arguments: [String: Any]) throws -> Outcome {
        guard let templateID = arguments["template"] as? String,
              let template = ProjectTemplate.all().first(where: { $0.id == templateID }) else {
            return Outcome(text: "Unknown template. Use hello-qnx, message-passing or resource-manager.", isError: true)
        }
        let name = (arguments["name"] as? String)?.trimmingCharacters(in: .whitespaces) ?? template.title
        let project = try QNX.createProject(name: name.isEmpty ? template.title : name, template: template)
        return Outcome(text: "Created \(project.id) at \(project.folder.path) from \(template.title). Files: \(project.files.map { project.relativePath($0) }.joined(separator: ", ")). qMora shows it in Projects.")
    }

    private func buildProject(_ arguments: [String: Any]) async throws -> Outcome {
        let project = try QNX.project(arguments["project"] as? String)
        let result = try await QNX.build(project)
        return Outcome(text: "Build of \(project.id) \(result.succeeded ? "succeeded" : "failed (exit \(result.status))"):\n\(QNX.clip(result.output))",
                       isError: !result.succeeded)
    }

    private func runProject(_ arguments: [String: Any]) async throws -> Outcome {
        let project = try QNX.project(arguments["project"] as? String)
        guard project.canRun else {
            return Outcome(text: "\(project.name) does not run on the emulator: it needs its own hardware (see its README). build_project still works.", isError: true)
        }
        let target = try QNX.target((arguments["target"] as? String) ?? project.targetID, running: false)
        let build = try await QNX.build(project)
        guard build.succeeded else {
            return Outcome(text: "Build failed (exit \(build.status)):\n\(QNX.clip(build.output))", isError: true)
        }
        if !(await QNX.sshReady(target)) { try await QNX.start(target) }
        try await QNX.upload(project, to: target)
        if project.runInTerminal == true {
            return Outcome(text: "Built and copied. \(project.name) draws on a full terminal: run it from qMora (Build & Run opens Terminal) or `cd \(project.remoteFolder) && sh run.sh` in an interactive SSH session.")
        }
        let timeout = min(max(arguments["timeout_seconds"] as? Int ?? 120, 1), 600)
        let run = try await QNX.ssh(target, "cd \(project.remoteFolder) && sh run.sh", timeout: .seconds(timeout))
        return Outcome(text: "Built \(project.id), copied \(project.uploadList.map(\.remote).joined(separator: ", ")) to \(target.name) and ran run.sh (exit \(run.status)):\n\(QNX.clip(run.output))",
                       isError: run.status != 0)
    }

    // MARK: Real-time

    private func measureLatency(_ arguments: [String: Any]) async throws -> Outcome {
        let target = try QNX.target(arguments["target"] as? String, running: true)
        let priority = min(max(arguments["priority"] as? Int ?? 63, 1), 199)
        let load = arguments["load"] as? Bool ?? false
        let seconds = min(max(arguments["seconds"] as? Int ?? 5, 2), 60)
        try await QNX.deployProbe(to: target)
        let script = """
            slay -f -Q qmora-rt qmora-load >/dev/null 2>&1
            \(load ? "qmora/bin/qmora-load -p 9 >/dev/null 2>&1 &" : "")
            qmora/bin/qmora-rt -p \(priority) -w 1000 &
            sleep \(seconds)
            slay -f -Q qmora-rt qmora-load >/dev/null 2>&1
            true
            """
        let result = try await QNX.ssh(target, script, timeout: .seconds(seconds + 30))
        return Outcome(text: LatencySummary(output: result.output, priority: priority, load: load).text)
    }

    // MARK: Samples and docs

    private func listSamples(_ arguments: [String: Any]) -> Outcome {
        guard let catalog = SampleCatalog.load() else { return Outcome(text: "The sample catalog is missing.", isError: true) }
        let category = arguments["category"] as? String
        let samples = catalog.samples.filter { category == nil || $0.category.localizedCaseInsensitiveCompare(category!) == .orderedSame }
        return Outcome(text: samples.map { sample in
            "\(sample.id) [\(sample.status.title)] \(sample.title) (\(sample.category)): \(sample.summary)"
                + (sample.needs.isEmpty ? "" : " Needs: \(sample.needs.map(\.title).joined(separator: ", ")).")
                + " \(sample.pageURL.absoluteString)"
        }.joined(separator: "\n"))
    }

    private func searchDocs(_ arguments: [String: Any]) throws -> Outcome {
        guard let query = arguments["query"] as? String, !query.isEmpty else {
            return Outcome(text: "query is required.", isError: true)
        }
        let limit = min(max(arguments["limit"] as? Int ?? 6, 1), 20)
        let index = try DocsIndex.open()
        let (hits, keywordMatch) = try index.searchWithMatch(query, limit: limit)
        guard !hits.isEmpty else { return Outcome(text: "No matches for \"\(query)\".") }
        let words = query.split(separator: " ").count
        let warning = !keywordMatch && words <= 2
            ? "No page of the QNX 8.0 documentation contains \"\(query)\": it is probably not part of QNX (a Linux-only API?). Related passages by meaning:\n\n"
            : ""
        return Outcome(text: warning + hits.enumerated().map { number, hit in
            "\(number + 1). \(hit.title)\(hit.section.isEmpty ? "" : " > \(hit.section)")\n   path: \(hit.path)\n   \(hit.excerpt)"
        }.joined(separator: "\n\n"))
    }

    private func readDoc(_ arguments: [String: Any]) throws -> Outcome {
        guard let path = arguments["path"] as? String else { return Outcome(text: "path is required.", isError: true) }
        let text = try DocsIndex.open().page(path)
        return Outcome(text: QNX.clip(text, limit: 30_000))
    }

    // MARK: Schema helpers

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any],
                             required: [String] = []) -> [String: Any] {
        var schema: [String: Any] = ["type": "object", "properties": properties]
        if !required.isEmpty { schema["required"] = required }
        return ["name": name, "description": description, "inputSchema": schema]
    }

    private static func string(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
    private static func integer(_ description: String) -> [String: Any] { ["type": "integer", "description": description] }
    private static func boolean(_ description: String) -> [String: Any] { ["type": "boolean", "description": description] }
}

/// Turns qmora-rt's per-second lines into a readable summary.
struct LatencySummary {
    let text: String

    init(output: String, priority: Int, load: Bool) {
        let bounds = ["10 µs", "20 µs", "50 µs", "100 µs", "200 µs", "500 µs", "1 ms", "2 ms", "5 ms", "over 5 ms"]
        var count = 0, missed = 0, worst = 0, events = 0
        var total = 0.0
        var buckets = Array(repeating: 0, count: bounds.count)
        var perSecond: [String] = []
        for line in output.split(separator: "\n") where line.hasPrefix("S ") {
            var f: [String: String] = [:]
            for part in line.split(separator: " ") {
                let kv = part.split(separator: "=", maxSplits: 1)
                if kv.count == 2 { f[String(kv[0])] = String(kv[1]) }
            }
            let n = Int(f["n"] ?? "") ?? 0
            // Events the control loop never answered are counted in miss, and e counts them all.
            events += Int(f["e"] ?? "") ?? n
            missed += Int(f["miss"] ?? "") ?? 0
            guard n > 0 else { perSecond.append("  no responses (the control loop did not run)"); continue }
            let avg = Int(f["avg"] ?? "") ?? 0, max = Int(f["max"] ?? "") ?? 0
            count += n; total += Double(avg * n); worst = Swift.max(worst, max)
            for (i, v) in (f["b"] ?? "").split(separator: ",").compactMap({ Int($0) }).enumerated() where i < buckets.count { buckets[i] += v }
            perSecond.append("  \(n) responses, average \(Self.format(avg)), worst \(Self.format(max))")
        }
        var p99 = "–"
        if count > 0 {
            var seen = 0
            for (i, v) in buckets.enumerated() { seen += v; if Double(seen) >= Double(count) * 0.99 { p99 = bounds[i]; break } }
        }
        let header = "Control loop at priority \(priority), \(load ? "with every CPU saturated by busy threads at priority 9" : "on an otherwise idle machine")."
        let missedShare = String(format: "%.1f", Double(missed) * 100 / Double(Swift.max(events, 1)))
        let summary = count == 0
            ? "The control loop never ran: something at a higher or equal priority kept every CPU busy. Missed the 1 ms deadline: \(missed) of \(events) sensor events (\(missedShare)%)."
            : """
              Responses: \(count) of \(events) sensor events. Average \(Self.format(Int(total / Double(count)))), 99% within \(p99), worst \(Self.format(worst)).
              Missed the 1 ms deadline: \(missed) (\(missedShare)% of sensor events).
              """
        text = ([header, summary, "Per second:"] + perSecond
                + [Paths.usesHardwareAcceleration
                   ? "Note: the target is a hardware-accelerated virtual machine (hvf); numbers are close to real hardware, but the worst case includes pauses of the virtual CPU by macOS."
                   : "Note: the target is emulated without hardware acceleration, so absolute numbers are higher than on real hardware; compare settings with each other."])
            .joined(separator: "\n")
    }

    static func format(_ ns: Int) -> String {
        ns >= 1_000_000 ? String(format: "%.1f ms", Double(ns) / 1_000_000) : "\(Int((Double(ns) / 1000).rounded())) µs"
    }
}
