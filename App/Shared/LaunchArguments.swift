import Foundation

/// Test and recording switches passed at launch (`open qMora.app --args -qmoraArea targets`).
/// Only the launch arguments count: a value saved with `defaults write` is ignored, so a stray
/// setting can never start an install or a demo on its own.
@MainActor
final class LaunchArguments {
    static let shared = LaunchArguments()

    private let values = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    private var consumed: Set<String> = []

    func string(forKey key: String) -> String? {
        guard !consumed.contains(key) else { return nil }
        return values[key].map { "\($0)" }
    }

    func bool(forKey key: String) -> Bool {
        guard let value = string(forKey: key)?.lowercased() else { return false }
        return ["yes", "true", "1"].contains(value)
    }

    /// A one-shot flag: read once, then gone for the rest of the session.
    func removeObject(forKey key: String) { consumed.insert(key) }
}
