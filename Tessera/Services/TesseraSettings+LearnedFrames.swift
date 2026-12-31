import Foundation
import TesseraCore

extension TesseraSettings {
    /// The frames the learned split for these windows' apps on `display` gives them, in input order; nil when there is
    /// no multi-window split for them or it doesn't fit. Single-window layouts use `effectiveSoloLayout(on:)`.
    func learnedFrames(for windows: [(window: WindowRef, frame: CGRect)], display: DisplayContext) -> [CGRect]? {
        guard windows.count > 1,
              let split = SplitMemory.lookup(SplitKey(windows, on: display), in: learnedSplits) else { return nil }
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        return SplitApplier.frames(
            for: split.following(gap: display.profile.gap, usable: usable),
            windows: windows.map { (bundleID: $0.window.bundleID, frame: $0.frame) }, usable: usable,
            portrait: display.range.isPortrait, restoresOrder: splitRestoresOrder, gapPlacement: splitGapPlacement)
    }
}
