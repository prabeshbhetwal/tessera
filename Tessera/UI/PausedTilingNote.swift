import SwiftUI

/// Says in Settings › Splits that the switches below are on hold, so they never look as if they work while paused.
struct PausedTilingNote: View {
    let model: SettingsModel

    var body: some View {
        if model.isTilingPaused {
            Section {
                Callout(.info, "Automatic tiling is paused until you resume it or quit Tessera. Your own snaps and tiles still work.") {
                    Button("Resume") { model.setTilingPaused?(false) }.controlSize(.small)
                }
            }
        }
    }
}
