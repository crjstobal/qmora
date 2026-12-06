import SwiftUI

/// qMora's look: one accent colour per section, a soft glow of it at the top of each page, a
/// page header with the section's icon on a coloured tile, and raised cards for content.
enum Palette {
    /// The logo's purple and leaf green, for the qMora theme.
    static let brand = Tint(0.357, 0.165, 0.549)
    static let leaf = Tint(0.31, 0.65, 0.33)

    static let blue = Tint(0.38, 0.58, 0.90)
    static let indigo = Tint(0.48, 0.50, 0.88)
    static let teal = Tint(0.30, 0.66, 0.68)
    static let coral = Tint(0.88, 0.48, 0.44)
    static let mint = Tint(0.40, 0.72, 0.52)
    static let violet = Tint(0.62, 0.50, 0.88)
    static let amber = Tint(0.88, 0.66, 0.34)
    static let orchid = Tint(0.78, 0.48, 0.74)
    static let slate = Tint(0.54, 0.60, 0.68)
}

/// A colour that can be shifted in hue and brightness, for gradients.
struct Tint: Hashable, Sendable {
    let r: Double, g: Double, b: Double
    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }

    var color: Color { Color(.sRGB, red: r, green: g, blue: b) }

    func shifted(hue dh: Double = 0, sat ds: Double = 0, bright db: Double = 0) -> Color {
        let ns = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &v, alpha: nil)
        var nh = (h + dh).truncatingRemainder(dividingBy: 1)
        if nh < 0 { nh += 1 }
        return Color(hue: nh, saturation: min(max(s + ds, 0), 1), brightness: min(max(v + db, 0), 1))
    }

    var gradient: LinearGradient {
        LinearGradient(colors: [shifted(bright: 0.10), shifted(hue: 0.04, bright: -0.12)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

extension EnvironmentValues {
    /// The qMora theme: white surfaces, the logo's purple.
    @Entry var qmoraTheme = false
}

extension Color {
    /// The accent: the logo's purple in the qMora theme, the system accent otherwise.
    static var qAccent: Color {
        UserDefaults.standard.string(forKey: Preferences.appearanceKey) == Preferences.Appearance.qmora.rawValue
            ? Palette.brand.color : .accentColor
    }

    /// The qMora theme's page background: white with a breath of lavender.
    static let qmoraPage = Color(.sRGB, red: 0.975, green: 0.975, blue: 0.98)
    /// The qMora theme's sidebar: a deeper lavender.
    static let qmoraSidebar = Color(.sRGB, red: 0.945, green: 0.925, blue: 0.972)
}

/// The page background: the window colour with a faint glow of the section's colour at the top.
struct Backdrop: View {
    let tint: Tint
    @Environment(\.colorScheme) private var scheme
    @Environment(\.qmoraTheme) private var qmora

    var body: some View {
        if qmora {
            Color.qmoraPage.ignoresSafeArea()
        } else {
            plain
        }
    }

    private var plain: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [tint.color.opacity(scheme == .dark ? 0.06 : 0.04), .clear],
                           center: UnitPoint(x: 0.22, y: -0.18), startRadius: 0, endRadius: 700)
        }
        .ignoresSafeArea()
    }
}

extension View {
    /// The section's glow behind the page.
    func backdrop(_ tint: Tint) -> some View {
        background(Backdrop(tint: tint))
    }

    /// The card surface without padding, for views that set their own.
    func surface(_ radius: CGFloat = 12) -> some View {
        modifier(Surface(radius: radius))
    }

    /// A raised card in the content layer.
    func card(padding: CGFloat = 16, radius: CGFloat = 14) -> some View {
        self.padding(padding).modifier(Surface(radius: radius))
    }
}

private struct Surface: ViewModifier {
    let radius: CGFloat
    @Environment(\.qmoraTheme) private var qmora

    func body(content: Content) -> some View {
        content
            .background(qmora ? Color.white : Color.cardSurface, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius)
                .strokeBorder(Color.primary.opacity(qmora ? 0.09 : 0.07)))
            .shadow(color: qmora ? .black.opacity(0.04) : .clear, radius: 4, y: 1)
    }
}

extension ShapeStyle where Self == Color {
    /// Surface for cards: a step up from the window background, in both appearances.
    static var cardSurface: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? NSColor(white: 1, alpha: 0.055)
                : NSColor(white: 1, alpha: 0.85)
        })
    }
}

