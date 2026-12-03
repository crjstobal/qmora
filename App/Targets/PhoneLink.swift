import Foundation

/// Makes running targets visible to qMora for iPhone. When a target is ready, it copies the
/// status server (qmora-status) to it, starts it, and announces the target on the local network
/// with Bonjour (`_qmora._tcp`). QEMU forwards the target's port 8790 to `statusPort` on the
/// Mac, so the phone talks to the server inside QNX, not to qMora.
@MainActor @Observable
final class PhoneLink {
    static let shared = PhoneLink()
    static let serviceType = "_qmora._tcp."

    @ObservationIgnored private var services: [String: NetService] = [:]
    /// Targets announced on the network right now, by id.
    private(set) var published: Set<String> = []

    func targetReady(_ target: TargetConfig, runtime: TargetRuntime) {
        guard TargetConfig.sharesWithPhone else { return }
        Task {
            do {
                try await AgentPrograms.build(into: runtime)
                try await AgentPrograms.upload(AgentPrograms.files(["qmora-status"]), to: target, into: runtime)
                let script = "cd \(AgentPrograms.remoteFolder); slay -f -Q qmora-status >/dev/null 2>&1; nohup ./qmora-status > status.log 2>&1 & sleep 0.5; cat status.log"
                let result = await Shell.run("/usr/bin/ssh", target.sshArguments(script))
                guard result.succeeded, runtime.state == .ready else { return }
                publish(target)
                runtime.append("qMora for iPhone can read this target: \(Self.address(for: target)) (Bonjour: \(target.name)).", .step)
            } catch {
                runtime.append("The status server for iPhone did not start: \(error.localizedDescription)", .error)
            }
        }
    }

    func targetStopped(_ target: TargetConfig) {
        services.removeValue(forKey: target.id)?.stop()
        published.remove(target.id)
    }

    func isPublished(_ target: TargetConfig) -> Bool { published.contains(target.id) }

    private func publish(_ target: TargetConfig) {
        services[target.id]?.stop()
        let service = NetService(domain: "local.", type: Self.serviceType, name: target.name, port: Int32(target.statusPort))
        service.setTXTRecord(NetService.data(fromTXTRecord: [
            "target": Data(target.id.utf8),
            "path": Data("/status".utf8),
            "via": Data("qemu".utf8),
        ]))
        service.publish()
        services[target.id] = service
        published.insert(target.id)
    }

    /// The Mac's address on the local network and the target's status port, for typing it in.
    static func address(for target: TargetConfig) -> String {
        "\(lanAddress() ?? "this Mac"):\(target.statusPort)"
    }

    /// First IPv4 address of a Wi-Fi or Ethernet interface (en0, en1…).
    static func lanAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        var found: [String: String] = [:]
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                found[name] = String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            }
        }
        return found.keys.sorted().first.flatMap { found[$0] }
    }
}
