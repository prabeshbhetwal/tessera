import CoreGraphics
import Foundation

/// Where a command came from. Only interactive sources show the coach on their own.
public enum CommandSource: String, Codable, Sendable {
    case ring, hotkey, menu, hand, coach, automation

    public var isInteractive: Bool {
        switch self {
        case .ring, .hotkey, .menu, .hand: true
        case .coach, .automation: false
        }
    }
}

public enum HelpEventKind: Equatable, Sendable {
    case tiled(usedSplit: Bool)
    case tiledEvenly(hasSplit: Bool)
    case tilePartial(moved: Int, total: Int, stuck: [String])
    case lastWindow(app: String, personalised: Bool)
    case neighboursFollowed(changed: String, followers: [String])
    /// `closed` left a tiled group (closed, or `minimised`); `filled` grew into its space, or the apps left went
    /// back to their learned split (`usedSplit`).
    case gapFilled(closed: [String], filled: [String], usedSplit: Bool, minimised: Bool = false)
    /// A close could not be handled safely. Available on request, without an automatic tip.
    case gapLeftOpen(reason: String)
    /// `joined` opened (or was `restored` after a minimise) alongside a tiled group, and the group was tiled again
    /// with it: in the learned split for the apps now there (`usedSplit`), otherwise in the default layout.
    case windowJoined(joined: [String], usedSplit: Bool, restored: Bool = false)
    case splitLearned
    case splitNotLearned(reason: String)
    case splitForgotten
    /// One window went where a Ring flick, shortcut, cycle or menu item sent it. `neighbours` moved to fit around it, and
    /// `filled` grew into the space it left on another display.
    case snapped(app: String, frame: CGRect, neighbours: [String], filled: [String] = [], cycle: HelpEvent.CycleStep? = nil)
    /// The person dropped `app` on `other`, and the two traded places. `adjusted` when one wouldn't take the other's size,
    /// so the tiles around them changed too.
    case swapped(app: String, other: String, adjusted: Bool)
    /// Undo moved this many windows back (none when they were all in place already), which stopped a Tile partway when `stoppedTile`. `left` names the apps whose
    /// windows did not go back.
    case undone(windows: Int, stoppedTile: Bool = false, left: [String] = [])
    /// Redo moved this many windows again. `left` names the apps whose windows it couldn't.
    case redone(windows: Int, left: [String] = [])
    /// A named layout was applied, or the desk was put back. `reasons` says why windows were skipped, one phrase each.
    case arranged(ArrangeReport, reasons: [String])
    /// The windows on screen were saved as a named layout, or `updated` one that was there.
    case layoutSaved(name: String, windows: Int, updated: Bool)
    /// A command ended before it was done.
    case stopped(HelpEvent.StoppedCommand, HelpEvent.StopReason)
}

public enum CoachMoment: String, CaseIterable, Sendable {
    case tiledWithSplit, tiledEqual, tiledEvenly, tilePartial, neighboursFollowed, gapFilled, windowJoined, splitLearned, splitNotLearned, splitForgotten
}

/// One thing the coach can explain: what happened, to which apps, and where they sit.
public struct HelpEvent: Equatable, Sendable, Identifiable {
    public struct WindowIdentity: Hashable, Sendable {
        public let pid: Int32
        public let windowID: UInt32

        public init(pid: Int32, windowID: UInt32) {
            self.pid = pid
            self.windowID = windowID
        }
    }

    public enum StoppedCommand: Equatable, Sendable { case tile, snap(app: String), swap(app: String, other: String), undo, redo, arrange(ArrangeReport.Subject) }

    public enum StopReason: Equatable, Sendable {
        /// Undo called it off before any window moved.
        case undone
        /// A newer command took over.
        case overtaken
        /// An app refused, or the display or Space changed: the command's own message.
        case failed(String)
    }

    /// The step of a named cycle that placed a window; `step` counts from 1.
    public struct CycleStep: Equatable, Sendable {
        public let name: String
        public let step: Int
        public let count: Int

        public init(name: String, step: Int, count: Int) {
            self.name = name
            self.step = step
            self.count = count
        }
    }

    /// The grid used for a group placement, including the full-height tile in a three-window split.
    public struct GroupGrid: Equatable, Sendable {
        public let columns: Int
        public let rows: Int
        public let usesFullHeightSide: Bool

