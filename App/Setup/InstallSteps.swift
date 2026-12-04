import AppKit
import Foundation

/// What each setup step actually does. Every step can be repeated safely.
@MainActor
struct InstallSteps {
    let model: SetupModel

    func install(_ kind: Requirement.Kind) async throws {
        switch kind {
        case .mac:
            throw InstallError.needsManualStep("qMora needs an Apple Silicon Mac with macOS 26 or later.")
        case .homebrew:
            NSWorkspace.shared.open(URL(string: "https://brew.sh")!)
            throw InstallError.needsManualStep("Install Homebrew from brew.sh, then press Check Again.")
        case .containerRuntime: try await installContainerTool()
        case .qemu: try await installQEMU()
        case .license: try await activateLicense()
        case .sdp: try await installSDP()
        case .target: try await buildTarget()
        case .acceleration: try await buildAcceleratedQEMU()
        }
    }

    // MARK: Steps

    /// Downloads Apple's signed `container` installer and runs it with an administrator prompt,
    /// and installs Rosetta, which the x86_64 build container runs under.
    private func installContainerTool() async throws {
        if !Paths.hasRosetta {
            model.append("macOS will ask for your administrator password to install Rosetta.")
            try await model.run(Command("Installing Rosetta", "/usr/bin/osascript", [
                "-e", "do shell script \"/usr/sbin/softwareupdate --install-rosetta --agree-to-license\" with administrator privileges",
            ]))
        }
        guard Paths.container == nil else { return }
        let downloader = Downloader()
        model.append("Looking up the latest release of Apple container on GitHub")
        let url = try await downloader.containerInstallerURL()
        let package = try await download(url, with: downloader)
        model.append("macOS will ask for your administrator password to install it.")
        try await model.run(Command("Installing \(package.lastPathComponent)", "/usr/bin/osascript", [
            "-e", "do shell script \"/usr/sbin/installer -pkg \" & quoted form of \(appleScriptString(package.path)) & \" -target /\" with administrator privileges",
        ]))
        Paths.Installed.container.mark()
    }

    private func installQEMU() async throws {
        guard let brew = Paths.brew else { throw InstallError.missingTool("Homebrew") }
        try await model.run(Command("brew install qemu", brew, ["install", "qemu"],
                                    environment: ["NONINTERACTIVE": "1", "HOMEBREW_NO_ENV_HINTS": "1"]))
        Paths.Installed.qemu.mark()
    }

    /// Prepares the Linux container, downloads and installs the QNX Software Center inside it,
    /// then activates the license with the user's myQNX account.
    private func activateLicense() async throws {
        let credentials = try requireCredentials()
        try await prepareContainer()

        if !FileManager.default.fileExists(atPath: Paths.softwareCenterCLI.path) {
            let downloader = Downloader()
            model.append("Signing in to myQNX as \(credentials.user)")
            try await downloader.logIn(user: credentials.user, password: credentials.password)
            let url = try await downloader.softwareCenterInstallerURL()
            let installer = try await download(url, with: downloader)
            try Paths.ensure(Paths.softwareCenter)
            try await model.run(SDKContainer.exec("Installing the QNX Software Center", container: try container(), script: """
                chmod +x \(Shell.quote(installer.path))
                \(Shell.quote(installer.path)) force-override disable-auto-start agree-to-license-terms \(Shell.quote(Paths.softwareCenter.path))
                """))
        }

        if !FileManager.default.fileExists(atPath: Paths.qnxDotDir.path) { Paths.Installed.qnxDotDir.mark() }
        try await withCredentialsFile(credentials) { envFile in
            // A typed key can be wrong (QNX keys look like 123456-12345678; people drop the dash).
            // If it fails, or none was given, activate the license deployed to the myQNX account.
            try await model.run(SDKContainer.exec("Activating your QNX license", container: try container(), script: """
                cd \(Shell.quote(Paths.softwareCenterCLI.deletingLastPathComponent().path))
                clt() { ./qnxsoftwarecenter_clt -myqnx.user "$QNX_USER" -myqnx.password "$QNX_PASSWORD" "$@"; }
                clt -syncLicenseKeys
                if [ -n "$QNX_LICENSE_KEY" ] && clt -addLicenseKey "$QNX_LICENSE_KEY"; then
                  echo "License key activated."
                else
                  echo "Activating the license deployed to your myQNX account instead."
                  clt -activateAll
                fi
                if [ -z "$(ls -A \(Shell.quote(Paths.licenseFile.deletingLastPathComponent().path)) 2>/dev/null)" ]; then
                  echo "No QNX license is deployed to this myQNX account yet."
                  echo "Open the myQNX License Manager (https://www.qnx.com/account/dashboard/), deploy your"
                  echo "QNX Everywhere license to yourself, wait until it shows as deployed, then press Activate again."
                  exit 3
                fi
                clt -listLicenseKeys
                """, envFile: envFile))
        }
    }

