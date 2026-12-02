import Foundation
import Security

/// The myQNX account and license key, kept in the login keychain. Never written to disk in clear,
/// except for a few seconds in a 0600 env file handed to the build container.
struct Credentials: Codable, Sendable, Equatable {
    var user: String
    var password: String
    var licenseKey: String

    var isComplete: Bool {
        // The license key is optional: without it qMora activates the license deployed to the account.
        ![user, password].contains { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private static let service = "com.servikaki.qmora"
    private static let account = "myQNX"

    static func load() -> Credentials? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(Credentials.self, from: data)
    }

    func save() throws {
        let data = try JSONEncoder().encode(self)
        Self.delete()
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.service,
            kSecAttrAccount as String: Self.account,
            kSecAttrLabel as String: "qMora: myQNX account",
            kSecValueData as String: data,
        ]
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }

    static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    /// Writes the credentials as an env file readable only by this user, for `container exec --env-file`.
    /// The caller deletes it as soon as the command finishes.
    func writeEnvFile() throws -> URL {
        try Paths.ensure(Paths.secrets)
        let url = Paths.secrets.appending(path: "myqnx-\(UUID().uuidString).env")
        let text = "QNX_USER=\(user)\nQNX_PASSWORD=\(password)\nQNX_LICENSE_KEY=\(licenseKey)\n"
        FileManager.default.createFile(atPath: url.path, contents: Data(text.utf8),
                                       attributes: [.posixPermissions: 0o600])
        return url
    }
}
