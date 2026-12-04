import Foundation

/// The AI Assistants area: which clients have qmora-mcp, the skill, and the docs index.
@MainActor @Observable
final class AIModel {
    struct ClientState: Equatable {
        var installed = false
        var connected = false
        /// Connected to a qmora-mcp at another path (qMora was moved): Connect again to fix it.
        var stale = false
    }

    enum DocsState: Equatable {
        case unknown, missing, ready(String), building(done: Int, total: Int), failed(String)
    }

    private(set) var clients: [String: ClientState] = [:]
    private(set) var skills: [String: Bool] = [:]
    private(set) var docs: DocsState = .unknown
    var message: String?

    // Trying the docs search from the app.
    var query = ""
    private(set) var results: [DocsIndex.Hit] = []
    private(set) var isSearching = false

    func refresh() {
        for client in AIClient.all {
            clients[client.id] = ClientState(installed: client.isInstalled, connected: client.isConnected,
                                             stale: client.isStale)
        }
        for destination in SkillDestination.all { skills[destination.id] = destination.isInstalled }
        if case .building = docs { return }
        docs = FileManager.default.fileExists(atPath: DocsIndex.file.path) ? .ready(DocsIndex.statusLine()) : .missing
    }

    // MARK: Clients

    func toggle(_ client: AIClient) {
        let state = clients[client.id] ?? ClientState()
        let connected = state.connected && !state.stale
        Task {
            do {
                if connected { try await client.disconnect() } else { try await client.connect() }
            } catch {
                message = error.localizedDescription
            }
            refresh()
        }
    }

    // MARK: Skill

    func toggleSkill(_ destination: SkillDestination) {
        do {
            if destination.isInstalled { try destination.remove() } else { try destination.install() }
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }

    // MARK: Docs

    func buildDocs() {
        if case .building = docs { return }
        docs = .building(done: 0, total: 0)
        Task.detached(priority: .utility) {
            do {
                try DocsIndex.build { done, total in
                    Task { @MainActor in self.docs = .building(done: done, total: total) }
                }
                await MainActor.run { self.docs = .ready(DocsIndex.statusLine()) }
            } catch {
                await MainActor.run { self.docs = .failed(error.localizedDescription) }
            }
        }
    }

    func search() {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { results = []; return }
        isSearching = true
        Task.detached(priority: .userInitiated) {
            let hits = (try? DocsIndex.open().search(query, limit: 6)) ?? []
            await MainActor.run {
                self.results = hits
                self.isSearching = false
            }
        }
    }
}
