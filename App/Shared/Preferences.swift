import AppKit
import SwiftUI

/// qMora → Settings… (⌘,).
enum Preferences {
    static let appearanceKey = "appearance"
    static let editorFontSizeKey = "editorFontSize"
    static let shareWithIPhoneKey = "shareWithIPhone" // read by TargetConfig.sharesWithPhone

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark, qmora
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: "Match System"
            case .light: "Light"
            case .dark: "Dark"
            case .qmora: "qMora"
            }
        }
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: nil
            case .light, .qmora: NSAppearance(named: .aqua)
            case .dark: NSAppearance(named: .darkAqua)
            }
        }
    }

    /// Applies the saved appearance to the whole app, AppKit views (the code editor) included.
    @MainActor static func applyAppearance() {
        let saved = Appearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .system
        NSApp.appearance = saved.nsAppearance
    }
}

struct PreferencesView: View {
    var body: some View {
        TabView {
            Tab("Appearance", systemImage: "paintpalette") { AppearancePane() }
            Tab("Editor", systemImage: "chevron.left.forwardslash.chevron.right") { EditorPane() }
            Tab("iPhone", systemImage: "iphone") { PhonePane() }
            Tab("Storage", systemImage: "internaldrive") { StoragePane() }
        }
        .frame(width: 620)
        .focusEffectDisabled()
    }
}

// MARK: - Appearance

private struct AppearancePane: View {
    @AppStorage(Preferences.appearanceKey) private var appearance = Preferences.Appearance.system

    var body: some View {
        // Not a Form: on macOS a click in a Form row can fire every button in that row.
        VStack(alignment: .leading, spacing: 10) {
            Text("Theme").font(.headline)
            HStack(alignment: .top, spacing: 14) {
                ForEach(Preferences.Appearance.allCases) { option in
                    let selected = appearance == option
                    VStack(spacing: 8) {
                        ThemeThumbnail(theme: option)
                            .frame(width: 118, height: 78)
                            .overlay(RoundedRectangle(cornerRadius: 9)
                                .strokeBorder(selected ? Color.qAccent : Color.primary.opacity(0.12),
                                              lineWidth: selected ? 3 : 1))
                        Text(option.title)
                            .font(.callout.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? .primary : .secondary)
                    }
                    .contentShape(.rect)
                    .onTapGesture {
                        appearance = option
                        Preferences.applyAppearance()
                    }
                    .accessibilityAddTraits(.isButton)
                    .accessibilityLabel(option.title)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(.quinary.opacity(0.5), in: .rect(cornerRadius: 12))
            Text(footer).font(.callout).foregroundStyle(.secondary)
        }
        .padding(24)
    }

    private var footer: String {
        switch appearance {
        case .system: "Follows macOS: light by day, dark at night if your Mac does."
        case .light: "Always light."
        case .dark: "Always dark. Easier on the eyes in a dim lab."
        case .qmora: "Light, with the purple of qMora's logo on the selection, buttons and links."
        }
    }
}

/// A tiny window in a theme's colours: sidebar with a selected row, a page with a card.
private struct ThemeThumbnail: View {
    let theme: Preferences.Appearance

    var body: some View {
        switch theme {
        case .system:
            ZStack {
                window(dark: false, accent: .accentColor)
                window(dark: true, accent: .accentColor)
                    .mask(Path { path in
                        path.addLines([CGPoint(x: 70, y: 0), CGPoint(x: 118, y: 0), CGPoint(x: 118, y: 78), CGPoint(x: 48, y: 78)])
                    })
            }
            .clipShape(.rect(cornerRadius: 9))
        case .light: window(dark: false, accent: .accentColor).clipShape(.rect(cornerRadius: 9))
        case .dark: window(dark: true, accent: .accentColor).clipShape(.rect(cornerRadius: 9))
        case .qmora: window(dark: false, accent: Palette.brand.color, brand: true).clipShape(.rect(cornerRadius: 9))
        }
    }

    private func window(dark: Bool, accent: Color, brand: Bool = false) -> some View {
        let page = dark ? Color(white: 0.13) : (brand ? Color.qmoraPage : Color(white: 0.97))
        let side = dark ? Color(white: 0.19) : Color(white: 0.90)
        let card = dark ? Color(white: 0.2) : .white
        let line = dark ? Color(white: 0.4) : Color(white: 0.75)
        return HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 3) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { Circle().fill($0.opacity(0.8)).frame(width: 4, height: 4) }
                }
                .padding(.bottom, 3)
                RoundedRectangle(cornerRadius: 2).fill(brand ? accent.opacity(0.25) : (dark ? Color(white: 0.3) : Color(white: 0.8)))
                    .frame(height: 7)
                ForEach(0..<4, id: \.self) { _ in RoundedRectangle(cornerRadius: 1).fill(line.opacity(0.6)).frame(width: 22, height: 3) }
                Spacer(minLength: 0)
            }
            .padding(6)
            .frame(width: 38)
            .frame(maxHeight: .infinity)
            .background(side)
            VStack(alignment: .leading, spacing: 5) {
                RoundedRectangle(cornerRadius: 3).fill(card)
                    .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(brand ? accent.opacity(0.5) : line.opacity(0.4), lineWidth: 0.75))
                    .frame(height: 10)
                HStack(spacing: 4) {
                    ForEach(0..<2, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 3).fill(card)
                            .overlay(alignment: .topLeading) {
                                RoundedRectangle(cornerRadius: 1.5).fill(accent.opacity(brand ? 0.35 : 0.5)).frame(width: 7, height: 7).padding(3)
                            }
                    }
                }
                .frame(height: 24)
                RoundedRectangle(cornerRadius: 2).fill(accent).frame(width: 18, height: 6)
                Spacer(minLength: 0)
            }
            .padding(7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(page)
        }
    }
}

