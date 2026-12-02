import Foundation

/// The Linux x86_64 container that hosts the QNX tools (QNX has no macOS host tools).
/// It runs under Rosetta through Apple's `container`, and mounts the user's home folder at the
/// same path, so `~/qnx800`, `~/.qnx` and project folders have identical paths inside and out.
enum SDKContainer {
    static let name = "qmora-sdk"
    static let image = "docker.io/library/ubuntu:22.04"

    /// Packages the QNX Software Center client and SDP host tools need on Ubuntu.
    static let packages = [
        "ca-certificates", "curl", "python3", "make", "file", "unzip", "xz-utils", "bzip2",
        "rsync", "openssh-client", "sshpass", "libglib2.0-0", "libfontconfig1", "libxrender1",
        "libxtst6", "libxi6", "locales",
    ]

    private static let marker = "/var/lib/qmora-ready"

    /// Steps that make sure the container exists, runs, and has its packages. Each is a command
    /// for the step runner; all are safe to repeat.
    static func prepareCommands(container: String) -> [Command] {
        let home = Paths.home.path
        let setupScript = """
            set -e
            # The QNX Software Center (Java) keeps licenses under the passwd home, not $HOME, and
            # refuses a symlinked ~/.qnx. Make root's home the user's home folder.
            rm -f /root/.qnx 2>/dev/null || true
            sed -i -E "s#^(root:[^:]*:0:0:[^:]*:)[^:]*:#\\1\(home):#" /etc/passwd
            if [ -f \(marker) ]; then echo "Container already prepared."; exit 0; fi
            export DEBIAN_FRONTEND=noninteractive
            apt-get update
            apt-get install -y --no-install-recommends \(packages.joined(separator: " "))
            locale-gen en_US.UTF-8 || true
            touch \(marker)
            """
        return [
            Command("Starting container services",
                    container, ["system", "start", "--enable-kernel-install"]),
            Command("Creating the QNX build container",
                    "/bin/sh", ["-c", """
                        if \(Shell.quote(container)) inspect \(name) >/dev/null 2>&1; then
                          \(Shell.quote(container)) start \(name) 2>/dev/null || true
                          echo "Container \(name) is running."
                        else
                          \(Shell.quote(container)) run -d --name \(name) --arch amd64 \
                            --cpus 4 --memory 6g \
                            -v \(Shell.quote(home)):\(Shell.quote(home)) \
                            -e HOME=\(Shell.quote(home)) -w \(Shell.quote(home)) \
                            \(image) sleep infinity
                        fi
                        """]),
            Command("Installing Linux packages in the container",
                    container, ["exec", name, "/bin/bash", "-c", setupScript]),
        ]
    }

    /// A command run inside the container as root, with HOME set to the user's home folder.
    static func exec(_ title: String, container: String, script: String, envFile: URL? = nil) -> Command {
        var arguments = ["exec"]
        if let envFile { arguments += ["--env-file", envFile.path] }
        arguments += ["-e", "HOME=\(Paths.home.path)", name, "/bin/bash", "-c", "set -e\n" + script]
        return Command(title, container, arguments)
    }
}

/// One command shown in the setup log.
struct Command: Sendable {
    let title: String
    let executable: String
    let arguments: [String]
    var environment: [String: String]? = nil

    init(_ title: String, _ executable: String, _ arguments: [String], environment: [String: String]? = nil) {
        self.title = title
        self.executable = executable
        self.arguments = arguments
        self.environment = environment
    }
}
