import SwiftUI

/// Under Closing and opening windows while automatic tiling is paused, so the switches above don't look broken.
struct PausedTilingNote: View {
    let model: SettingsModel

    var body: some View {
        if model.isTilingPaused {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Footer("Automatic tiling is paused until you resume it or quit Tessera. Your own snaps and tiles still work.")
                Button("Resume") { model.setTilingPaused?(false) }.controlSize(.small)
            }
        }
    }
}
