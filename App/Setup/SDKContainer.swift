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

    /// Half the Mac's cores (2 to 4) and a quarter of its memory (2 to 6 GB): enough for qcc
    /// without starving an 8 GB Mac.
    private static var cpus: Int { min(4, max(2, ProcessInfo.processInfo.activeProcessorCount / 2)) }
    private static var memory: String {
        let gigabytes = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
        return "\(min(6, max(2, gigabytes / 4)))g"
    }

    /// Stops the build container (it keeps memory while idle). Fire and forget, for quitting.
    static func stopInBackground() {
        guard let container = Paths.container else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: container)
        process.arguments = ["stop", name]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
    }

    /// Stops the QNX Software Center inside the container, which keeps going when the
    /// `container exec` that started it is cancelled.
    static func stopSoftwareCenter() async {
        guard let container = Paths.container else { return }
        _ = await Shell.run(container, ["exec", name, "pkill", "-f", "qnxsoftwarecenter"])
    }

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
                        create() {
                          \(Shell.quote(container)) run -d --name \(name) --arch amd64 \
                            --cpus \(cpus) --memory \(memory) \
                            -v \(Shell.quote(home)):\(Shell.quote(home)) \
                            -e HOME=\(Shell.quote(home)) -w \(Shell.quote(home)) \
                            \(image) sleep infinity
                        }
                        if \(Shell.quote(container)) inspect \(name) >/dev/null 2>&1; then
                          if \(Shell.quote(container)) exec \(name) true >/dev/null 2>&1 \
                             || \(Shell.quote(container)) start \(name); then
                            echo "Container \(name) is running."
                          else
                            echo "Container \(name) would not start: creating it again."
                            \(Shell.quote(container)) rm -f \(name) >/dev/null 2>&1 || true
                            create
                          fi
                        else
                          create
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
