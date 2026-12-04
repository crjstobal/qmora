import Foundation

/// One requirement for developing for QNX 8.0 on this Mac, in install order.
struct Requirement: Identifiable, Sendable {
    enum Status: Sendable, Equatable {
        case checking
        case ready(String)
        case missing(String)
    }

    enum Kind: String, CaseIterable, Sendable {
        case mac, homebrew, containerRuntime, qemu, license, sdp, target, acceleration

        /// Optional steps improve the setup but nothing depends on them: they do not count
        /// towards "everything is ready" and Install All leaves them alone.
        var isOptional: Bool { self == .acceleration }
        static var required: [Kind] { allCases.filter { !$0.isOptional } }
    }

    let kind: Kind
    var status: Status = .checking
    var id: Kind { kind }

    var isReady: Bool { if case .ready = status { true } else { false } }

    var title: String {
        switch kind {
        case .mac: "Apple Silicon Mac"
        case .homebrew: "Homebrew"
        case .containerRuntime: "Linux container runtime"
        case .qemu: "QEMU emulator"
        case .license: "QNX license"
        case .sdp: "QNX SDP 8.0"
        case .target: "QNX 8.0 target image"
        case .acceleration: "Hardware acceleration"
        }
    }

    /// Why the step exists, in one line, for people new to QNX.
    var purpose: String {
        switch kind {
        case .mac: "qMora and its QEMU targets are built for Apple Silicon."
        case .homebrew: "Installs QEMU."
        case .containerRuntime: "Apple's container tool and Rosetta. QNX build tools only exist for x86_64 Linux; they run in a lightweight Linux container."
        case .qemu: "Runs QNX 8.0 on this Mac, no hardware needed."
        case .license: "Downloads the QNX Software Center and activates your free QNX Everywhere license."
        case .sdp: "Compilers, headers and libraries to build for QNX (several GB)."
        case .target: "A bootable QNX 8.0 system image for QEMU."
        case .acceleration: "Builds QEMU 11.2 with qMora's patch so targets run on the Mac's processor instead of being emulated: faster, with real-time numbers close to hardware. About ten minutes."
        }
    }

    /// Label of the button that fixes a missing requirement; nil when the app can't fix it.
    var actionTitle: String? {
        switch kind {
        case .mac: nil
        case .homebrew: "Get Homebrew"
        case .license: "Activate"
        case .target, .acceleration: "Build"
        default: "Install"
        }
    }

    var needsCredentials: Bool { kind == .license || kind == .sdp }

    /// Detects whether the requirement is met. Never changes anything.
    static func check(_ kind: Kind) async -> Status {
        let fm = FileManager.default
        switch kind {
        case .mac:
            #if arch(arm64)
            let version = ProcessInfo.processInfo.operatingSystemVersion
            return version.majorVersion >= 26
                ? .ready("macOS \(version.majorVersion).\(version.minorVersion), Apple Silicon")
                : .missing("macOS 26 or later is required")
            #else
            return .missing("Intel Macs are not supported yet")
            #endif

        case .homebrew:
            guard let brew = Paths.brew else { return .missing("Not installed") }
            let result = await Shell.run(brew, ["--version"])
            return .ready(result.output.split(separator: "\n").first.map(String.init) ?? brew)

        case .containerRuntime:
            guard let container = Paths.container else { return .missing("Not installed") }
            guard Paths.hasRosetta else { return .missing("Rosetta is not installed (the Linux container needs it)") }
            let result = await Shell.run(container, ["--version"])
            return .ready(result.output.trimmingCharacters(in: .whitespacesAndNewlines))

        case .qemu:
            guard let qemu = Paths.qemu else { return .missing("Not installed") }
            let result = await Shell.run(qemu, ["--version"])
            return .ready(result.output.split(separator: "\n").first.map(String.init) ?? qemu)

        case .license:
            guard fm.fileExists(atPath: Paths.softwareCenterCLI.path) else {
                return .missing("QNX Software Center not installed")
            }
            return fm.fileExists(atPath: Paths.licenseFile.path)
                ? .ready("Activated in ~/.qnx") : .missing("Not activated on this Mac")

        case .sdp:
            let env = Paths.sdp.appending(path: "qnxsdp-env.sh")
            let linuxHost = Paths.sdp.appending(path: "host/linux/x86_64")
            guard fm.fileExists(atPath: env.path) else { return .missing("Not installed") }
            guard fm.fileExists(atPath: linuxHost.path) else { return .missing("Host tools missing in ~/qnx800") }
            let virtio = Paths.sdp.appending(path: "target/qnx/aarch64le/sbin/devb-virtio")
            return fm.fileExists(atPath: virtio.path)
                ? .ready("~/qnx800 with Linux host tools") : .missing("QEMU drivers missing in ~/qnx800")

        case .target:
            let output = Paths.defaultTarget.appending(path: "output")
            let files = (try? fm.contentsOfDirectory(atPath: output.path)) ?? []
            return files.isEmpty ? .missing("No target yet") : .ready("Default target (aarch64le)")

        case .acceleration:
            guard let qemu = Paths.acceleratedQemu else { return .missing("Not built: targets run emulated") }
            let result = await Shell.run(qemu, ["--version"])
            let version = result.output.split(separator: "\n").first.map(String.init) ?? qemu
            return .ready(Paths.usesHardwareAcceleration ? "\(version), patched for QNX" : "\(version), turned off in defaults")
        }
    }
}
