import Foundation

/// Errors from running setup steps and tools, shared by the app and qmora-mcp.
enum InstallError: LocalizedError {
    case commandFailed(String, Int32)
    case missingTool(String)
    case needsManualStep(String)

    var errorDescription: String? {
        switch self {
        case .commandFailed(let title, let status): "\(title) failed (exit code \(status))."
        case .missingTool(let name): "\(name) is not installed yet."
        case .needsManualStep(let message): message
        }
    }
}
