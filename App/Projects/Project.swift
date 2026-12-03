import AppKit
import Foundation

/// A starting point for a project, shipped in the app bundle under Templates/<id>.
struct ProjectTemplate: Decodable, Identifiable, Hashable {
    let id: String
    let title: String
    let summary: String
    let concept: String
    let symbol: String
    let binaries: [String]

    var folder: URL { Self.root.appending(path: id, directoryHint: .isDirectory) }

    static let root = Bundle.main.resourceURL!.appending(path: "Templates", directoryHint: .isDirectory)
    static let order = ["hello-qnx", "message-passing", "resource-manager"]

    static func all() -> [ProjectTemplate] {
        order.compactMap { id in
            let file = root.appending(path: "\(id)/template.json")
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode(ProjectTemplate.self, from: data)
        }
    }
}

/// A project: a folder in ~/Developer/qMora with C sources, a Makefile, run.sh and qmora.json.
/// The folder is the user's: it builds with plain `make` and works without qMora.
struct Project: Codable, Identifiable, Hashable {
    /// The folder name.
    var id: String
    var name: String
    var template: String
    /// Programs `make` produces in build/aarch64le, copied to the target before run.sh runs.
    var binaries: [String]
    var targetID: String?

    static let settingsName = "qmora.json"

    var folder: URL { Paths.projects.appending(path: id, directoryHint: .isDirectory) }
    var buildFolder: URL { folder.appending(path: "build/aarch64le", directoryHint: .isDirectory) }
    var runScript: URL { folder.appending(path: "run.sh") }
    var readme: URL { folder.appending(path: "README.md") }
    /// Where the programs go on the target, relative to root's home folder.
    var remoteFolder: String { "qmora/\(id)" }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: folder.appending(path: Self.settingsName))
    }

    /// The files worth showing: sources first, then the build and run files.
    var files: [URL] {
        let fm = FileManager.default
        let sources = ((try? fm.contentsOfDirectory(at: folder.appending(path: "src"), includingPropertiesForKeys: nil)) ?? [])
            .filter { ["c", "h", "cpp", "hpp"].contains($0.pathExtension) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let others = ["Makefile", "run.sh", "README.md"].map { folder.appending(path: $0) }
            .filter { fm.fileExists(atPath: $0.path) }
        return sources + others
    }
}

/// Editors that can open a project folder, if installed.
struct ExternalEditor: Identifiable {
    let name: String
    let url: URL
    var id: String { url.path }

    private static let known = [
        ("Visual Studio Code", "com.microsoft.VSCode"),
        ("Cursor", "com.todesktop.230313mzl4w4u92"),
        ("Zed", "dev.zed.Zed"),
        ("Xcode", "com.apple.dt.Xcode"),
        ("Sublime Text", "com.sublimetext.4"),
        ("Nova", "com.panic.Nova"),
        ("BBEdit", "com.barebones.bbedit"),
    ]

    static let installed: [ExternalEditor] = known.compactMap { name, bundleID in
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { ExternalEditor(name: name, url: $0) }
    }
}
