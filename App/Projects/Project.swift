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

    // Imported samples (see Gallery.swift) carry their own recipe instead of following the
    // template layout. All are nil for projects made from templates.
    /// The catalog ID of the sample this project was imported from.
    var sample: String?
    /// Where it came from, for "View on GitLab/GitHub".
    var sourceURL: String?
    /// Shell commands that build it (default: `make`).
    var buildScript: String?
    /// Files to copy to the target, relative to the project folder (default: `binaries` in
    /// build/aarch64le).
    var uploads: [Sample.Recipe.File]?
    /// The script that runs it on the target, relative to the folder (default: run.sh).
    var runScriptPath: String?
    /// Runs in a Terminal window (for full-screen terminal programs) instead of the console.
    var runInTerminal: Bool?

    static let settingsName = "qmora.json"

    var folder: URL { Paths.projects.appending(path: id, directoryHint: .isDirectory) }
    var buildFolder: URL { folder.appending(path: "build/aarch64le", directoryHint: .isDirectory) }
    var runScript: URL { folder.appending(path: runScriptPath ?? "run.sh") }
    var isSample: Bool { sample != nil }
    /// Whether qMora knows how to run it (templates always; samples with a run recipe).
    var canRun: Bool { !isSample || FileManager.default.fileExists(atPath: runScript.path) }

    /// The files copied to the target, each with its name there.
    var uploadList: [(local: URL, remote: String)] {
        if let uploads {
            return uploads.map { (folder.appending(path: $0.path), $0.as ?? ($0.path as NSString).lastPathComponent) }
        }
        return binaries.map { (buildFolder.appending(path: $0), $0) }
    }
    var readme: URL { folder.appending(path: "README.md") }
    /// Where the programs go on the target, relative to root's home folder.
    /// Folder on the target. The id comes from the folder name, which Finder lets users change to
    /// anything: only safe characters reach the remote shell.
    var remoteFolder: String {
        let safe = String(id.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII || "._-".unicodeScalars.contains($0) ? Character($0) : "-" })
        return "qmora/\(safe.isEmpty || safe.hasPrefix(".") ? "project" + safe : safe)"
    }

    func save() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: folder.appending(path: Self.settingsName))
    }

    /// The files worth showing: sources first, then the build and run files.
    /// Listing walks the folder on disk, and views ask for it on every redraw (each keystroke in
    /// the editor), so the list is kept for a few seconds.
    var files: [URL] {
        FileListCache.shared.files(for: folder) { listFiles }
    }

    private var listFiles: [URL] {
        if isSample { return sampleFiles }
        let fm = FileManager.default
        let sources = ((try? fm.contentsOfDirectory(at: folder.appending(path: "src"), includingPropertiesForKeys: nil)) ?? [])
            .filter { ["c", "h", "cpp", "hpp"].contains($0.pathExtension) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let others = ["Makefile", "run.sh", "README.md"].map { folder.appending(path: $0) }
            .filter { fm.fileExists(atPath: $0.path) }
        return sources + others
    }

    /// A sample's layout is its own: list its source, build and doc files, shallow first.
    private var sampleFiles: [URL] {
        let fm = FileManager.default
        let wanted: Set<String> = ["c", "h", "cpp", "hpp", "cc", "py", "sh", "mk", "md", "json", "txt", "use"]
        let skipped: Set<String> = [".git", "build", "nto", "images", "readme-assets", "_archive", "node_modules"]
        var found: [URL] = []
        guard let walker = fm.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey],
                                         options: [.skipsHiddenFiles]) else { return [] }
        for case let url as URL in walker {
            if skipped.contains(url.lastPathComponent) || url.lastPathComponent.hasPrefix("nto-") {
                walker.skipDescendants(); continue
            }
            let name = url.lastPathComponent
            if name == Self.settingsName { continue }
            if wanted.contains(url.pathExtension.lowercased()) || name == "Makefile" || name == "makefile"
                || name == "CMakeLists.txt" {
                found.append(url)
            }
            if found.count >= 400 { break }
        }
        let run = runScript
        return found.sorted {
            let a = relativePath($0), b = relativePath($1)
            let depthA = a.split(separator: "/").count, depthB = b.split(separator: "/").count
            return depthA != depthB ? depthA < depthB : a.localizedStandardCompare(b) == .orderedAscending
        } + (fm.fileExists(atPath: run.path) && !found.contains(run) ? [run] : [])
    }

    /// A file's path inside the project, for display.
    func relativePath(_ url: URL) -> String {
        let base = folder.standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : url.lastPathComponent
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

/// The last listing of each project folder, reused for a few seconds.
final class FileListCache: @unchecked Sendable {
    static let shared = FileListCache()
    private let lock = NSLock()
    private var entries: [String: (time: Date, files: [URL])] = [:]
    private let lifetime: TimeInterval = 3

    func files(for folder: URL, list: () -> [URL]) -> [URL] {
        let key = folder.path
        if let entry = lock.withLock({ entries[key] }), Date().timeIntervalSince(entry.time) < lifetime {
            return entry.files
        }
        let files = list()
        lock.withLock { entries[key] = (Date(), files) }
        return files
    }

    /// After qMora adds or removes files (a new project, an import).
    func invalidate() { lock.withLock { entries.removeAll() } }
}
