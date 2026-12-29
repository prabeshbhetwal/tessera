import AppKit
import TesseraCore

extension HelpEvent {
    /// "Safari": the running app's name, else (an app that just quit) the installed app's, else "Untitled".
    /// Never exposes raw reverse-DNS bundle identifiers in coach prose.
    @MainActor
    static func appName(_ window: WindowRef) -> String {
        if let name = NSRunningApplication(processIdentifier: window.pid)?.localizedName { return name }
        guard let id = window.bundleID,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return "Untitled" }
        return FileManager.default.displayName(atPath: url.path)
    }

    /// Builds an event for `group` on `display`. `group` must already be in on-screen order (`onScreenOrder`); it is
    /// used as given so `apps`, `frames` and the key agree with the caller's own ordering.
    @MainActor
    static func make(kind: HelpEventKind, source: CommandSource, display: DisplayContext,
                     group: [(window: WindowRef, frame: CGRect)], split: LearnedSplit?,
                     previous: LearnedSplit?, undoMarker: Int? = nil, groupGrid: GroupGrid? = nil) -> HelpEvent {
        let event = HelpEvent(
            kind: kind, source: source, displayKey: display.id.storageKey,
            displayName: displayName(display),
            apps: group.map { appName($0.window) }, frames: group.map(\.frame),
            usable: GridGeometry.usableFrame(display.visibleFrame, profile: display.profile),
            portrait: display.range.isPortrait, key: SplitKey(group, on: display), split: split, previousSplit: previous,
            undoMarker: undoMarker, groupGrid: groupGrid, windows: windowIdentities(group.map(\.window)))
        assert(event.apps.count == event.frames.count, "apps and frames must pair up")
        return event
    }

    /// A command placed `window`. The windows a balanced snap moved with it are named by where they are: around it, or
    /// on the display it left.
    @MainActor
    static func snapped(_ window: WindowRef, landed: CGRect, followers: SnapFollowers?, cycle: CycleStep?,
                        source: CommandSource, displays: [DisplayContext]) -> HelpEvent? {
        guard let display = DisplayResolver.display(containing: landed, in: displays) else { return nil }
        let moved = followers.flatMap { $0.window == window && $0.landed == landed ? $0.moved : nil } ?? []
        let isBeside = { (frame: CGRect) in DisplayResolver.display(containing: frame, in: displays)?.id == display.id }
        let group = onScreenOrder([(window, landed)] + moved.filter { isBeside($0.frame) }, portrait: display.range.isPortrait)
        let filled = onScreenOrder(moved.filter { !isBeside($0.frame) }, portrait: false)
        return make(kind: .snapped(app: appName(window), frame: landed,
                                   neighbours: group.filter { $0.window != window }.map { appName($0.window) },
                                   filled: filled.map { appName($0.window) }, cycle: cycle),
                    source: source, display: display, group: group, split: nil, previous: nil)
    }

    /// An Undo that put windows back, or stopped a command before it had moved any.
    @MainActor
    static func undone(_ result: UndoResult, displays: [DisplayContext]) -> HelpEvent? {
        let tile = result.stoppedTile, moved = result.restored.count - result.alreadyInPlace
        guard let display = displays.first(where: { $0.id.storageKey == tile })
                ?? result.restored.last.flatMap({ DisplayResolver.display(containing: $0, in: displays) }) else { return nil }
        let left = (result.refused + result.overtaken).map(appName)
        if moved == 0, left.isEmpty, tile != nil || !result.stopped.isEmpty {
            let command: StoppedCommand = tile != nil ? .tile : .snap(app: CoachCopy.list(result.stopped.map(appName)))
            return windowless(.stopped(command, .undone), source: .coach, display: display)
        }
        return windowless(.undone(windows: moved, stoppedTile: tile != nil, left: left), source: .coach, display: display)
    }

    /// A Redo that moved windows again.
    @MainActor
    static func redone(_ result: UndoResult, displays: [DisplayContext]) -> HelpEvent? {
        guard let frame = result.restored.last,
              let display = DisplayResolver.display(containing: frame, in: displays) else { return nil }
        return windowless(.redone(windows: result.restored.count - result.alreadyInPlace,
                                  left: (result.refused + result.overtaken).map(appName)), source: .coach, display: display)
    }

    /// Where the card for this event opens: its own display. An event with no windows to spotlight can still say what
    /// happened once that display has gone.
    @MainActor
    func cardDisplay(in displays: [DisplayContext]) -> DisplayContext? {
        displays.first { $0.id.storageKey == displayKey } ?? (frames.isEmpty ? displays.inUse : nil)
    }

    /// An event with no windows to spotlight.
    @MainActor
    static func windowless(_ kind: HelpEventKind, source: CommandSource, date: Date = Date(), display: DisplayContext) -> HelpEvent {
        HelpEvent(
            kind: kind, source: source, date: date, displayKey: display.id.storageKey,
            displayName: displayName(display), apps: [], frames: [],
            usable: GridGeometry.usableFrame(display.visibleFrame, profile: display.profile),
            portrait: display.range.isPortrait, key: nil, split: nil, previousSplit: nil)
    }

    /// A layout or the desk can span every display, so its card is about the whole move and not one display's windows.
    var coversDisplays: Bool {
        if case .arranged = kind { true } else { false }
    }

    /// "CHG90", or "this display".
    @MainActor
    static func displayName(_ display: DisplayContext) -> String {
        let centre = CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY)
        return (NSScreen.screens.first { $0.frame == display.frame }
            ?? NSScreen.screens.first { $0.frame.contains(centre) })?.localizedName ?? "this display"
    }

    static func windowIdentities(_ windows: [WindowRef]) -> Set<WindowIdentity>? {
        var identities: Set<WindowIdentity> = []
        for window in windows {
            guard window.pid > 0, let id = window.windowID, id != 0,
                  identities.insert(WindowIdentity(pid: window.pid, windowID: id)).inserted else { return nil }
        }
        return identities
    }
}

