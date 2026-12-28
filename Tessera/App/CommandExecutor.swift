import AppKit
import TesseraCore

/// Runs every `Command` (M2 spec §2). All surfaces reach it through `CommandBridge`.
@MainActor
final class CommandExecutor: CommandExecuting {
    /// Tessera can't move its own windows, so say what to do instead of just "no window".
    static var noWindowMessage: String {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier
            ? "Click the window you want to move first"
            : "No window to move"
    }

    struct Failure: Error {
        let message: String
    }

    let model: SettingsModel
    let displays: DisplayService
    let windows: WindowService
    private let presenter: WindowPresenter
    private let store: SettingsStore
    let splitWatcher: SplitWatchers
    var onExplain: (() -> Void)?
    var onEvent: ((HelpEvent) -> Void)?
    var snapLearnRecord: SnapLearnRecord?
    /// What the last balanced snap moved with it, until `reportSnap` journals that snap.
    var snapFollowers: SnapFollowers?
    var soloMenuSnapshot: SoloMenuSnapshot?
    var lastAutoTileAction: LastAutoTileAction?
    private var cycles = CycleTracker()
    /// A Tile is in flight. Two at once would fold unrelated moves into one undo step.
    var tiling = false

    init(model: SettingsModel, displays: DisplayService, windows: WindowService,
         presenter: WindowPresenter, store: SettingsStore) {
        self.model = model
        self.displays = displays
        self.windows = windows
        self.presenter = presenter
        self.store = store
        self.splitWatcher = SplitWatchers(windows: windows, displays: displays, model: model)
        self.splitWatcher.onAutoTiled = { [weak self] bundleID, appName, undoMarker in
            self?.recordAutoTile(bundleID: bundleID, appName: appName, undoMarker: undoMarker,
                                 learnedKey: nil, previousSplit: nil)
        }
    }

    /// Runs `command` under one mutation ticket, so a display or Space change stops every move it makes.
    func execute(_ command: Command, source: CommandSource) async -> CommandResult {
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        return await WindowMutationScope.$ticket.withValue(ticket) { await executeScoped(command, source: source) }
    }

    private func executeScoped(_ command: Command, source: CommandSource) async -> CommandResult {
        do {
            return try await run(command, source: source)
        } catch {
            return .failure(error.message)
        }
    }

    // MARK: - Shared with Coordinator

    static let ambiguousDisplayColumnsMessage = "Tessera can’t tell these identical displays apart, so columns stay automatic"

    /// Changes `display`'s column count, clamped to its range, and saves it as an override.
    /// Returns the new count, or nil when nothing changed.
    @discardableResult
    func setColumns(_ change: ColumnChange, on display: DisplayContext) -> Int? {
        guard !display.id.hasTransientStorageKey else { return nil }
        let columns = change.resolved(from: display.profile.columns,
                                      within: display.range.minCols...display.range.maxCols)
        guard columns != display.profile.columns else { return nil }
        var profile = display.profile
        profile.columns = columns
        profile.isUserOverride = true
        // Mutating settings triggers Coordinator.settingsChanged → save + display refresh.
        model.settings.displayOverrides[display.id.storageKey] = profile
        return columns
    }

    // MARK: - Commands