        public init(columns: Int, rows: Int, usesFullHeightSide: Bool) {
            self.columns = columns
            self.rows = rows
            self.usesFullHeightSide = usesFullHeightSide
        }
    }

    public let id: UUID
    public var kind: HelpEventKind
    public var source: CommandSource
    public var date: Date
    /// `DisplayID.storageKey`.
    public var displayKey: String
    /// "CHG90", or "this display".
    public var displayName: String
    /// App names in on-screen order (left to right; top to bottom on portrait).
    public var apps: [String]
    /// AppKit global frames, same order as `apps`.
    public var frames: [CGRect]
    /// `GridGeometry.usableFrame` of the display.
    public var usable: CGRect
    public var portrait: Bool
    public var key: SplitKey?
    /// The split in effect after the event (used or just learned).
    public var split: LearnedSplit?
    /// For `splitLearned` / `splitForgotten`: what Undo restores.
    public var previousSplit: LearnedSplit?
    /// The window undo history's marker right after the event's moves; the coach's Undo runs only while it still holds.
    public var undoMarker: Int?
    /// The grid that was applied. Learned splits and single-line placements leave this nil.
    public var groupGrid: GroupGrid?
    /// Session-only identity for actions that must still refer to these exact windows.
    public var windows: Set<WindowIdentity>?
    /// For a move that can span displays: the Space each display it touched was showing, by storage key. Its card offers
    /// Undo only while they are still showing.
    public var spaces: [String: UInt64] = [:]

    public init(
        id: UUID = UUID(),
        kind: HelpEventKind,
        source: CommandSource,
        date: Date = Date(),
        displayKey: String,
        displayName: String,
        apps: [String],
        frames: [CGRect],
        usable: CGRect,
        portrait: Bool,
        key: SplitKey?,
        split: LearnedSplit?,
        previousSplit: LearnedSplit?,
        undoMarker: Int? = nil,
        groupGrid: GroupGrid? = nil,
        windows: Set<WindowIdentity>? = nil
    ) {
        self.id = id
        self.kind = kind
        self.source = source
        self.date = date
        self.displayKey = displayKey
        self.displayName = displayName
        self.apps = apps
        self.frames = frames
        self.usable = usable
        self.portrait = portrait
        self.key = key
        self.split = split
        self.previousSplit = previousSplit
        self.undoMarker = undoMarker
        self.groupGrid = groupGrid
        self.windows = windows
    }

    /// Nil for everyday changes that What Just Happened? can explain but no tip announces.
    public var moment: CoachMoment? {
        switch kind {
        case .tiled(let usedSplit): usedSplit ? .tiledWithSplit : .tiledEqual
        case .tiledEvenly: .tiledEvenly
        case .tilePartial: .tilePartial
        case .neighboursFollowed: .neighboursFollowed
        case .lastWindow, .gapFilled: .gapFilled
        case .windowJoined: .windowJoined
        case .splitLearned: .splitLearned
        case .splitNotLearned: .splitNotLearned
        case .splitForgotten: .splitForgotten
        case .gapLeftOpen, .snapped, .swapped, .undone, .redone, .arranged, .layoutSaved, .stopped: nil
        }
    }

    /// Something that did not happen (a partial tile, a split not learned, a stopped command) rather than a change.
    public var isNonEvent: Bool {
        switch kind {
        case .gapLeftOpen, .tilePartial, .splitNotLearned, .stopped: true
        default: false
        }
    }

    /// Only restore the change this event recorded; a newer edit to the same apps takes precedence.
    public func restoringPreviousSplit(in memory: [LearnedSplit]) -> [LearnedSplit]? {
        guard let key, SplitMemory.lookup(key, in: memory) == split else { return nil }
        return SplitMemory.restore(previousSplit, for: key, in: memory)
    }

    public func stillMatches(_ current: SplitKey?) -> Bool {
        key != nil && key == current
    }

    public func stillMatches(_ current: SplitKey?, windows currentWindows: Set<WindowIdentity>?) -> Bool {
        guard let windows, !windows.isEmpty else { return false }
        return stillMatches(current) && windows == currentWindows
    }
}
