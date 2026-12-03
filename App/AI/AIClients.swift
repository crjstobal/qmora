import AppKit
import Foundation

/// An AI app or coding agent that can use qmora-mcp, and how to register it there.
/// Every client takes the same stdio server; they only differ in where the setting lives.
struct AIClient: Identifiable, Hashable {
    enum Format: Hashable {
        /// JSON file with servers under `key`; `entry` is the server object.
        case json(file: String, key: String, stdioType: Bool)
        /// Codex's TOML config.
        case codexToml
        /// Shown as a snippet to paste (the file may hold comments we must not rewrite).
        case manual(file: String)
    }

    let id: String
    let name: String
    let symbol: String
    let format: Format
    /// Bundle ID or command-line tool that tells whether it is installed.
    let appBundleID: String?
    let commandNames: [String]
    let note: String

    static let all: [AIClient] = [
        AIClient(id: "claude-code", name: "Claude Code", symbol: "terminal",
                 format: .json(file: "~/.claude.json", key: "mcpServers", stdioType: true),
                 appBundleID: nil, commandNames: ["claude"],
                 note: "Available in every project (user scope). Restart running sessions."),
        AIClient(id: "codex", name: "Codex", symbol: "terminal",
                 format: .codexToml, appBundleID: "com.openai.codex", commandNames: ["codex"],
                 note: "Added to ~/.codex/config.toml; used by the Codex CLI, app and IDE extension."),
        AIClient(id: "cursor", name: "Cursor", symbol: "cursorarrow.rays",
                 format: .json(file: "~/.cursor/mcp.json", key: "mcpServers", stdioType: false),
                 appBundleID: "com.todesktop.230313mzl4w4u92", commandNames: ["cursor"],
                 note: "Global MCP settings. Enable qmora in Cursor > Settings > MCP if asked."),
        AIClient(id: "vscode", name: "VS Code (GitHub Copilot)", symbol: "chevron.left.forwardslash.chevron.right",
                 format: .json(file: "~/Library/Application Support/Code/User/mcp.json", key: "servers", stdioType: true),
                 appBundleID: "com.microsoft.VSCode", commandNames: ["code"],
                 note: "User-level mcp.json, for Copilot's agent mode. Also works next to the QNX Toolkit."),
        AIClient(id: "windsurf", name: "Windsurf", symbol: "wind",
                 format: .json(file: "~/.codeium/windsurf/mcp_config.json", key: "mcpServers", stdioType: false),
                 appBundleID: "com.exafunction.windsurf", commandNames: ["windsurf"],
                 note: "Refresh the MCP list in Cascade after connecting."),
        AIClient(id: "gemini", name: "Gemini CLI", symbol: "sparkle",
                 format: .json(file: "~/.gemini/settings.json", key: "mcpServers", stdioType: false),
                 appBundleID: nil, commandNames: ["gemini"],
                 note: "User settings; every Gemini CLI session sees qmora."),
        AIClient(id: "claude-desktop", name: "Claude Desktop", symbol: "bubble.left.and.text.bubble.right",
                 format: .json(file: "~/Library/Application Support/Claude/claude_desktop_config.json", key: "mcpServers", stdioType: false),
                 appBundleID: "com.anthropic.claudefordesktop", commandNames: [],
                 note: "Quit and reopen Claude Desktop after connecting."),
        AIClient(id: "zed", name: "Zed", symbol: "bolt.horizontal",
                 format: .manual(file: "~/.config/zed/settings.json"),
                 appBundleID: "dev.zed.Zed", commandNames: ["zed"],
                 note: "Zed's settings allow comments, so paste this under \"context_servers\" yourself."),
    ]

    static var serverPath: String {
        Bundle.main.bundleURL.appending(path: "Contents/MacOS/qmora-mcp").path
    }

    var isInstalled: Bool {
        if let appBundleID, NSWorkspace.shared.urlForApplication(withBundleIdentifier: appBundleID) != nil { return true }
        return commandNames.contains { Self.command($0) != nil }
    }

    /// Where the setting is written, with ~ expanded.
    var configFile: URL {
        switch format {
        case .json(let file, _, _), .manual(let file): Self.expand(file)
        case .codexToml: Self.expand("~/.codex/config.toml")
        }
    }

    var isConnected: Bool {
        guard let text = try? String(contentsOf: configFile, encoding: .utf8) else { return false }
        switch format {
        case .json(_, let key, _):
            guard let root = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                  let servers = root[key] as? [String: Any] else { return false }
            return servers["qmora"] != nil
        case .codexToml: return text.contains("[mcp_servers.qmora]")
        case .manual: return text.contains("qmora-mcp")
        }
    }

    /// The text that registers qmora, as it appears in the client's file.
    var snippet: String {
        let path = Self.serverPath
        switch format {
        case .json(_, let key, let stdioType):
            let entry = stdioType ? #"{ "type": "stdio", "command": "\#(path)", "args": [] }"# : #"{ "command": "\#(path)", "args": [] }"#
            return "\"\(key)\": {\n  \"qmora\": \(entry)\n}"
        case .codexToml:
            return "[mcp_servers.qmora]\ncommand = \"\(path)\"\nargs = []\nstartup_timeout_sec = 30\ntool_timeout_sec = 900"
        case .manual:
            return "\"context_servers\": {\n  \"qmora\": {\n    \"source\": \"custom\",\n    \"command\": \"\(path)\",\n    \"args\": []\n  }\n}"
        }
    }