    private func run(_ command: Command, source: CommandSource) async throws(Failure) -> CommandResult {
        switch command {
        case let .apply(target, selector):
            let (window, frame) = try await frontmost()
            let display = try resolve(selector, windowFrame: frame)
            let goal = TargetResolver.frame(for: target, display: display, current: frame)
            let note = try await move(window, from: frame, to: goal, destination: display, source: source)
            return CommandResult(ok: true, message: appliedTitle(target, on: display) + (note.map { " · \($0)" } ?? ""))
        case let .cycle(name):
            return try await cycle(name, source: source)
        case let .columns(change, selector):
            let frame = try? await frontmost().frame
            let display = try resolve(selector, windowFrame: frame)
            try requireSettingsEditable()
            guard !display.id.hasTransientStorageKey else {
                throw Failure(message: Self.ambiguousDisplayColumnsMessage)
            }
            try beginChanges()
            let columns = setColumns(change, on: display) ?? display.profile.columns
            let unit = display.range.isPortrait
                ? (columns == 1 ? "row" : "rows")
                : (columns == 1 ? "column" : "columns")
            return CommandResult(ok: true, message: "\(columns) \(unit)")
        case let .moveToDisplay(step):
            return try await moveToDisplay(step, source: source)
        case let .tileWindows(selector):
            return try await tile(selector, evenly: false, source: source)
        case let .tileEvenly(selector):
            return try await tile(selector, evenly: true, source: source)
        case let .rememberSplit(selector):
            return try await rememberSplit(selector)
        case let .forgetSplit(selector):
            return try await forgetSplit(selector, source: source)
        case .explain:
            try beginChanges()
            onExplain?()
            return .success
        case let .soloWindow(action, token):
            guard source == .menu else { throw Failure(message: "Choose this action from the menu bar.") }
            return try await runSolo(action, token: token)
        case .undo:
            guard Permissions.isAccessibilityTrusted else {
                throw Failure(message: "Tessera needs Accessibility permission to move windows")
            }
            let expectedMarker = CommandBridge.coachRequest?.event.undoMarker
            if source == .coach, expectedMarker == nil {
                throw Failure(message: "The move described by the card is no longer available to undo")
            }
            try await undoLast(expectedMarker: expectedMarker, expectedDisplay: CommandBridge.coachRequest?.event.displayKey)
            return .success
        case let .undoAndSkipAutoTile(bundleID, appName, expectedMarker):
            guard Permissions.isAccessibilityTrusted else {
                throw Failure(message: "Tessera needs Accessibility permission to move windows")
            }
            return try await undoAndSkipAutoTile(bundleID: bundleID, appName: appName, expectedMarker: expectedMarker)
        case .openSettings:
            try beginChanges()
            presenter.showSettings()
            return .success
        case .listDisplays:
            return CommandResult(ok: true, displays: displayInfos())
        case .describeWindow:
            return try await describeWindow()
        case let .exportSettings(path):
            let url = try fileURL(path)
            guard url.pathExtension.lowercased() == "json" else { throw Failure(message: "Export path must end in .json") }
            try beginChanges()
            do { try await store.export(model.settings, to: url) } catch { throw Self.failure(error) }
            return CommandResult(ok: true, message: "Exported to \(url.path)")
        case let .importSettings(path):
            let url = try fileURL(path)
            guard let apply = model.importSettings else { throw Failure(message: "Settings are unavailable.") }
            try beginChanges()
            let repairs: [String]
            do { repairs = try await apply(url, false) } catch { throw Self.failure(error) }
            let repaired = repairs.isEmpty ? "" : " (\(repairs.count) repaired)"
            return CommandResult(ok: true, message: "Imported \(url.lastPathComponent)\(repaired)")
        }
    }

    /// Every command calls this right before its first change (see `CommandCommit`).
    func beginChanges() throws(Failure) {
        guard CommandCommit.current?.begin() ?? true else { throw Failure(message: "Command stopped before it changed anything.") }
    }

    func requireSettingsEditable() throws(Failure) {
        guard !model.isReplacingSettings else {
            throw Failure(message: "Settings are being imported. Try again after the import finishes.")
        }
    }