/// Where the pointer is, for commands and what they report. Replaced by the native checks, whose displays aren't this Mac's.
enum PointerLocation {
    @MainActor static var current: () -> CGPoint = { NSEvent.mouseLocation }
}

extension [DisplayContext] {
    /// The display under the pointer.
    @MainActor var inUse: DisplayContext? { display(at: PointerLocation.current()) ?? first }
}

/// The windows a balanced snap moved along with the one the person placed, on either display.
struct SnapFollowers {
    let window: WindowRef
    let landed: CGRect
    let moved: [(window: WindowRef, frame: CGRect)]

    /// `moves` and `before` are what the group move was given, the placed window first. Nil unless they all landed.
    init?(_ moves: [(window: WindowRef, goal: CGRect)], before: [CGRect], result: GroupMoveResult) {
        guard result.outcome == .landed, let placed = moves.first?.window, let landed = result.landed.first ?? nil else { return nil }
        window = placed
        self.landed = landed
        moved = moves.indices.dropFirst().compactMap { index in
            guard let frame = result.landed[index], !WindowService.matches(frame, before[index]) else { return nil }
            return (moves[index].window, frame)
        }
    }
}

/// Windows in on-screen order: left to right, or top to bottom on a portrait display. Ties break deterministically
/// (portrait: leftmost first; landscape: topmost first), because `visibleWindows` order is not on-screen order.
func onScreenOrder(_ group: [(window: WindowRef, frame: CGRect)], portrait: Bool)
    -> [(window: WindowRef, frame: CGRect)] {
    group.sorted {
        if portrait {
            return $0.frame.midY != $1.frame.midY ? $0.frame.midY > $1.frame.midY : $0.frame.minX < $1.frame.minX
        }
        return $0.frame.minX != $1.frame.minX ? $0.frame.minX < $1.frame.minX : $0.frame.maxY > $1.frame.maxY
    }
}
