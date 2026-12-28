import SwiftUI
import TesseraCore

/// The frosted backdrop behind a sample Ring. Like the live Ring it follows the theme's fill, never the app's
/// light or dark appearance, so a dark theme looks the same in a light Settings window.
struct DialMaterial: View {
    let ring: RingSettings
    let theme: Theme
    /// Matches the scale `DirectionDial` draws at: a preview leaves room for the pointing circle.
    var includesBoundary = false

    var body: some View {
        if ring.frosted && ring.iconStyle == .layouts {
            Rectangle().fill(.regularMaterial)
                .environment(\.colorScheme, Self.scheme(for: theme))
                .mask(DialMaterialMask(ring: ring, includesBoundary: includesBoundary))
                .accessibilityHidden(true)
        }
    }

    static func scheme(for theme: Theme) -> ColorScheme {
        HexColor.isLight(theme.ring.fillHex) ? .light : .dark
    }
}

private struct DialMaterialMask: Shape {
    let ring: RingSettings
    let includesBoundary: Bool

    func path(in rect: CGRect) -> Path {
        guard let layout = RingDiagram.layout(for: rect.size, ring: ring, includesBoundary: includesBoundary) else { return Path() }
        let zoom = layout.zoom
        var transform = CGAffineTransform(a: zoom, b: 0, c: 0, d: -zoom,
                                          tx: rect.midX - layout.centre.x * zoom, ty: rect.midY + layout.centre.y * zoom)
        return RingGeometry.path(center: layout.centre, ring: ring).copy(using: &transform).map(Path.init) ?? Path()
    }
}