    /// Claude Code rewrites ~/.claude.json while it runs, so its own command is the safe way in.
    private var claudeCLI: String? { id == "claude-code" ? Self.command("claude") : nil }

    /// Adds qmora to the client's settings, keeping a backup of the file it changes.
    func connect() async throws {
        if let claude = claudeCLI {
            let result = await Shell.run(claude, ["mcp", "add", "--scope", "user", "qmora", "--", Self.serverPath])
            if !result.succeeded && !result.output.contains("already exists") {
                throw InstallError.needsManualStep("claude mcp add failed: \(result.output)")
            }
            return
        }
        let fm = FileManager.default
        let file = configFile
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let existing = try? Data(contentsOf: file)
        if let existing { try existing.write(to: file.appendingPathExtension("qmora-backup")) }
        switch format {
        case .json(_, let key, let stdioType):
            var root: [String: Any] = [:]
            if let existing, !existing.isEmpty {
                guard let parsed = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else {
                    throw InstallError.needsManualStep("\(file.path) has comments or is not plain JSON, so qMora will not rewrite it. Paste the snippet shown below into it instead.")
                }
                root = parsed
            }
            var servers = root[key] as? [String: Any] ?? [:]
            var entry: [String: Any] = ["command": Self.serverPath, "args": [String]()]
            if stdioType { entry["type"] = "stdio" }
            servers["qmora"] = entry
            root[key] = servers
            let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: file, options: .atomic)
        case .codexToml:
            var text = existing.map { String(decoding: $0, as: UTF8.self) } ?? ""
            guard !text.contains("[mcp_servers.qmora]") else { return }
            if !text.isEmpty && !text.hasSuffix("\n") { text += "\n" }
            text += "\n# Added by qMora: QNX 8.0 tools (targets, builds, docs).\n" + snippet + "\n"
            try Data(text.utf8).write(to: file, options: .atomic)
        case .manual:
            throw InstallError.needsManualStep("Paste the snippet into \(file.path).")
        }
    }

    func disconnect() async throws {
        if let claude = claudeCLI {
            _ = await Shell.run(claude, ["mcp", "remove", "--scope", "user", "qmora"])
            return
        }
        guard let existing = try? Data(contentsOf: configFile) else { return }
        switch format {
        case .json(_, let key, _):
            guard var root = try? JSONSerialization.jsonObject(with: existing) as? [String: Any] else { return }
            var servers = root[key] as? [String: Any] ?? [:]
            servers["qmora"] = nil
            root[key] = servers
            try existing.write(to: configFile.appendingPathExtension("qmora-backup"))
            let data = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: configFile, options: .atomic)
        case .codexToml:
            var lines = String(decoding: existing, as: UTF8.self).components(separatedBy: "\n")
            guard let start = lines.firstIndex(of: "[mcp_servers.qmora]") else { return }
            var end = start + 1
            while end < lines.count && !lines[end].hasPrefix("[") { end += 1 }
            var from = start
            if from > 0 && lines[from - 1].hasPrefix("# Added by qMora") { from -= 1 }
            lines.removeSubrange(from..<end)
            try existing.write(to: configFile.appendingPathExtension("qmora-backup"))
            try Data(lines.joined(separator: "\n").utf8).write(to: configFile, options: .atomic)
        case .manual:
            break
        }
    }

    static func expand(_ path: String) -> URL {
        URL(fileURLWithPath: path.replacingOccurrences(of: "~", with: Paths.home.path, options: .anchored))
    }

    /// Looks for a command where installers usually put it (apps do not get the user's PATH).
    static func command(_ name: String) -> String? {
        let home = Paths.home.path
        return Shell.locate(["/opt/homebrew/bin/\(name)", "/usr/local/bin/\(name)", "\(home)/.local/bin/\(name)",
                             "\(home)/.claude/local/\(name)", "\(home)/.npm-global/bin/\(name)", "\(home)/.bun/bin/\(name)"])
    }
}

/// Where coding agents look for skills (the Agent Skills format: a folder with SKILL.md).
struct SkillDestination: Identifiable, Hashable {
    let id: String
    let name: String
    let folder: String

    static let all = [
        SkillDestination(id: "claude", name: "Claude Code", folder: "~/.claude/skills"),
        SkillDestination(id: "codex", name: "Codex", folder: "~/.codex/skills"),
        SkillDestination(id: "agents", name: "Other agents (~/.agents)", folder: "~/.agents/skills"),
    ]

    static let skillName = "qnx-qmora"
    static var bundled: URL? { Bundle.main.resourceURL?.appending(path: "Skill/\(skillName)", directoryHint: .isDirectory) }

    var target: URL { AIClient.expand(folder).appending(path: Self.skillName, directoryHint: .isDirectory) }
    var isInstalled: Bool { FileManager.default.fileExists(atPath: target.appending(path: "SKILL.md").path) }

    func install() throws {
        guard let bundled = Self.bundled else { throw InstallError.needsManualStep("The skill is missing from qMora.") }
        let fm = FileManager.default
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: target)
        try fm.copyItem(at: bundled, to: target)
    }

    func remove() throws { try FileManager.default.removeItem(at: target) }
}
