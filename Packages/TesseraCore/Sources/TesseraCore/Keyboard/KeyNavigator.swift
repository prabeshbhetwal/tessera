import CoreGraphics

/// Keyboard selection while the ring is open (M2 spec §3).
public struct NavState: Equatable, Sendable {
    /// Index into the displays ordered by frame.minX then frame.minY.
    public var displayIndex: Int
    /// 0-based, inclusive.
    public var columns: ClosedRange<Int>
    public var band: Band
    /// The column a Shift+arrow stretch grows from, so the opposite arrow retracts back toward it.
    /// Always within `columns`; defaults to `columns.lowerBound`.
    public var anchor: Int

    public init(displayIndex: Int, columns: ClosedRange<Int>, band: Band, anchor: Int? = nil) {
        self.displayIndex = displayIndex
        self.columns = columns
        self.band = band
        self.anchor = anchor ?? columns.lowerBound
    }
}

/// Pure reducer for the ring's navigation keys.
///
/// Every function takes the caller's `displays` in any order and sorts them itself, so a
/// `NavState.displayIndex` always refers to the same left-to-right order as `DisplayResolver.ordered`.
public enum KeyNavigator {
    /// The window's display (`DisplayResolver.display(containing:in:)`, as the CLI's `--display current`) and the
    /// column under its centre, band `.full`. Falls back to display 0, column 0 when there is no window or it
    /// overlaps no display. Nil only when there are no displays.
    public static func start(windowFrame: CGRect?, displays: [DisplayContext]) -> NavState? {
        let ordered = ordered(displays)
        guard !ordered.isEmpty else { return nil }
        guard let frame = windowFrame,
              let hit = DisplayResolver.display(containing: frame, in: ordered),
              let index = ordered.firstIndex(where: { $0.id == hit.id }) else {
            return NavState(displayIndex: 0, columns: 0...0, band: .full)
        }
        let centre = CGPoint(x: frame.midX, y: frame.midY)
        let d = ordered[index]
        let usable = GridGeometry.usableFrame(d.visibleFrame, profile: d.profile)
        let column = GridGeometry.index(at: centre, in: usable, count: d.profile.columns, portrait: d.range.isPortrait)
        return NavState(displayIndex: index, columns: column...column, band: .full)
    }

    public static func reduce(_ s: NavState, _ key: NavKey, displays: [DisplayContext]) -> NavState {
        let ordered = ordered(displays)
        guard !ordered.isEmpty else { return s }
        var s = clamped(s, ordered)
        let currentDisplay = ordered[s.displayIndex]
        let portrait = currentDisplay.range.isPortrait
        let n = columnCount(currentDisplay)
        let lo = s.columns.lowerBound, hi = s.columns.upperBound

        switch key {
        case .left: s.columns = max(lo - 1, 0)...max(lo - 1, 0)
        case .right: s.columns = min(hi + 1, n - 1)...min(hi + 1, n - 1)
        // Like Shift+arrow text selection: shrink the edge past the anchor first, then grow.
        case .extendLeft: s.columns = hi > s.anchor ? lo...(hi - 1) : max(lo - 1, 0)...hi
        case .extendRight: s.columns = lo < s.anchor ? (lo + 1)...hi : lo...min(hi + 1, n - 1)
        case .bandUp:
            if portrait { s.columns = max(lo - 1, 0)...max(lo - 1, 0) }
            else { s.band = s.band == .bottom ? .full : .top }
        case .bandDown:
            if portrait { s.columns = min(hi + 1, n - 1)...min(hi + 1, n - 1) }
            else { s.band = s.band == .top ? .full : .bottom }
        case .extendUp:
            if portrait { s.columns = hi > s.anchor ? lo...(hi - 1) : max(lo - 1, 0)...hi }
            else { s.band = s.band == .bottom ? .full : .top }
        case .extendDown:
            if portrait { s.columns = lo < s.anchor ? (lo + 1)...hi : lo...min(hi + 1, n - 1) }
            else { s.band = s.band == .top ? .full : .bottom }
        case .column(let c):
            let i = min(max(c - 1, 0), n - 1)
            s.columns = i...i
        case .columnsPlus, .columnsMinus, .apply:
            break  // already re-clamped to the display's current column count
        case .nextDisplay, .previousDisplay:
            let step = key == .nextDisplay ? 1 : ordered.count - 1
            let to = (s.displayIndex + step) % ordered.count
            let atRightEdge = s.anchor == hi && lo < hi
            s.columns = TargetResolver.relocate(s.columns, from: n, to: columnCount(ordered[to]))
            s.anchor = atRightEdge ? s.columns.upperBound : s.columns.lowerBound
            s.displayIndex = to
        }
        switch key {
        case .left, .right, .column: s.anchor = s.columns.lowerBound  // a plain move starts a new stretch
        case .bandUp where portrait, .bandDown where portrait: s.anchor = s.columns.lowerBound
        default: break
        }
        return s
    }

    public static func selection(_ s: NavState, displays: [DisplayContext]) -> Selection {
        let ordered = ordered(displays)
        guard !ordered.isEmpty else { return .none }
        let s = clamped(s, ordered)
        return .span(display: ordered[s.displayIndex].id, span: ColumnSpan(columns: s.columns, band: s.band))
    }

    // MARK: - Private

    /// The one ordering rule, so Tab in the ring and `--display N` on the CLI agree even for
    /// displays that share an origin (mirrored sets).
    private static func ordered(_ displays: [DisplayContext]) -> [DisplayContext] {
        DisplayResolver.ordered(displays)
    }

    private static func columnCount(_ d: DisplayContext) -> Int { max(d.profile.columns, 1) }

    /// Display index and columns forced into range, so a stale state (display unplugged, column count
    /// lowered) never indexes out of bounds or yields an empty span.
    private static func clamped(_ s: NavState, _ ordered: [DisplayContext]) -> NavState {
        let index = min(max(s.displayIndex, 0), ordered.count - 1)
        let n = columnCount(ordered[index])
        let lo = min(max(s.columns.lowerBound, 0), n - 1)
        let hi = min(max(s.columns.upperBound, lo), n - 1)
        return NavState(displayIndex: index, columns: lo...hi, band: s.band, anchor: min(max(s.anchor, lo), hi))
    }
}
