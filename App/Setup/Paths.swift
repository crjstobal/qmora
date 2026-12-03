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

    static func ensure(_ urls: URL...) throws {
        for url in urls {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        }
    }
}