    /// Next step of a named cycle; steps that would not change the window are skipped (one pass at most).
    private func cycle(_ name: String, source: CommandSource) async throws(Failure) -> CommandResult {
        guard let cycle = model.settings.cycles.first(where: { $0.name == name }), !cycle.steps.isEmpty else {
            throw Failure(message: "No cycle named \u{201C}\(name)\u{201D}")
        }
        let (window, frame) = try await frontmost()
        let display = try resolve(cycle.display, windowFrame: frame)
        let key = window.windowID.map { "w\($0)" } ?? "p\(window.pid)-\(CFHash(window.element))"
        try beginChanges()
        for _ in cycle.steps.indices {
            let index = cycles.step(cycle: name, windowKey: key, stepCount: cycle.steps.count, now: Date())
            guard cycle.steps.indices.contains(index) else { break }
            let goal = TargetResolver.frame(for: cycle.steps[index], display: display, current: frame)
            if !Self.sameFrame(goal, frame) {
                let note = try await move(window, from: frame, to: goal, destination: display, source: source,
                                          cycle: .init(name: name, step: index + 1, count: cycle.steps.count))
                let title = appliedTitle(cycle.steps[index], on: display)
                return CommandResult(ok: true, message: title + (note.map { " · \($0)" } ?? ""))
            }
        }
        return CommandResult(ok: true, message: "Window already fits every step")
    }

    private func moveToDisplay(_ step: DisplayStep, source: CommandSource) async throws(Failure) -> CommandResult {
        let (window, frame) = try await frontmost()
        let from = try resolve(.current, windowFrame: frame)
        guard let to = DisplayResolver.step(step, from: from, displays: displays.displays) else {
            throw Failure(message: "No such display")
        }
        guard to.id != from.id else { return CommandResult(ok: true, message: "Already on that display") }
        let goal: CGRect
        if let span = Self.nearestSpan(to: frame, on: from) {
            goal = GridGeometry.frame(for: TargetResolver.relocate(span: span, from: from, to: to), display: to)
        } else {
            goal = WindowRecovery.fitting(Self.scale(frame, from: from.visibleFrame, to: to.visibleFrame), in: to.visibleFrame)
        }
        guard let note = try await move(window, from: frame, to: goal, destination: to, source: source) else { return .success }
        return CommandResult(ok: true, message: note)
    }

    private func describeWindow() async throws(Failure) -> CommandResult {
        let (window, frame) = try await frontmost()
        let ordered = DisplayResolver.ordered(displays.displays)
        let display = DisplayResolver.display(containing: frame, in: ordered)
        let index = display.flatMap { selected in ordered.firstIndex { $0.id == selected.id } }.map { $0 + 1 }
        let app = NSRunningApplication(processIdentifier: window.pid)?.localizedName
        return CommandResult(ok: true, window: WindowInfo(app: app, bundleID: window.bundleID, frame: frame, displayIndex: index))
    }

    private func displayInfos() -> [DisplayInfo] {
        DisplayResolver.ordered(displays.displays).enumerated().map { i, d in
            let centre = CGPoint(x: d.visibleFrame.midX, y: d.visibleFrame.midY)
            let name = (NSScreen.screens.first { $0.frame == d.frame }
                ?? NSScreen.screens.first { $0.frame.contains(centre) })?.localizedName
            return DisplayInfo(index: i + 1, id: d.id.storageKey, name: name, frame: d.frame,
                               columns: d.profile.columns, minColumns: d.range.minCols, maxColumns: d.range.maxCols)
        }
    }

    // MARK: - Helpers

    private func appliedTitle(_ target: Target, on display: DisplayContext) -> String {
        guard let span = TargetResolver.span(for: target, display: display) else { return target.summary }
        return Target.span(columns: (span.columns.lowerBound + 1)...(span.columns.upperBound + 1), band: span.band).summary
    }

    func frontmost(describeFailure: Bool = true) async throws(Failure) -> (window: WindowRef, frame: CGRect) {
        guard Permissions.isAccessibilityTrusted else {
            throw Failure(message: "Tessera needs Accessibility permission to move windows")
        }
        let window = await windows.frontmostWindow()
        guard let window, let frame = await windows.frame(of: window) else {
            // Failure path only: a full-screen, minimised or sheet window says so instead of "No window to move".
            let detail = describeFailure ? await windows.whyNoWindow(window) : nil
            throw Failure(message: detail ?? Self.noWindowMessage)
        }
        if let bundle = window.bundleID, model.settings.excludedBundleIDs.contains(bundle) {
            throw Failure(message: "This app is excluded in Tessera settings")
        }
        return (window, frame)
    }

