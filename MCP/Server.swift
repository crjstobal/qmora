import Foundation

/// qmora-mcp: qMora's Model Context Protocol server, for any MCP client (Claude Code, Codex,
/// Cursor, VS Code, Windsurf, Zed, Gemini CLI, Claude Desktop...).
///
/// Transport: stdio, one JSON-RPC message per line on stdin and stdout; logs go to stderr.
/// Speaks both protocol eras: the 2026-07-28 one (server/discover, per-request metadata)
/// and the earlier ones that open with an initialize handshake.
@main
struct QMoraMCP {
    static let name = "qmora"
    static let version = "0.1.0"
    static let modernVersions = ["2026-07-28"]
    static let legacyVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    static let instructions = """
        qMora drives QNX 8.0 development on this Mac: QNX targets emulated by QEMU (aarch64), \
        projects built with the QNX SDP's qcc inside a Linux container, and QNX's own documentation.
        Typical flow: qnx_status, then start_target if needed, then build_project / run_project \
        or run_on_target. Use search_qnx_docs before guessing at a QNX API: QNX is POSIX but not Linux \
        (no epoll or eventfd; message passing, pulses and resource managers instead; programs start at \
        priority 10; `slay` exits with the number of processes it stopped, not 0).
        """

    static func main() async {
        // `qmora-mcp --build-docs` builds the documentation index from a terminal.
        if CommandLine.arguments.contains("--build-docs") {
            do {
                try DocsIndex.build { done, total in
                    FileHandle.standardError.write(Data("\rIndexing QNX documentation: \(done)/\(total) pages".utf8))
                }
                print("\n" + DocsIndex.statusLine())
            } catch {
                print("\n\(error.localizedDescription)")
                exit(1)
            }
            return
        }
        let tools = Tools()
        for await line in StdinLines() {
            guard let data = line.data(using: .utf8),
                  let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                send(error: -32700, message: "Parse error", id: NSNull())
                continue
            }
            let id = message["id"]
            guard let method = message["method"] as? String else { continue }  // a response: ignore
            let params = message["params"] as? [String: Any] ?? [:]
            // Notifications (no id) need no answer.
            guard let id else { continue }

            switch method {
            case "server/discover":
                send(result: [
                    "resultType": "complete",
                    "supportedVersions": modernVersions + legacyVersions,
                    "capabilities": ["tools": [String: Any]()],
                    "_meta": ["io.modelcontextprotocol/serverInfo": ["name": name, "version": version]],
                    "instructions": instructions,
                    "ttlMs": 3_600_000,
                    "cacheScope": "public",
                ], id: id)
            case "initialize":
                let requested = params["protocolVersion"] as? String ?? ""
                let chosen = (modernVersions + legacyVersions).contains(requested) ? requested : legacyVersions[0]
                send(result: [
                    "protocolVersion": chosen,
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": name, "title": "qMora", "version": version],
                    "instructions": instructions,
                ], id: id)
            case "ping":
                send(result: [String: Any](), id: id)
            case "tools/list":
                send(result: ["resultType": "complete", "tools": Tools.definitions], id: id)
            case "tools/call":
                let toolName = params["name"] as? String ?? ""
                let arguments = params["arguments"] as? [String: Any] ?? [:]
                let outcome = await tools.call(toolName, arguments)
                send(result: [
                    "resultType": "complete",
                    "content": [["type": "text", "text": outcome.text]],
                    "isError": outcome.isError,
                ], id: id)
            default:
                send(error: -32601, message: "Method not found: \(method)", id: id)
            }
        }
    }

    static func send(result: [String: Any], id: Any) {
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    static func send(error code: Int, message: String, id: Any) {
        write(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
    }

    private static func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    static func log(_ text: String) {
        FileHandle.standardError.write(Data("qmora-mcp: \(text)\n".utf8))
    }
}

/// Lines from stdin, read on a background thread so the server can await tool work.
struct StdinLines: AsyncSequence {
    typealias Element = String

    func makeAsyncIterator() -> AsyncStream<String>.Iterator {
        AsyncStream<String> { continuation in
            Thread.detachNewThread {
                while let line = readLine(strippingNewline: true) {
                    if !line.trimmingCharacters(in: .whitespaces).isEmpty { continuation.yield(line) }
                }
                continuation.finish()
            }
        }
        .makeAsyncIterator()
    }
}
