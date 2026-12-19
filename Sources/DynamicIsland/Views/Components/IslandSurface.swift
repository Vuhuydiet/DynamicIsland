import SwiftUI

/// The island and its attached panels share the same tint, material and rim.
/// Each host clips the surface and its content together to its own outline.
struct IslandSurface<Outline: Shape>: View {
    let shape: Outline
    let rim: Outline
    let theme: IslandTheme
    let isExpanded: Bool
    let isHovering: Bool
    let material: LiquidGlassBackground

    private var light: Bool { theme == .light }
    private var dark: Bool { theme == .dark }

    private var fill: Color {
        if light { return .white.opacity(isExpanded ? 0.80 : 0.95) }
        return .black.opacity(isExpanded ? (dark ? 0.82 : 0.62) : 1)
    }

    private var tint: Color {
        light ? .white.opacity(0.18) : .black.opacity(dark ? 0.22 : 0.35)
    }

    private var highlight: LinearGradient {
        LinearGradient(stops: [
            .init(color: .clear, location: 0),
            .init(color: light ? .black.opacity(0.08) : .white.opacity(isHovering ? 0.28 : 0.16), location: 0.15),
            .init(color: light ? .black.opacity(0.04) : .white.opacity(0.08), location: 0.40),
            .init(color: light ? .black.opacity(0.08) : .white.opacity(0.14), location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }

    var body: some View {
        ZStack {
            shape.fill(fill)
            if !dark {
                material.opacity(isExpanded ? (light ? 0.75 : 0.92) : 0)
            }
            shape.fill(tint).opacity(isExpanded ? 1 : 0)
            shape.fill(LinearGradient(colors: [.white.opacity(light ? 0.55 : 0.06), .clear],
                                      startPoint: .top, endPoint: .center))
                .opacity(isExpanded ? 1 : 0)
            rim.stroke(highlight, lineWidth: 1).opacity(isExpanded ? 1 : 0)
            rim.stroke(light ? Color.black.opacity(isHovering ? 0.18 : 0.10)
                             : Color.white.opacity(isHovering ? 0.24 : 0.12), lineWidth: 1)
                .opacity(isExpanded ? 0 : 1)
        }
        .allowsHitTesting(false)
    }
}
