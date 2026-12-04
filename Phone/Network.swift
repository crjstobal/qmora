import Foundation
import Network

/// A QNX target the phone can read: found with Bonjour (a target qMora runs on a Mac) or
/// typed in (a board in the field running qmora-status).
struct TargetEndpoint: Identifiable, Hashable, Sendable {
    enum Source: Hashable, Sendable { case bonjour, manual }
    let name: String
    let detail: String
    let source: Source
    let endpoint: NWEndpoint
    var id: String { "\(source)-\(name)-\(detail)" }

    /// "192.168.1.20:8790", "pi.local" (port 8790) or "[fe80::1]:8790".
    static func manual(_ text: String) -> TargetEndpoint? {
        var host = text.trimmingCharacters(in: .whitespaces)
        var port: UInt16 = 8790
        if let colon = host.lastIndex(of: ":"), !host.hasSuffix("]"), host.filter({ $0 == ":" }).count == 1 || host.hasPrefix("[") {
            guard let value = UInt16(host[host.index(after: colon)...]) else { return nil }
            port = value
            host = String(host[..<colon])
        }
        host = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else { return nil }
        return TargetEndpoint(name: host, detail: "\(host):\(port)", source: .manual,
                              endpoint: .hostPort(host: .init(host), port: nwPort))
    }
}

/// Reads `GET /status` with a plain TCP connection: works the same for Bonjour services and for
/// addresses, and needs no exception from App Transport Security.
enum StatusClient {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func fetch(_ endpoint: NWEndpoint, timeout: Duration = .seconds(3)) async throws -> TargetStatus {
        let data = try await get(endpoint, path: "/status", timeout: timeout)
        return try TargetStatus.decode(data)
    }

    static func get(_ endpoint: NWEndpoint, path: String, timeout: Duration) async throws -> Data {
        let parameters = NWParameters.tcp
        // A Mac's Bonjour name also resolves to link-local IPv6; v4 is enough there. An address
        // typed in is used as written, IPv6 included.
        if case .service = endpoint, let ip = parameters.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4
        }
        let connection = NWConnection(to: endpoint, using: parameters)
        let request = Data("GET \(path) HTTP/1.0\r\nHost: qnx\r\nConnection: close\r\n\r\n".utf8)
        let exchange = Exchange(connection: connection)
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: Data.self) { group in
                group.addTask { try await exchange.run(request) }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw Failure(message: "The target did not answer in time.")
                }
                defer { group.cancelAll(); connection.cancel() }
                let response = try await group.next()!
                return try body(of: response)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private static func body(of response: Data) throws -> Data {
        let separator = Data("\r\n\r\n".utf8)
        guard let range = response.range(of: separator) else { throw Failure(message: "Not an HTTP answer.") }
        let header = String(decoding: response[..<range.lowerBound], as: UTF8.self)
        guard header.hasPrefix("HTTP/1.0 200") || header.hasPrefix("HTTP/1.1 200") else {
            throw Failure(message: header.split(separator: "\r\n").first.map(String.init) ?? "Unexpected answer.")
        }
        return response[range.upperBound...]
    }

    /// One request and the whole answer (the server closes the connection when done).
    private final class Exchange: @unchecked Sendable {
        private let connection: NWConnection
        private let queue = DispatchQueue(label: "qmora.status")
        private var received = Data()
        private var continuation: CheckedContinuation<Data, Error>?

        init(connection: NWConnection) { self.connection = connection }

        func run(_ request: Data) async throws -> Data {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    self.continuation = continuation
                    self.connection.stateUpdateHandler = { [self] state in
                        switch state {
                        case .ready:
                            connection.send(content: request, completion: .contentProcessed { error in
                                if let error { self.finish(.failure(error)) } else { self.receive() }
                            })
                        case .failed(let error), .waiting(let error):
                            finish(.failure(error))
                        case .cancelled:
                            finish(.failure(CancellationError()))
                        default:
                            break
                        }
                    }
                    self.connection.start(queue: self.queue)
                }
            }
        }

        private func receive() {
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [self] data, _, isComplete, error in
                if let data { received.append(data) }
                if let error { finish(.failure(error)) } else if isComplete { finish(.success(received)) } else { receive() }
            }
        }

        private func finish(_ result: Result<Data, Error>) {
            guard let continuation else { return }
            self.continuation = nil
            continuation.resume(with: result)
        }
    }
}

/// Finds qMora targets on the local network (`_qmora._tcp`, announced by qMora on a Mac).
@MainActor @Observable
final class TargetBrowser {
    private(set) var found: [TargetEndpoint] = []
    private(set) var isBrowsing = false
    private var browser: NWBrowser?

    func start() {
        guard browser == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_qmora._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { results, _ in
            let endpoints = results.compactMap { result -> TargetEndpoint? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                var detail = "On your network"
                if case .bonjour(let txt) = result.metadata, txt["via"] == "qemu" { detail = "QEMU on a Mac" }
                return TargetEndpoint(name: name, detail: detail, source: .bonjour, endpoint: result.endpoint)
            }
            Task { @MainActor in self.found = endpoints.sorted { $0.name < $1.name } }
        }
        browser.stateUpdateHandler = { state in
            Task { @MainActor in self.isBrowsing = { if case .ready = state { true } else { false } }() }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        isBrowsing = false
    }
}

/// Addresses the user typed, kept between launches.
@MainActor @Observable
final class SavedTargets {
    private static let key = "savedTargets"
    private(set) var addresses: [String] = UserDefaults.standard.stringArray(forKey: SavedTargets.key) ?? []

    var endpoints: [TargetEndpoint] { addresses.compactMap(TargetEndpoint.manual) }

    func add(_ address: String) {
        let clean = address.trimmingCharacters(in: .whitespaces)
        guard TargetEndpoint.manual(clean) != nil, !addresses.contains(clean) else { return }
        addresses.append(clean)
        UserDefaults.standard.set(addresses, forKey: Self.key)
    }

    func remove(_ endpoint: TargetEndpoint) {
        addresses.removeAll { TargetEndpoint.manual($0)?.id == endpoint.id }
        UserDefaults.standard.set(addresses, forKey: Self.key)
    }
}
