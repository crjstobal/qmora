import SwiftUI

/// The QNX calls in the open file, grouped, each with what it does. Shown on the right of the
/// editor in Projects.
struct QNXInspector: View {
    let uses: [QNXUse]
    let onJump: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("QNX in this file").font(.headline)
                HelpButton(.qnxAPIs)
            }
            .padding(12)
            if uses.isEmpty {
                Text("No QNX-specific calls here. Everything in this file is plain C or POSIX, the same as on Linux.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                Spacer()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(groups, id: \.0) { area, items in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(area.uppercased())
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(items) { use in
                                    Button { onJump(use.firstLine) } label: { row(use) }
                                        .buttonStyle(.plain)
                                        .help("Go to line \(use.firstLine)")
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
                .scrollIndicators(.never)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var groups: [(String, [QNXUse])] {
        var order: [String] = []
        var map: [String: [QNXUse]] = [:]
        for use in uses {
            let key = use.api.area.rawValue
            if map[key] == nil { order.append(key) }
            map[key, default: []].append(use)
        }
        return order.map { ($0, map[$0] ?? []) }
    }

    private func row(_ use: QNXUse) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text(use.api.name)
                    .font(.callout.monospaced().weight(.semibold))
                    .foregroundStyle(.teal)
                Spacer()
                Text(use.count > 1 ? "line \(use.firstLine) · ×\(use.count)" : "line \(use.firstLine)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.tertiary)
            }
            Text(use.api.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text("<\(use.api.header)>")
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
    }
}

/// A project's files as folders and files, for the navigator.
struct FileNode: Identifiable {
    let id: String          // the path relative to the project
    let name: String
    let url: URL?           // nil for folders
    var children: [FileNode]?

    static func tree(_ files: [URL], in project: Project) -> [FileNode] {
        final class Folder {
            var folders: [String: Folder] = [:]
            var files: [(String, URL)] = []
        }
        let root = Folder()
        for url in files {
            let parts = project.relativePath(url).split(separator: "/").map(String.init)
            var folder = root
            for part in parts.dropLast() {
                if folder.folders[part] == nil { folder.folders[part] = Folder() }
                folder = folder.folders[part]!
            }
            folder.files.append((parts.last ?? url.lastPathComponent, url))
        }
        func nodes(_ folder: Folder, prefix: String) -> [FileNode] {
            let folders = folder.folders.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { name in
                FileNode(id: prefix + name + "/", name: name, url: nil, children: nodes(folder.folders[name]!, prefix: prefix + name + "/"))
            }
            let leaves = folder.files.sorted { $0.0.localizedStandardCompare($1.0) == .orderedAscending }.map {
                FileNode(id: prefix + $0.0, name: $0.0, url: $0.1, children: nil)
            }
            return folders + leaves
        }
        return nodes(root, prefix: "")
    }

    static func symbol(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "c", "cpp", "cc": "c.square"
        case "h", "hpp": "h.square"
        case "sh": "terminal"
        case "md": "doc.richtext"
        case "mk": "hammer"
        default: url.lastPathComponent == "Makefile" ? "hammer" : "doc.text"
        }
    }

    /// Source files get the QNX inspector.
    static func isSource(_ url: URL) -> Bool {
        ["c", "h", "cpp", "hpp", "cc", "cxx"].contains(url.pathExtension.lowercased())
    }
}
