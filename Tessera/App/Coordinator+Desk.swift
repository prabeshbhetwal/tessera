import AppKit

/// Restore My Desk's memory, wired to what Tessera already hears about.
extension Coordinator {
    /// `file` sits beside the settings but is never part of them, nor of an export.
    func rememberDesks(in file: URL) {
        let watcher = executor.splitWatcher
        let recorder = DeskRecorder(
            model: model, displays: displays, windows: windows, file: file,
            surroundings: .init(isBusy: { [weak watcher] in
                guard let watcher else { return true }
                return watcher.ownMoves > 0 || watcher.mouseDown()
            }))
        deskRecorder = recorder
        executor.onPlaced = { [weak recorder] in recorder?.placed($0) }
        watcher.onAutoMoved = { [weak recorder] in recorder?.placed($0) }
        watcher.onActivity = { [weak recorder] in recorder?.activity() }
    }
}
