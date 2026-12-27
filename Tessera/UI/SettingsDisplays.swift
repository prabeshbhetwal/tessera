import Observation
import TesseraCore

/// The connected displays as Settings shows them. Observed rather than passed in, so a display or gap change
/// updates the panes in place instead of replacing the window's root view and resetting its state.
@MainActor
@Observable
final class SettingsDisplays {
    var contexts: [DisplayContext]

    init(_ contexts: [DisplayContext] = []) { self.contexts = contexts }
}
