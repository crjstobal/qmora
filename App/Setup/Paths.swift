import Foundation

/// Where everything lives. The QNX SDP and license use the locations QNX tools expect
/// (`~/qnx800`, `~/.qnx`); everything else stays inside qMora's own folder, `~/.qmora`.
/// No path may contain spaces: the QNX Software Center installer splits them
/// ("Application Support" ends up as "~/Support").
enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let support = home.appending(path: ".qmora", directoryHint: .isDirectory)
    static let downloads = support.appending(path: "downloads", directoryHint: .isDirectory)
    static let softwareCenter = support.appending(path: "qsc", directoryHint: .isDirectory)
    static let targets = support.appending(path: "targets", directoryHint: .isDirectory)
    static let defaultTarget = targets.appending(path: "default", directoryHint: .isDirectory)
    static let secrets = support.appending(path: "tmp", directoryHint: .isDirectory)
    static let ssh = support.appending(path: "ssh", directoryHint: .isDirectory)
    static let sshKey = ssh.appending(path: "id_ed25519")
    /// The Real-time probe (qmora-rt, qmora-load): sources copied from the app, and builds.
    static let agent = support.appending(path: "agent", directoryHint: .isDirectory)

    /// The user's projects: visible, theirs, and safe to put under version control.
    static let projects = home.appending(path: "Developer/qMora", directoryHint: .isDirectory)

    static let sdp = home.appending(path: "qnx800", directoryHint: .isDirectory)
    static let qnxDotDir = home.appending(path: ".qnx", directoryHint: .isDirectory)
    static let licenseFile = qnxDotDir.appending(path: "license/licenses")

    /// The QNX Software Center command-line client, once installed.
    static let softwareCenterCLI = softwareCenter.appending(path: "qnxsoftwarecenter/qnxsoftwarecenter_clt")

    static var brew: String? { Shell.locate(["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]) }
    static var container: String? { Shell.locate(["/usr/local/bin/container", "/opt/homebrew/bin/container"]) }
    static var qemu: String? {
        Shell.locate(["/opt/homebrew/bin/qemu-system-aarch64", "/usr/local/bin/qemu-system-aarch64"])
    }

    /// The QEMU that runs QNX with Apple's hardware acceleration (hvf): QEMU 11.2 with the
    /// patch in Patches/, built by Patches/build-qemu.sh. Optional.
    static let acceleratedQemuFile = support.appending(path: "qemu-hvf/bin/qemu-system-aarch64")
    static var acceleratedQemu: String? {
        FileManager.default.isExecutableFile(atPath: acceleratedQemuFile.path) ? acceleratedQemuFile.path : nil
    }

    /// Hardware acceleration is used when the patched QEMU is installed, unless turned off
    /// (`defaults write com.servikaki.qmora useHardwareAcceleration -bool NO`).
    static var usesHardwareAcceleration: Bool {
        acceleratedQemu != nil && UserDefaults.standard.object(forKey: "useHardwareAcceleration") as? Bool ?? true
    }

    /// The QEMU targets start with: the accelerated one when available, else Homebrew's.
    static var emulator: String? { usesHardwareAcceleration ? acceleratedQemu : qemu }

    /// Rosetta: the build container is x86_64 Linux and needs it.
    static var hasRosetta: Bool { FileManager.default.fileExists(atPath: "/Library/Apple/usr/share/rosetta/rosetta") }

    /// What qMora installed itself (as opposed to finding it already there). Reset only removes these.
    enum Installed: String, CaseIterable {
        case sdp, qnxDotDir, qemu, container

        private var marker: URL { Paths.support.appending(path: "installed/\(rawValue)") }
        var isMarked: Bool { FileManager.default.fileExists(atPath: marker.path) }
        func mark() {
            try? Paths.ensure(marker.deletingLastPathComponent())
            FileManager.default.createFile(atPath: marker.path, contents: nil)
        }
    }

    /// A secret shared by qMora and qmora-mcp (a file only this user can read), so that only
    /// qmora-mcp, and not any web page, can ask the app to boot a target through a qmora:// link.
    static var startToken: String {
        let file = support.appending(path: "start-token")
        if let token = try? String(contentsOf: file, encoding: .utf8), token.count >= 32 { return token }
        let token = UUID().uuidString + UUID().uuidString
        try? ensure(support)
        FileManager.default.createFile(atPath: file.path, contents: Data(token.utf8), attributes: [.posixPermissions: 0o600])
        return token
    }

    static func ensure(_ urls: URL...) throws {
        for url in urls {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