    /// Installs QNX SDP 8.0 with its Linux host tools into ~/qnx800, plus the QEMU target support.
    /// An SDP that is already there (QNX's own Mac guide puts one in ~/qnx800) is kept: only the
    /// missing QEMU packages are added to it.
    private func installSDP() async throws {
        let credentials = try requireCredentials()
        let fm = FileManager.default
        let hasSDP = fm.fileExists(atPath: Paths.sdp.appending(path: "qnxsdp-env.sh").path)
        let hasHostTools = fm.fileExists(atPath: Paths.sdp.appending(path: "host/linux/x86_64").path)
        let folderIsEmpty = ((try? fm.contentsOfDirectory(atPath: Paths.sdp.path)) ?? []).filter { !$0.hasPrefix(".") }.isEmpty
        if hasSDP && !hasHostTools {
            throw InstallError.needsManualStep("~/qnx800 holds an SDP without the Linux host tools. Add \"QNX SDP Host Tools (Linux 64-bit)\" to it with the QNX Software Center, or move it away so qMora can install a fresh one.")
        }
        if !hasSDP && !folderIsEmpty {
            throw InstallError.needsManualStep("~/qnx800 already exists but is not a QNX SDP. Move it away, then press Install again.")
        }
        try await prepareContainer()
        let sdp = Shell.quote(Paths.sdp.path)
        try await withCredentialsFile(credentials) { envFile in
            let clt = "./qnxsoftwarecenter_clt -myqnx.user \"$QNX_USER\" -myqnx.password \"$QNX_PASSWORD\""
            let folder = Shell.quote(Paths.softwareCenterCLI.deletingLastPathComponent().path)
            try await model.run(SDKContainer.exec("Downloading the QNX package catalog", container: try container(), script: """
                cd \(folder)
                \(clt) -mirror
                """, envFile: envFile))
            if hasSDP {
                model.append("Keeping the QNX SDP already in ~/qnx800.")
            } else {
                Paths.Installed.sdp.mark()
                try await model.run(SDKContainer.exec("Installing QNX SDP 8.0 (this takes a while)", container: try container(), script: """
                    cd \(folder)
                    \(clt) -cleanInstall -destination \(sdp) -installBaseline com.qnx.qnx800
                    """, envFile: envFile))
            }
            // The baseline lacks the virtio drivers a QEMU image needs to see its disk and network
            // (mkqnximage warns "Host file 'sbin/devb-virtio' missing"). The group package pulls in
            // devb, devc and startup support.
            try await model.run(SDKContainer.exec("Adding QEMU target support", container: try container(), script: """
                cd \(folder)
                for package in com.qnx.qnx800.target.qemuvirt com.qnx.qnx800.target.driver.virtio \
                               com.qnx.qnx800.target.net.devsvirtio com.qnx.qnx800.target.os_services.ham; do
                  \(clt) -destination \(sdp) -installPackage "$package"
                done
                ls \(sdp)/target/qnx/aarch64le/sbin/devb-virtio
                """, envFile: envFile))
        }
        try await model.run(SDKContainer.exec("Checking the QNX compiler", container: try container(), script: """
            source \(sdp)/qnxsdp-env.sh
            qcc -V 2>&1 | head -5
            """))
    }

    /// Builds a bootable QNX 8.0 image for QEMU on Apple Silicon with mkqnximage.
    private func buildTarget() async throws {
        try await prepareContainer()
        // qMora's own SSH key, baked into the image so the app can log in as root without a password.
        try Paths.ensure(Paths.ssh)
        if !FileManager.default.fileExists(atPath: Paths.sshKey.path) {
            try await model.run(Command("Creating qMora's SSH key", "/usr/bin/ssh-keygen",
                                        ["-q", "-t", "ed25519", "-N", "", "-C", "qmora", "-f", Paths.sshKey.path]))
        }
        let target = Shell.quote(Paths.defaultTarget.path)
        try await model.run(SDKContainer.exec("Building a QNX 8.0 image for QEMU (aarch64le)", container: try container(), script: """
            source \(Shell.quote(Paths.sdp.path))/qnxsdp-env.sh
            rm -rf \(target)
            mkdir -p \(target)
            cd \(target)
            mkqnximage --type=qemu --arch=aarch64le --hostname=default --ssh-ident=\(Shell.quote(Paths.sshKey.path + ".pub"))
            ls -la output
            """))
    }

