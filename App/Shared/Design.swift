import SwiftUI

/// qMora's look: one accent colour per section, a soft glow of it at the top of each page, a
/// page header with the section's icon on a coloured tile, and raised cards for content.
enum Palette {
    static let blue = Tint(0.25, 0.56, 0.98)
    static let indigo = Tint(0.38, 0.42, 0.96)
    static let teal = Tint(0.16, 0.70, 0.70)
    static let coral = Tint(0.98, 0.40, 0.38)
    static let mint = Tint(0.30, 0.78, 0.48)
    static let violet = Tint(0.60, 0.40, 0.95)
    static let amber = Tint(0.98, 0.66, 0.22)
    static let orchid = Tint(0.88, 0.38, 0.78)
    static let slate = Tint(0.50, 0.58, 0.68)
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

/// The page background: the window colour with a faint glow of the section's colour at the top.
struct Backdrop: View {
    let tint: Tint
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            RadialGradient(colors: [tint.color.opacity(scheme == .dark ? 0.20 : 0.13), .clear],
                           center: UnitPoint(x: 0.22, y: -0.18), startRadius: 0, endRadius: 760)
            RadialGradient(colors: [tint.shifted(hue: 0.08).opacity(scheme == .dark ? 0.10 : 0.07), .clear],
                           center: UnitPoint(x: 0.96, y: -0.02), startRadius: 0, endRadius: 540)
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
        background(.cardSurface, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.07)))
    }

    /// A raised card in the content layer.
    func card(padding: CGFloat = 16, radius: CGFloat = 14) -> some View {
        self.padding(padding)
            .background(.cardSurface, in: .rect(cornerRadius: radius))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(.primary.opacity(0.07)))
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

/// The section's icon on a coloured, softly lit tile.
struct IconTile: View {
    let symbol: String
    let tint: Tint
    var size: CGFloat = 52

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(tint.gradient)
                .shadow(color: tint.color.opacity(0.35), radius: size * 0.2, y: size * 0.1)
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .strokeBorder(.white.opacity(0.18), lineWidth: 0.5)
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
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
                        .font(.system(size: 26, weight: .bold, design: .rounded))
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
            Text(title).font(.system(.title3, design: .rounded).weight(.semibold))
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