// MARK: - Editor

private struct EditorPane: View {
    @AppStorage(Preferences.editorFontSizeKey) private var fontSize = 13.0

    var body: some View {
        Form {
            Section("Font size") {
                HStack(spacing: 12) {
                    Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary)
                    Slider(value: $fontSize, in: 10...24, step: 1)
                    Image(systemName: "textformat.size.larger").foregroundStyle(.secondary)
                    Text("\(Int(fontSize)) pt")
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                preview
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A few lines of QNX code in the editor's own colours and the chosen size.
    private var preview: some View {
        let size = CGFloat(fontSize)
        let lines: [[(String, Color)]] = [
            [("int ", .pink), ("rcvid", .primary), (" = ", .primary), ("MsgReceive", .teal), ("(chid, &msg, ", .primary), ("sizeof", .pink), (" msg, NULL);", .primary)],
            [("if ", .pink), ("(rcvid == ", .primary), ("0", .orange), (") {  ", .primary), ("/* a pulse */", .secondary)],
            [("    ", .primary), ("continue", .pink), (";", .primary)],
            [("}", .primary)],
            [("MsgReply", .teal), ("(rcvid, ", .primary), ("EOK", .indigo), (", &reply, ", .primary), ("sizeof", .pink), (" reply);", .primary)],
        ]
        return VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, parts in
                HStack(spacing: 10) {
                    Text("\(31 + index)").foregroundStyle(.tertiary).frame(width: size * 1.6, alignment: .trailing)
                    Text(parts.reduce(into: AttributedString()) { line, part in
                        var piece = AttributedString(part.0)
                        piece.foregroundColor = part.1
                        line += piece
                    })
                }
            }
        }
        .font(.system(size: size, design: .monospaced))
        .lineLimit(1)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor), in: .rect(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.primary.opacity(0.08)))
        .clipped()
    }
}

// MARK: - iPhone

private struct PhonePane: View {
    @AppStorage(Preferences.shareWithIPhoneKey) private var shareWithIPhone = false

    var body: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    IconTile(symbol: "iphone", tint: Palette.blue, size: 40)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("qMora for iPhone").font(.headline)
                        Text("Watch your targets' CPU load, threads and Lab experiments from your phone. Read-only.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                Toggle("Let qMora for iPhone see running targets", isOn: $shareWithIPhone)
            } footer: {
                Text("Running targets start a small read-only status server (no password) and appear on your Wi-Fi: use it on networks you trust. Off, they are reachable from this Mac only. Takes effect the next time a target starts.")
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Storage

private struct StoragePane: View {
    @State private var sizes: [String: String] = [:]

    private var places: [(title: String, detail: String, symbol: String, url: URL)] {
        [("qMora's data", "Targets, tools, the docs index, traces and caches", "shippingbox", Paths.support),
         ("QNX SDP 8.0", "Compilers, headers, libraries and documentation", "cpu", Paths.sdp)]
    }

    var body: some View {
        Form {
            Section("On this Mac") {
                ForEach(places, id: \.title) { place in
                    HStack(spacing: 12) {
                        Image(systemName: place.symbol).font(.title3).foregroundStyle(.secondary).frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(place.title).font(.headline)
                                Text(verbatim: place.url.path.replacingOccurrences(of: Paths.home.path, with: "~"))
                                    .font(.caption.monospaced()).foregroundStyle(.tertiary)
                            }
                            Text(place.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(sizes[place.title] ?? "…").monospacedDigit().foregroundStyle(.secondary)
                        Button("Show in Finder") { NSWorkspace.shared.open(place.url) }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            for place in places {
                let result = await Shell.run("/usr/bin/du", ["-sk", place.url.path])
                if let kb = Double(result.output.split(separator: "\t").first ?? "") {
                    sizes[place.title] = ByteCountFormatter.string(fromByteCount: Int64(kb * 1024), countStyle: .file)
                }
            }
        }
    }
}