    /// Builds QEMU 11.2 with qMora's patch (Patches/ in the app) into ~/.qmora/qemu-hvf, so
    /// targets can run with Apple's hardware acceleration. Running targets keep the QEMU they
    /// started with; the new one is used from the next start.
    private func buildAcceleratedQEMU() async throws {
        guard let brew = Paths.brew else { throw InstallError.missingTool("Homebrew") }
        guard let script = Bundle.main.url(forResource: "build-qemu", withExtension: "sh", subdirectory: "Patches") else {
            throw InstallError.needsManualStep("The QEMU patch is missing from this copy of qMora.")
        }
        let tools = await Shell.run("/usr/bin/xcode-select", ["-p"])
        guard tools.status == 0 else {
            throw InstallError.needsManualStep("Install Apple's command line tools first: run xcode-select --install in Terminal, then press Build again.")
        }
        // QEMU's own libraries come with Homebrew's qemu (an earlier step); these are build tools.
        try await model.run(Command("brew install ninja pkgconf python", brew, ["install", "ninja", "pkgconf", "python"],
                                    environment: ["NONINTERACTIVE": "1", "HOMEBREW_NO_ENV_HINTS": "1"]))
        let prefix = URL(fileURLWithPath: brew).deletingLastPathComponent().path
        let source = Paths.acceleratedQemuFile.deletingLastPathComponent().deletingLastPathComponent().appending(path: "src")
        // The build folder goes in every case: a half-cloned or half-patched tree must never be
        // built again (it would install a QEMU that hangs QNX under hvf).
        defer { try? FileManager.default.removeItem(at: source) }
        try await model.run(Command("Building QEMU with qMora's patch (about ten minutes)", "/bin/sh", [script.path, source.path],
                                    environment: ["PATH": "\(prefix):/usr/bin:/bin:/usr/sbin:/sbin", "PYTHON": "\(prefix)/python3"]))
        model.append("Removing the build folder")
    }

    // MARK: Reset

    func reset(_ scope: SetupModel.ResetScope) async throws {
        let running = await Shell.run("/usr/bin/pgrep", ["-f", "--", "-name qmora-"])
        if running.succeeded {
            throw InstallError.needsManualStep("Stop every running target first: their disks live in qMora's folder.")
        }
        if let container = Paths.container {
            try await model.run(Command("Removing the QNX build container", "/bin/sh", ["-c", """
                \(Shell.quote(container)) stop \(SDKContainer.name) >/dev/null 2>&1
                \(Shell.quote(container)) rm \(SDKContainer.name) >/dev/null 2>&1
                echo done
                """]), allowFailure: true)
        }
        // ~/qnx800 and ~/.qnx go only if qMora created them: they may hold the user's own SDP and licenses.
        var doomed: [URL] = []
        if Paths.Installed.sdp.isMarked { doomed.append(Paths.sdp) } else { model.append("Keeping ~/qnx800: qMora did not install it.") }
        if Paths.Installed.qnxDotDir.isMarked { doomed.append(Paths.qnxDotDir) } else { model.append("Keeping ~/.qnx: it was there before qMora.") }
        let installedQEMU = Paths.Installed.qemu.isMarked
        let installedContainer = Paths.Installed.container.isMarked
        if scope == .everything {
            doomed.append(Paths.support)
        } else {
            doomed += [Paths.downloads, Paths.softwareCenter, Paths.secrets, Paths.support.appending(path: "installed/sdp"),
                       Paths.support.appending(path: "installed/qnxDotDir")]
        }
        for url in doomed {
            model.append("Deleting \(url.path)")
            try? FileManager.default.removeItem(at: url)
        }
        guard scope == .everything else { return }
        if let brew = Paths.brew, Paths.qemu != nil, installedQEMU {
            try await model.run(Command("brew uninstall qemu", brew, ["uninstall", "qemu"]), allowFailure: true)
        }
        if let container = Paths.container, installedContainer {
            try await model.run(Command("Stopping container services", container, ["system", "stop"]), allowFailure: true)
            model.append("macOS will ask for your administrator password to remove Apple container.")
            try await model.run(Command("Uninstalling Apple container", "/usr/bin/osascript", [
                "-e", "do shell script \"/usr/local/bin/uninstall-container.sh -d\" with administrator privileges",
            ]), allowFailure: true)
        }
    }

    // MARK: Helpers

    private func container() throws -> String {
        guard let path = Paths.container else { throw InstallError.missingTool("Apple container") }
        return path
    }

    private func prepareContainer() async throws {
        for command in SDKContainer.prepareCommands(container: try container()) {
            try await model.run(command)
        }
    }

    private func requireCredentials() throws -> Credentials {
        guard let credentials = model.credentials, credentials.isComplete else {
            throw InstallError.needsManualStep("Enter your myQNX account and license key first.")
        }
        return credentials
    }

    /// Hands the credentials to the container through a short-lived 0600 file.
    private func withCredentialsFile(_ credentials: Credentials,
                                     _ body: (URL) async throws -> Void) async throws {
        let file = try credentials.writeEnvFile()
        defer { try? FileManager.default.removeItem(at: file) }
        try await body(file)
    }

    private func download(_ url: URL, with downloader: Downloader) async throws -> URL {
        let existing = Paths.downloads.appending(path: url.lastPathComponent)
        if FileManager.default.fileExists(atPath: existing.path) {
            model.append("Already downloaded: \(url.lastPathComponent)")
            return existing
        }
        model.append("Downloading \(url.lastPathComponent)")
        let generation = model.beginDownload()
        defer { model.endDownload() }
        let model = self.model
        let file = try await downloader.download(url, into: Paths.downloads) { fraction in
            Task { @MainActor in model.setDownloadProgress(fraction, generation: generation) }
        }
        model.append("Saved to \(file.path)")
        return file
    }

    private func appleScriptString(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
