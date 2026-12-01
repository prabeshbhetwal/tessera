import SwiftUI
import TesseraCore

/// The appearance choice belongs to Tessera's windows. Overlay colours keep their own theme.
struct WindowAppearanceSample: View {
    let appearance: AppearanceMode
    @Environment(\.colorScheme) private var systemAppearance

    private var dark: Bool {
        switch appearance {
        case .dark: true
        case .light: false
        case .system: systemAppearance == .dark
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .leading) {
                Text("Settings")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                HStack(spacing: 4) {
                    ForEach([Color.red, .yellow, .green], id: \.self) { colour in
                        Circle().fill(colour.opacity(0.8)).frame(width: 5, height: 5)
                    }
                }
                .padding(.leading, 8)
            }
            .frame(height: 24)
            .background(dark ? Color(white: 0.22) : Color(white: 0.9))
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Image(systemName: "gearshape")
                        .font(.caption)
                        .padding(5)
                        .background(Color.accentColor.opacity(0.25), in: .rect(cornerRadius: 4))
                    Image(systemName: "circle.lefthalf.filled").font(.caption)
                }
                .padding(8)
                .frame(width: 43, height: 68, alignment: .topLeading)
                .background(dark ? Color(white: 0.19) : Color(white: 0.94))
                VStack(alignment: .leading, spacing: 7) {
                    Text("Appearance").font(.caption.weight(.medium))
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(.secondary.opacity(0.4))
                        .frame(height: 16)
                }
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, 8)
            }
            .frame(height: 68)
            .background(dark ? Color(white: 0.13) : .white)
        }
        .foregroundStyle(dark ? .white : Color(white: 0.15))
        .frame(maxWidth: 215)
        .clipShape(.rect(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(.secondary.opacity(0.38)) }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tessera Settings in \(dark ? "dark" : "light") appearance")
    }
}

/// A press released in place either keeps a sample desktop as it was or tiles the eligible windows.
struct RingTapSample: View {
    let tilesOnRelease: Bool
    var artworkHeight: CGFloat = 61

    var body: some View {
        let screen = CGRect(x: 0, y: 0, width: 160, height: 100)
        let start = [
            CGRect(x: 8, y: 35, width: 70, height: 55),
            CGRect(x: 43, y: 12, width: 72, height: 57),
            CGRect(x: 78, y: 37, width: 73, height: 51)
        ]
        let range = ColumnRange(minCols: 1, maxCols: 4, defaultCols: 3, maxRows: 1, isPortrait: false)
        let display = DisplayContext(id: DisplayID(vendor: 0, model: 0, serial: 0, uuid: nil),
                                     visibleFrame: screen, range: range, profile: DisplayProfile(columns: 3, gap: 4, padding: 5))
        SettingsEffectCard {
            HStack(spacing: 7) {
                frame("Before", windows: start, screen: screen)
                Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                frame("After release", windows: tilesOnRelease ? GridGeometry.tiles(3, display: display) : start, screen: screen)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tilesOnRelease ? "Three overlapping windows become side-by-side tiles after release" :
                                "Three overlapping windows stay where they are after release")
    }

    private func frame(_ title: String, windows: [CGRect], screen: CGRect) -> some View {
        VStack(spacing: 4) {
            SettingsEffectLayout(screen: screen, windows: windows).frame(height: artworkHeight)
            Text(title).font(.caption2)
        }
        .frame(maxWidth: .infinity)
    }
}
