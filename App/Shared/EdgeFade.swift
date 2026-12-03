import SwiftUI

extension View {
    /// A blurred band that fades in at the top (under the window's title area) and at the
    /// bottom of a scrolling page, so content never runs straight into the window edge or
    /// under the title.
    func edgeFade(top: Bool = true, bottom: Bool = true) -> some View {
        modifier(EdgeFade(top: top, bottom: bottom))
    }
}

private struct EdgeFade: ViewModifier {
    let top: Bool
    let bottom: Bool

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if top {
                    band(fadingTo: .bottom)
                        .frame(height: 84)
                        .ignoresSafeArea(edges: .top)
                }
            }
            .overlay(alignment: .bottom) {
                if bottom {
                    band(fadingTo: .top)
                        .frame(height: 44)
                        .ignoresSafeArea(edges: .bottom)
                }
            }
    }

    /// Material plus a tint of the window background, both fading out toward `edge`.
    private func band(fadingTo edge: UnitPoint) -> some View {
        let mask = LinearGradient(stops: [.init(color: .black, location: 0),
                                          .init(color: .black, location: 0.45),
                                          .init(color: .clear, location: 1)],
                                  startPoint: edge == .bottom ? .top : .bottom, endPoint: edge)
        return ZStack {
            Rectangle().fill(.regularMaterial)
            Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.55))
        }
        .mask(mask)
        .allowsHitTesting(false)
    }
}