/// The section's icon on a quiet tile: a wash of the section's colour, the symbol in that colour.
struct IconTile: View {
    let symbol: String
    let tint: Tint
    var size: CGFloat = 52
    @Environment(\.qmoraTheme) private var qmora

    var body: some View {
        let tint = qmora ? Palette.brand : tint
        return ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(tint.color.opacity(0.14))
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .strokeBorder(tint.color.opacity(0.28), lineWidth: 0.75)
            Image(systemName: symbol)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(tint.color)
        }
        .frame(width: size, height: size)
    }
}

/// The top of a page: icon tile, title, one line saying what the page is for, and a (?) help
/// button. `accessory` goes on the right (a status, a button).
struct PageHeader<Accessory: View>: View {
    let title: String
    let symbol: String
    let tint: Tint
    var subtitle: String?
    var help: HelpTopic?
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            IconTile(symbol: symbol, tint: tint)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(title)
                        .font(.system(size: 24, weight: .semibold))
                        .lineLimit(1)
                    if let help { HelpButton(help).font(.title3) }
                }
                if let subtitle {
                    Text(subtitle)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
    }
}

extension PageHeader where Accessory == EmptyView {
    init(title: String, symbol: String, tint: Tint, subtitle: String? = nil, help: HelpTopic? = nil) {
        self.init(title: title, symbol: symbol, tint: tint, subtitle: subtitle, help: help) { EmptyView() }
    }
}

/// A heading inside a page, with an optional count and (?) button.
struct SectionHeading<Trailing: View>: View {
    let title: String
    var symbol: String?
    var count: Int?
    var help: HelpTopic?
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).foregroundStyle(.secondary) }
            Text(title).font(.title3.weight(.semibold))
            if let count {
                Text("\(count)")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(.quaternary.opacity(0.6), in: .capsule)
            }
            if let help { HelpButton(help) }
            Spacer(minLength: 0)
            trailing
        }
    }
}

extension SectionHeading where Trailing == EmptyView {
    init(title: String, symbol: String? = nil, count: Int? = nil, help: HelpTopic? = nil) {
        self.init(title: title, symbol: symbol, count: count, help: help) { EmptyView() }
    }
}

/// A small figure with its label: "2 targets", "5,119 pages".
struct StatPill: View {
    let symbol: String
    let value: String
    let label: String
    var tint: Color = .secondary

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(value).fontWeight(.semibold).monospacedDigit()
            Text(label).foregroundStyle(.secondary)
        }
        .font(.callout)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.cardSurface, in: .capsule)
        .overlay(Capsule().strokeBorder(.primary.opacity(0.07)))
    }
}

/// The width and padding of a scrolling page.
extension View {
    func pageLayout(maxWidth: CGFloat = 1080) -> some View {
        frame(maxWidth: maxWidth, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 18)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity)
    }
}

/// Applies the theme chosen in Settings: the qMora theme sets the purple accent and tells the
/// views (backdrops, cards, tiles) to use its colours.
struct ThemeModifier: ViewModifier {
    @AppStorage(Preferences.appearanceKey) private var appearance = Preferences.Appearance.system

    func body(content: Content) -> some View {
        let qmora = appearance == .qmora
        content
            .environment(\.qmoraTheme, qmora)
            // qMora is an English app: numbers read 3,276 ms and 0.5%, whatever the Mac's region.
            .environment(\.locale, .qmora)
            .tint(qmora ? Palette.brand.color : nil)
    }
}

extension Locale {
    /// The one locale qMora formats numbers with, so a Spanish Mac doesn't show "3.276 ms" for 3.3 s.
    static let qmora = Locale(identifier: "en_US")
}

extension View {
    func qmoraThemed() -> some View { modifier(ThemeModifier()) }
}

/// A very light response under the pointer, for cards that open something.
private struct HoverHighlight: ViewModifier {
    let radius: CGFloat
    @State private var hovering = false
    @Environment(\.qmoraTheme) private var qmora

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .fill(Color.primary.opacity(hovering ? 0.025 : 0))
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: radius)
                    .strokeBorder((qmora ? Palette.brand.color : Color.primary).opacity(hovering ? 0.22 : 0), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.12), value: hovering)
            .onHover { hovering = $0 }
    }
}

extension View {
    func hoverHighlight(radius: CGFloat = 14) -> some View { modifier(HoverHighlight(radius: radius)) }
}
