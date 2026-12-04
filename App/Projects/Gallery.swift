import Foundation

/// The catalog of official QNX samples (Gallery/catalog.json in the app). It holds only
/// metadata and qMora's own build recipes: each sample is downloaded from its official
/// repository when imported.
struct SampleCatalog: Decodable {
    let version: Int
    let updated: String
    let samples: [Sample]

    static func load() -> SampleCatalog? {
        guard let url = Bundle.main.url(forResource: "catalog", withExtension: "json", subdirectory: "Gallery"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SampleCatalog.self, from: data)
    }

    static let categoryOrder = ["Start here", "System & IPC", "AI & Cloud", "Graphics & Display",
                                "Camera & Vision", "Drivers", "Robotics & ROS 2", "Raspberry Pi Hardware",
                                "Tools & Agents"]
}

struct Sample: Decodable, Identifiable, Hashable {
    struct Source: Decodable, Hashable {
        let host: String   // "gitlab" or "github"
        let repo: String   // e.g. "qnx/projects/mandelbrot"
        let branch: String
        /// The commit qMora's recipe was written and tested against: imports use it, so a
        /// change upstream cannot break a sample's build paths.
        let commit: String?
    }

    struct Recipe: Decodable, Hashable {
        struct File: Codable, Hashable {
            let path: String
            /// Name on the target, when it must differ (a shared library's soname).
            let `as`: String?
        }
        let build: String
        let files: [File]?
        let run: String?
        let terminal: Bool?
    }

    /// How far qMora takes the sample by itself.
    enum Status: String, Decodable {
        /// Builds and runs on the emulated target with one click.
        case runs
        /// Builds here; running needs the hardware or service it is made for.
        case builds
        /// Imported as is: its README explains the setup.
        case guide

        var title: String {
            switch self {
            case .runs: "Runs here"
            case .builds: "Builds here"
            case .guide: "Follow the guide"
            }
        }

        var symbol: String {
            switch self {
            case .runs: "play.circle.fill"
            case .builds: "hammer.circle.fill"
            case .guide: "book.circle.fill"
            }
        }
    }

    /// What a sample needs besides qMora's emulated target.
    enum Need: String, Decodable, CaseIterable {
        case raspberryPi, camera, display, gpu, usb, sensors, canBus, ros2, accelerator
        case internet, apiKey, account, extraPackages

        var title: String {
            switch self {
            case .raspberryPi: "Raspberry Pi"
            case .camera: "Camera"
            case .display: "Display"
            case .gpu: "GPU"
            case .usb: "USB device"
            case .sensors: "Sensors / GPIO"
            case .canBus: "CAN bus"
            case .ros2: "ROS 2"
            case .accelerator: "AI accelerator"
            case .internet: "Internet"
            case .apiKey: "API key"
            case .account: "Cloud account"
            case .extraPackages: "Extra SDP packages"
            }
        }

        var symbol: String {
            switch self {
            case .raspberryPi: "cpu"
            case .camera: "camera"
            case .display: "display"
            case .gpu: "cube.transparent"
            case .usb: "cable.connector"
            case .sensors: "sensor"
            case .canBus: "point.3.connected.trianglepath.dotted"
            case .ros2: "gearshape.2"
            case .accelerator: "bolt"
            case .internet: "network"
            case .apiKey: "key"
            case .account: "person.crop.circle"
            case .extraPackages: "shippingbox"
            }
        }
    }

    let id: String
    let title: String
    let summary: String
    let category: String
    let source: Source
    let languages: [String]
    let needs: [Need]
    let status: Status
    let recipe: Recipe?
    let note: String?

    var pageURL: URL {
        URL(string: source.host == "github" ? "https://github.com/\(source.repo)" : "https://gitlab.com/\(source.repo)")!
    }

    /// A tarball of the pinned commit (or the branch), from the host's plain download endpoint
    /// (no API, no rate limit).
    var archiveURL: URL {
        let name = source.repo.split(separator: "/").last.map(String.init) ?? id
        let ref = source.commit ?? source.branch
        if source.host == "github" {
            return URL(string: "https://codeload.github.com/\(source.repo)/tar.gz/\(source.commit ?? "refs/heads/\(source.branch)")")!
        }
        return URL(string: "https://gitlab.com/\(source.repo)/-/archive/\(ref)/\(name)-\(ref).tar.gz")!
    }

    var hostName: String { source.host == "github" ? "GitHub" : "GitLab" }
}