    func resolve(_ selector: DisplaySelector, windowFrame: CGRect?) throws(Failure) -> DisplayContext {
        guard let display = DisplayResolver.resolve(selector, displays: displays.displays,
                                                    windowFrame: windowFrame, cursor: NSEvent.mouseLocation) else {
            throw Failure(message: "No such display")
        }
        let ticket = WindowMutationScope.ticket ?? windows.mutationContext.capture()
        guard ticket.topology.contains(display),
              windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey], refreshSpaces: true) else {
            throw Failure(message: "Displays are changing; try again")
        }
        return display
    }

    /// Nil, or a note to add to the result message when the app kept a different size.
    func move(_ window: WindowRef, from current: CGRect, to goal: CGRect, destination: DisplayContext,
                      source: CommandSource, cycle: HelpEvent.CycleStep? = nil) async throws(Failure) -> String? {
        try beginChanges()
        let result = await place(window, current: current, goal: goal, destinationKey: destination.id.storageKey, source: source)
        reportSnap(window, result, source: source, cycle: cycle)
        switch result {
        case let .failed(reason): throw Failure(message: reason)
        case let .constrained(landed): return Self.constrainedNote(window, goal: goal, landed: landed)
        case .applied, .superseded: return nil
        }
    }

    /// "Slack kept its minimum size", for a move whose window landed at a different size from `goal`.
    static func constrainedNote(_ window: WindowRef, goal: CGRect, landed: CGRect) -> String {
        let grew = landed.width > goal.width + 1 || landed.height > goal.height + 1
        return "\(HelpEvent.appName(window)) kept its \(grew ? "minimum" : "own") size"
    }

    /// Automation paths must be absolute (the CLI resolves relative ones); `~` is expanded.
    private func fileURL(_ path: String) throws(Failure) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw Failure(message: "Path must be absolute: \(path)") }
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }

    private static func failure(_ error: any Error) -> Failure {
        if case let SettingsError.invalid(message) = error { return Failure(message: message) }
        return Failure(message: error.localizedDescription)
    }

    static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        edgeDistance(a, b) <= 1
    }

    private static func edgeDistance(_ a: CGRect, _ b: CGRect) -> CGFloat {
        max(abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY))
    }

    /// The grid span whose frame is closest to `frame`, if within `tolerance` on every edge.
    // ponytail: brute force over every span × band (≤ 8 columns → ≤ 108 frames); fine per keypress.
    static func nearestSpan(to frame: CGRect, on display: DisplayContext, tolerance: CGFloat = 10) -> ColumnSpan? {
        let n = max(display.profile.columns, 1)
        var best: (span: ColumnSpan, distance: CGFloat)?
        for lo in 0..<n {
            for hi in lo..<n {
                for band in [Band.full, .top, .bottom] {
                    let span = ColumnSpan(columns: lo...hi, band: band)
                    let d = edgeDistance(GridGeometry.frame(for: span, display: display), frame)
                    if d < (best?.distance ?? .infinity) { best = (span, d) }
                }
            }
        }
        guard let best, best.distance <= tolerance else { return nil }
        return best.span
    }

    static func scale(_ frame: CGRect, from a: CGRect, to b: CGRect) -> CGRect {
        guard a.width > 0, a.height > 0 else { return CGRect(origin: b.origin, size: frame.size) }
        let sx = b.width / a.width, sy = b.height / a.height
        return CGRect(x: b.minX + (frame.minX - a.minX) * sx, y: b.minY + (frame.minY - a.minY) * sy,
                      width: frame.width * sx, height: frame.height * sy)
    }
}
