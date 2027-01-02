import AppKit
import os
import TesseraCore

/// Owns one trigger session at a time and wires services, engine and overlay together (spec §5.3).
@MainActor
final class Coordinator {
    let model: SettingsModel
    let displays: DisplayService
    let presenter: WindowPresenter
    let executor: CommandExecutor
    let store: SettingsStore
    let windows: WindowService
    /// Remembers where windows settle, for Restore My Desk (see `rememberDesks`).
    var deskRecorder: DeskRecorder?
    let thumbnails = ThumbnailService()
    private struct IconKey: Hashable {
        let pid: pid_t
        let launch: Date
    }
    private var appIcons: [IconKey: CGImage] = [:]
    let overlay = OverlayController()
    /// Swap and Drag to snap (Coordinator+Dragging).
    private lazy var drags = makeDragController()
    var isShowingDrag = false
    private let shortcutReceipt = ShortcutReceipt()
    private var hotkeyFeedbackGeneration = 0
    private var input: InputService?
    private var inputTask: Task<Void, Never>?
    private var postStartTask: Task<Void, Never>?
    private var monitoringStarted = false
    private var inputContinuation: AsyncStream<Void>.Continuation?
    private var inputGeneration = 0
    private var engine: SelectionEngine
    private var session: Session?
    private var sessionCounter = 0
    private var pointingDwellTask: Task<Void, Never>?
    /// Debounced settings write and what it will write (see Coordinator+Saving).
    var importTask: Task<[String], Error>?
    var lastImportFailed = false
    var saveTask: Task<Bool, Never>?
    var quitSaveTask: Task<Bool, Never>?
    var unsavedSettings: TesseraSettings?
    var onSettingsSaved: (() -> Void)?
    /// The last write failed; the next failure stays quiet until one succeeds.
    var saveFailing = false
    /// Called after every settings change has been applied (the app delegate updates the menu bar item).
    var onSettingsChange: ((TesseraSettings) -> Void)?
    /// Called if the event tap discovers Accessibility permission was revoked live.
    var onPermissionLost: (() -> Void)?
    private let log = Logger(subsystem: "com.prabeshbhetwal.Tessera", category: "coordinator")

    /// A mouse move this far from the last nav key hands selection back to the cursor (M2 spec §3).
    private static let navReleaseDistance: CGFloat = 10

    /// The front window and its frame, looked up while the ring is already on screen.
    private typealias FrontWindow = (window: WindowRef, frame: CGRect?)

    private enum FrontWindowLookup: Sendable {
        case found(FrontWindow)
        case unavailable
        case cancelled
    }

    private struct Session {
        let id: Int
        /// The display layout and Spaces the ring opened on; its move is dropped if they change before it lands.
        var mutationTicket: WindowMutationContext.Ticket
        let origin: CGPoint
        /// Nil until the lookup finishes (Accessibility round trip to the front app).
        var target: WindowRef?
        var current: CGRect?
        let lookup: Task<FrontWindowLookup, Never>
        var frontWindowUnavailable = false
        /// Read once per session; it is an IPC-backed system setting, too slow for every mouse move.
        let reduceMotion: Bool
        var selection: Selection = .none
        /// The cursor moved or something was selected: releasing back in the middle then cancels, it isn't a tap.
        var leftDeadZone = false
        var grid: RingColumnDraft
        var displays: [DisplayContext] { grid.displays }
        var stroke: RingStroke
        var pointerTime: TimeInterval
        var cursor: CGPoint
        var anchor: SpanAnchor?
        var neighbours: [CGRect] = []
        /// Whether the window is still at `current`, and the windows a snap may move with it. Nil until first read.
        var around: SnapPreviewContext?
        /// Window snapshot or app icon, per `PreviewSettings.style`.
        var image: CGImage?
        /// Pointing labels carry the "click to add columns" hint this session.
        let hint: Bool
        /// The cursor reached the grid at least once (counts toward the hint's limit).
        var pointed = false
        var targetFrame: CGRect?
        /// Keyboard selection; overrides the cursor while set.
        var nav: NavState?
        /// Cursor position at the last nav key.
        var navCursor: CGPoint?
        /// Last label posted to VoiceOver, so unchanged selections aren't re-announced.
        var announced: String?
        /// Background preview context tasks (neighbour frames, window snapshot); cancelled when the session ends.
        var contextTasks: [Task<Void, Never>] = []
    }

    init(model: SettingsModel, store: SettingsStore) {
        self.model = model
        self.store = store
        self.engine = SelectionEngine(ring: model.settings.ring)
        WindowTopology.registerQualifiedFamilies(in: model.settings)
        let topology = WindowTopology.system()
        let displays = DisplayService(settings: { [unowned model] in model.settings }, initialTopology: topology)
        self.displays = displays
        let presenter = WindowPresenter(model: model, displays: displays.displays)
        self.presenter = presenter
        let windows = WindowService(mutationContext: WindowMutationContext(initialTopology: topology))
        self.windows = windows
        self.executor = CommandExecutor(model: model, displays: displays, windows: windows,
                                        presenter: presenter, store: store)
        displays.onWillChange = { [weak windows] in windows?.mutationContext.invalidateTopology() }
        displays.onChange = { [weak self] in self?.displaysChanged() }
        displays.onScreenParametersChange = { [weak self] in
            self?.executor.splitWatcher.contextsChanged(spaceNotification: false)
        }
        model.onChange = { [weak self] in self?.settingsChanged($0) }
        configureSettingsIO()
        // Shortcut recorders need raw keys: pause the trigger and hotkeys while one is recording.
        recorderObserver = NotificationCenter.default.addObserver(
            forName: .tesseraRecorderActive, object: nil, queue: .main
        ) { [weak self] note in
            let active = note.userInfo?["active"] as? Bool ?? false
            MainActor.assumeIsolated { self?.setRecording(active) }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.updateFrontmostExcluded()
                self?.executor.splitWatcher.armFocusedSoon()  // catches windows the person lined up by hand
            }
        }
        executor.splitWatcher.onSpaceChange = { [weak self] in self?.workspaceChanged() }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            wakeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.displaysChanged() }
            })
        }
        keyboardLayoutObserver = NotificationCenter.default.addObserver(
            forName: .tesseraKeyboardLayoutChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.input?.updateColumnKeys(KeyNames.columnKeys) }
        }
        previewObserver = NotificationCenter.default.addObserver(
            forName: .tesseraPreviewOverlay, object: nil, queue: .main
        ) { [weak self] note in
            let shortcut = note.userInfo?["shortcut"] as? Bool ?? false
            MainActor.assumeIsolated { self?.showOverlaySample(shortcut: shortcut) }
        }
        executor.splitWatcher.onLearned = { [weak self] in self?.showHUD($0) }
    }

    private var recorderObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    private var wakeObservers: [NSObjectProtocol] = []
    private var keyboardLayoutObserver: NSObjectProtocol?
    private var previewObserver: NSObjectProtocol?
    private var isRecording = false
    private var sampleTask: Task<Void, Never>?

    var allowsWindowDrags: Bool {
        session == nil && input?.userSessionActive == true && !isRecording && !model.isReplacingSettings
    }

    func stopSample() { sampleTask?.cancel() }

    /// Shows the real overlay under the mouse with the configured right direction selected.
    /// A real session takes precedence over the sample.
    private func showOverlaySample(shortcut: Bool = false) {
        guard session == nil else { return }
        sampleTask?.cancel()
        overlay.hide()
        overlay.hideHUD()
        shortcutReceipt.hide()
        if shortcut {
            shortcutReceipt.show(title: "Right half", action: .rightHalf, settings: model.settings)
            return
        }
        let all = displays.displays
        guard let display = all.display(at: NSEvent.mouseLocation) ?? all.first else { return }
        let origin = CGPoint(x: display.visibleFrame.midX, y: display.visibleFrame.midY)
        let settings = model.settings
        let reduceMotion = OverlayAccessibility.shared.reduceMotion
        overlay.show(origin: origin, displays: all, ring: settings.ring, theme: settings.activeTheme,
                     reduceMotion: reduceMotion)
        let action = settings.ring.sampleAction
        let selection = Selection.wedge(index: 2, action: action)
        let left = GridGeometry.frame(for: .leftHalf, display: display, current: .zero)
        let current = left.insetBy(dx: min(60, left.width * 0.15), dy: min(80, left.height * 0.15))
        let target = GridGeometry.frame(for: action, display: display, current: current)
        let nearby = SnapSurroundings(current: current, nearby: [GridGeometry.frame(for: .rightHalf, display: display, current: .zero)],
                                      on: display)
        let layers = PreviewModel.layers(
            PreviewInput(target: target, current: current, neighbours: [],
                         neighbourGoals: nearby.neighbourGoals(for: target, displays: [display]), selection: selection,
                         reduceMotion: reduceMotion),
            settings: settings.preview)
        let sampleImage: CGImage? = if settings.preview.style == .appIcon {
            {
                var rect = CGRect(x: 0, y: 0, width: 256, height: 256)
                return NSApp.applicationIconImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
            }()
        } else { nil }
        overlay.update(selection: selection, layers: layers, image: sampleImage, displays: all,
                       pointMode: false, cancelling: false, reduceMotion: reduceMotion)
        sampleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self, self.session == nil else { return }
            self.overlay.hide()
        }
    }

    /// Excluded apps get their keys untouched: the tap neither opens the ring nor fires hotkeys there.
    private func updateFrontmostExcluded() {
        let excluded = frontmostIsExcluded
        let targetExcluded = isExcluded(session?.target?.bundleID)
        input?.setFrontmostExcluded(excluded)
        if (targetExcluded || excluded), session != nil { input?.abortSession() }
        if excluded || targetExcluded { cancelSession(markHint: false) }
    }

    private var frontmostIsExcluded: Bool {
        !model.settings.excludedBundleIDs.isEmpty && isExcluded(NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    private func isExcluded(_ bundle: String?) -> Bool {
        bundle.map(model.settings.excludedBundleIDs.contains) ?? false
    }

    private func allowsRingTarget(_ window: WindowRef?) -> Bool {
        input?.userSessionActive != false && !isRecording && !model.isReplacingSettings
            && !isExcluded(window?.bundleID) && !frontmostIsExcluded
    }

    private func setRecording(_ active: Bool) {
        isRecording = active
        if active {
            drags.cancel()
            input?.abortSession()
            cancelSession(markHint: false)
        }
        applyInputConfig()
    }

    /// Pushes trigger + hotkeys to the tap; an empty chord never opens while a recorder is active.
    private func applyInputConfig() {
        let s = model.settings
        input?.updateChord(isRecording ? TriggerChord(keyCodes: []) : s.trigger)
        input?.updateHotkeys(isRecording || !s.hotkeysEnabled ? [] : s.usableHotkeys, ringKeyNavigation: s.ringKeyNavigation)
        updateFrontmostExcluded()
    }

    /// Starts the event tap. Returns false when Accessibility is missing or the tap can't be created.
    @discardableResult
    func start() -> Bool {
        guard input == nil else { return true }
        guard Permissions.isAccessibilityTrusted else { return false }
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let pendingOutputs = OSAllocatedUnfairLock(initialState: [(output: TriggerOutput, epoch: Int)]())
        let settings = model.settings
        let chord = isRecording ? TriggerChord(keyCodes: []) : settings.trigger
        let generation = inputGeneration
        let service = InputService(chord: chord, onPermissionLost: { [weak self] in
            Task { @MainActor in
                guard let self, self.inputGeneration == generation else { return }
                self.onPermissionLost?()
            }
        }, onSessionChange: { [weak self] in
            guard let self, inputGeneration == generation else { return }
            drags.cancel()
            cancelSession(markHint: false)
            updateFrontmostExcluded()
        }, onEscape: drags.escape) { [cancellation = drags.cancellation] output, epoch in
            // The Ring opening ends any drag, even one whose release is already on its way.
            if case .open = output { cancellation.bump() }
            let shouldWake = pendingOutputs.withLock { pending in
                pending.append((output, epoch))
                return pending.count == 1
            }
            if shouldWake { continuation.yield(()) }
        }
        service.updatePrimaryHeight(DisplayService.primaryHeight)
        service.updateHotkeys(!isRecording && settings.hotkeysEnabled ? settings.usableHotkeys : [],
                              ringKeyNavigation: settings.ringKeyNavigation)
        service.updateColumnKeys(KeyNames.columnKeys)
        service.setFrontmostExcluded(frontmostIsExcluded)
        guard service.start() else {
            continuation.finish()
            log.error("event tap could not be created")
            return false
        }
        input = service
        deskRecorder?.resume()
        inputContinuation = continuation
        drags.update(isReady: true)
        updateFrontmostExcluded()
        // One consumer keeps outputs strictly ordered even across awaits.
        inputTask = Task { [weak self] in
            for await _ in stream {
                let batch = pendingOutputs.withLock { pending in
                    let batch = pending
                    pending = []
                    return batch
                }
                for (index, item) in batch.enumerated() {
                    guard let self, !Task.isCancelled, self.inputGeneration == generation else { return }
                    guard service.inputEpoch == item.epoch else { continue }
                    let present = index + 1 == batch.count || !item.output.canSkipPresentation(before: batch[index + 1].output)
                    await self.handle(item.output, inputGeneration: generation, epoch: item.epoch, present: present)
                }
            }
        }
        // Defer background split monitoring and restoration until after the event tap is live and startup finishes.
        guard !monitoringStarted else { return true }
        postStartTask?.cancel()
        postStartTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, self.inputGeneration == generation, self.input != nil else { return }
            self.monitoringStarted = true
            self.overlay.prewarm(displays: self.displays.displays)
            self.shortcutReceipt.prewarm()
            self.executor.splitWatcher.startPostLaunchMonitoring()
            self.executor.splitWatcher.armSoon()  // reflow works from launch, not only after a Tile
            self.executor.splitWatcher.scheduleRestoration()  // restore groups remembered for each display and Space
        }
        return true
    }

    /// Restarts only the event tap (e.g. after a transient permission-lost callback while trust is already back),
    /// keeping split watchers and desk memory intact.
    @discardableResult
    func restartTap() -> Bool {
        inputGeneration += 1
        inputContinuation?.finish()
        inputContinuation = nil
        inputTask?.cancel()
        inputTask = nil
        input?.stop()
        input = nil
        cancelSession(markHint: false)
        return start()
    }

    func stop() {
        monitoringStarted = false
        inputGeneration += 1
        postStartTask?.cancel()
        postStartTask = nil
        inputContinuation?.finish()
        inputContinuation = nil
        inputTask?.cancel()
        inputTask = nil
        input?.stop()
        input = nil
        deskRecorder?.stop()
        drags.update(isReady: false)
        executor.splitWatcher.stop()  // its AX observers too; `start()` arms them again
        cancelSession(markHint: false)
    }

    func undoLast() { Task { await run(.undo, source: .menu) } }
    var isRingOpen: Bool { session != nil }

    /// Runs a command through the bridge. The HUD shows a failure, and any message a success carries
    /// ("5 columns", "Already on that display"): a hotkey has no other way to tell the user what happened.
    func run(_ command: Command, source: CommandSource) async {
        let hotkey = source == .hotkey
        if hotkey { hotkeyFeedbackGeneration += 1; shortcutReceipt.hide() }
        let feedbackGeneration = hotkeyFeedbackGeneration
        let result = await CommandBridge.execute(command, source: source)
        if hotkey, feedbackGeneration != hotkeyFeedbackGeneration { return }
        if !result.ok, command.hasPrivateFailure {
            log.notice("command failed: \(result.message ?? "?", privacy: .private)")
        } else if !result.ok { log.notice("command failed: \(result.message ?? "?", privacy: .public)") }
        // The newer command reports for itself.
        if result.superseded == true { return }
        // The receipt is narrower than the message panel, which takes anything longer.
        let fits = (result.message?.count ?? 0) <= 60
        if hotkey, fits, result.ok, model.settings.showHUD, session == nil, ![.openSettings, .explain].contains(command) {
            let title = result.message ?? command.summary
            let action: WindowAction? = if case let .apply(.action(value), _) = command { value }
                else { WindowAction.allCases.first { $0.displayName == title.components(separatedBy: " · ")[0] } }
            overlay.hideHUD()
            shortcutReceipt.show(title: title, action: action, settings: model.settings)
            return
        }
        if let message = result.ok ? result.message : (result.message ?? "Command failed") {
            showHUD(message, always: !result.ok)
        }
    }

    /// Every HUD message goes through here, so the "Show messages" switch covers them all, except `always` ones
    /// the person must see (failures, such as a move that didn't happen or settings that couldn't be saved).
    func showHUD(_ text: String, always: Bool = false) {
        let s = model.settings
        guard s.showHUD || always else { return }
        shortcutReceipt.hide()
        overlay.showHUD(text, position: s.hudPosition, seconds: s.hudSeconds, appearance: s.appearance)
    }

    // MARK: - Trigger outputs

    private func handle(_ output: TriggerOutput, inputGeneration generation: Int, epoch: Int, present: Bool) async {
        switch output {
        case let .open(origin, time): open(at: origin, time: time, inputGeneration: generation)
        case let .move(point, physical, time):
            guard var s = session else { return }
            s.cursor = physical ?? point
            s.stroke.move(to: point, at: time, ring: engine.ring)
            s.pointerTime = time
            // The mouse takes selection back only when it can select something itself.
            let ring = model.settings.ring
            if ring.directions || ring.pointing, let from = s.navCursor,
               hypot(point.x - from.x, point.y - from.y) >= Self.navReleaseDistance {
                s.nav = nil
                s.navCursor = nil
            }
            session = s
            refreshSelection(present: present)
            schedulePointingDwell()
        case let .anchor(point):
            // The tap still swallows the click while the ring is open, so a disabled gesture clicks nothing.
            let ring = engine.ring
            guard ring.clickToSpan, ring.pointing, var s = session, s.nav == nil,
                  let anchor = engine.anchor(at: point, displays: s.displays) else { return }
            if point != s.cursor {
                let from = s.stroke.cursor
                let translated = CGPoint(x: from.x + (point.x - s.cursor.x), y: from.y + (point.y - s.cursor.y))
                s.stroke.move(to: translated, at: s.pointerTime, ring: ring)
            }
            guard s.stroke.distance >= ring.flickDistance || s.stroke.isPointing(at: s.pointerTime, ring: ring)
            else { return }
            s.stroke.beginPointing()
            s.anchor = anchor
            s.cursor = point
            session = s
            refreshSelection()
        case let .step(delta):
            // Scroll only; the ring's = and − keys go through `navigate` and stay available.
            if model.settings.ring.scrollChangesColumns { step(delta) }
        case .apply: apply(allowTapToTile: true)
        case let .release(time):
            session?.pointerTime = time
            refreshSelection(present: false)
            apply(allowTapToTile: true)
        case .cancel: cancelSession()
        case let .nav(key): await navigate(key)
        case let .command(command):
            // Not awaited: a command can glide a window for up to a second, and this loop is the only
            // consumer of trigger outputs. Awaiting it would hold up the next ring open or hotkey.
            Task {
                guard inputGeneration == generation, input?.inputEpoch == epoch, model.settings.hotkeysEnabled,
                      allowsRingTarget(nil) else { return }
                await run(command, source: .hotkey)
            }
        }
    }

    /// Draws the ring the moment the trigger fires. The front window is looked up in parallel: an
    /// Accessibility round trip to the front app can take tens of milliseconds, and nothing on screen, nor any
    /// mouse move, waits for it.
    private func open(at origin: CGPoint, time: TimeInterval, inputGeneration generation: Int) {
        hotkeyFeedbackGeneration += 1
        shortcutReceipt.hide()
        overlay.hideHUD()
        drags.cancel()
        // A running sample is left to its own timer: after a successful open it finds a session and does
        // nothing; after an aborted open it still hides the sample panels.
        cancelSession()
        // Every early return closes the tap's ring too, so nav keys and clicks aren't swallowed invisibly.
        let front = NSWorkspace.shared.frontmostApplication
        guard inputGeneration == generation, Permissions.isAccessibilityTrusted, !model.isReplacingSettings,
              !isRecording, !isExcluded(front?.bundleIdentifier) else { input?.abortSession(); return }
        let frontPID = front?.processIdentifier
        sessionCounter += 1
        let id = sessionCounter
        let mutationTicket = windows.mutationContext.capture()
        let lookup = Task { [weak self, windows] () -> FrontWindowLookup in
            guard let self, !Task.isCancelled, inputGeneration == generation, allowsRingTarget(nil) else { return .cancelled }
            let window = await windows.frontmostWindow()
            guard !Task.isCancelled, inputGeneration == generation, allowsRingTarget(window) else { return .cancelled }
            guard let window else { return .unavailable }
            // Allow focused non-activating / accessory utility windows even when AppKit reports a regular app as frontmost.
            let targetIsAccessory = NSRunningApplication(processIdentifier: window.pid)?.activationPolicy != .regular
            guard targetIsAccessory || frontPID == nil || frontPID == window.pid else { return .cancelled }
            let frame = await windows.frame(of: window)
            guard !Task.isCancelled, inputGeneration == generation, allowsRingTarget(window) else { return .cancelled }
            return .found((window, frame))
        }
        let all = displays.displays
        // AppKit's screens can lag CG's for a moment after a display change: wait until they agree.
        guard !all.isEmpty, all.allSatisfy({ mutationTicket.topology.contains($0) }) else {
            lookup.cancel(); input?.abortSession(); showHUD("Displays are changing; try again"); return
        }
        let reduceMotion = OverlayAccessibility.shared.reduceMotion
        session = Session(id: id, mutationTicket: mutationTicket, origin: origin, lookup: lookup,
                          reduceMotion: reduceMotion,
                          grid: RingColumnDraft(displays: all), stroke: RingStroke(origin: origin, at: time),
                          pointerTime: time, cursor: origin, hint: model.settings.ring.pointingHintDue)
        overlay.show(origin: origin, displays: all, ring: model.settings.ring, theme: model.settings.activeTheme,
                     reduceMotion: reduceMotion)
        refreshSelection()  // the cursor starts in the middle: show the cancel mark lit
        Task {
            let result = await lookup.value
            guard inputGeneration == generation, session?.id == id else { return }
            switch result {
            case let .found(found) where allowsRingTarget(found.window):
                session?.target = found.window
                session?.current = found.frame
                refreshSelection()  // the centre layout and the "from" outline need the window's frame
                loadContext(for: id, target: found.window)
            case .unavailable where allowsRingTarget(nil):
                guard let s = session else { return }
                if canContinueWithoutFrontWindow(s) {
                    session?.frontWindowUnavailable = true
                } else {
                    cancelForNoFrontWindow()
                }
            default:
                input?.abortSession()
                cancelSession(markHint: false)
            }
        }
    }

    /// Neighbour frames and the snapshot load concurrently; late results are dropped if the session changed.
    private func loadContext(for id: Int, target: WindowRef) {
        guard allowsPreview(for: id, target: target), let s = session else { return }
        let preview = model.settings.preview
        let height = s.mutationTicket.topology.primaryHeight
        if preview.showNeighbours {
            let task = Task {
                guard allowsPreview(for: id, target: target) else { return }
                let frames = await windows.neighbourFrames(excluding: target, primaryHeight: height)
                guard !Task.isCancelled, allowsPreview(for: id, target: target) else { return }
                session?.neighbours = frames
                refreshSelection()
            }
            session?.contextTasks.append(task)
        }
        if let current = s.current {
            let follower = SnapPreviewFollower(executor, window: target, current: current, displays: s.displays,
                                               ticket: s.mutationTicket, preview: preview) { [weak self] around in
                guard let self, allowsPreview(for: id, target: target) else { return }
                session?.around = around
                refreshSelection()
            }
            session?.contextTasks.append(Task { await follower.run() })
        }
        switch preview.style {
        case .tint:
            break
        case .appIcon:
            session?.image = appIcon(for: target.pid)
            refreshSelection()
        case .snapshot:
            guard Permissions.isScreenCaptureAllowed, let windowID = target.windowID else { break }
            let task = Task { [weak self] in
                guard let thumbnails = self?.thumbnails, self?.allowsPreview(for: id, target: target) == true else { return }
                let image = await thumbnails.snapshot(windowID: windowID) { [weak self] in
                    self?.allowsPreview(for: id, target: target) == true
                }
                guard !Task.isCancelled, let self, allowsPreview(for: id, target: target) else { return }
                session?.image = image
                refreshSelection()
            }
            session?.contextTasks.append(task)
        }
    }

    func appIcon(for pid: pid_t) -> CGImage? {
        guard let app = NSRunningApplication(processIdentifier: pid) else { return nil }
        let key = app.launchDate.map { IconKey(pid: pid, launch: $0) }
        if let key, let image = appIcons[key] { return image }
        // A nil rect picks the 32 pt representation, which blurs at preview size.
        var rect = CGRect(x: 0, y: 0, width: 256, height: 256)
        guard let image = app.icon?.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        if let key {
            if appIcons.count >= 32 { appIcons.removeAll(keepingCapacity: true) }
            appIcons[key] = image
        }
        return image
    }

    private func allowsPreview(for id: Int, target: WindowRef) -> Bool {
        session?.id == id && allowsRingTarget(target)
    }

    /// Ring keyboard navigation (M2 spec §3). The first nav key starts at the window's display and column.
    private func navigate(_ key: NavKey) async {
        if key == .apply {
            apply(allowTapToTile: false)
            return
        }
        // Adjusting column density with `=` / `-` while pointing stays in pointer mode and edits the hovered display,
        // matching scroll-wheel behaviour and allowing column-only edits with no front window.
        if (key == .columnsPlus || key == .columnsMinus), session?.nav == nil {
            step(key == .columnsPlus ? 1 : -1)
            return
        }
        guard var s = session, allowsRingTarget(s.target) else { return }
        if s.nav == nil, s.target == nil {
            let result = await s.lookup.value
            guard var current = session, current.id == s.id else { return }
            switch result {
            case let .found(found) where allowsRingTarget(found.window):
                current.target = found.window
                current.current = found.frame
                s = current
            case .unavailable:
                cancelForNoFrontWindow()
                return
            default:
                return
            }
        }
        if s.nav == nil { s.nav = KeyNavigator.start(windowFrame: s.current, displays: s.displays) }
        s.navCursor = s.stroke.cursor
        session = s
        switch key {
        case .columnsPlus: step(1); return
        case .columnsMinus: step(-1); return
        default:
            if let nav = s.nav { session?.nav = KeyNavigator.reduce(nav, key, displays: s.displays) }
        }
        refreshSelection()
    }

    private func refreshSelection(present: Bool = true) {
        guard var s = session else { return }
        let settings = model.settings  // one copy per mouse move, not one per field
        let selection: Selection
        if let nav = s.nav {
            selection = KeyNavigator.selection(nav, displays: s.displays)
        } else {
            selection = engine.select(stroke: s.stroke, cursor: s.cursor, displays: s.displays,
                                      anchor: s.anchor, at: s.pointerTime)
            if case .span = selection { s.pointed = true }
        }
        let spanDisplay: DisplayContext?
        if case let .span(id, _) = selection {
            spanDisplay = s.displays.first { $0.id == id }
        } else {
            spanDisplay = nil
        }
        let portrait = spanDisplay?.range.isPortrait ?? false
        let frame = targetFrame(for: selection, in: s)
        s.targetFrame = frame
        s.selection = selection
        // Any real move ends the tap, even when no gesture is on to turn it into a selection.
        if selection != .none || s.stroke.distance > SelectionEngine.jitterTolerance {
            s.leftDeadZone = true
        }
        if s.frontWindowUnavailable, !canContinueWithoutFrontWindow(s) {
            cancelForNoFrontWindow()
            return
        }
        session = s
        guard present else { return }
        var pointMode = false
        if case .span = selection { pointMode = true }
        let cancelling = s.nav == nil && s.anchor == nil
            && s.stroke.distance < settings.ring.cancelRadius
        let tapToTile = canTapToTile(s)
        // Announcing is an accessibility round trip; only do it when someone can hear it.
        if settings.announceSelection {
            let announcement: String? = if let frame {
                PreviewModel.label(for: selection, frame: frame, portrait: portrait)
            } else {
                RingFeedback.make(selection: selection, ring: settings.ring, keyboard: s.nav != nil,
                                  keyboardEnabled: settings.ringKeyNavigation, tapToTile: tapToTile,
                                  cancelling: cancelling && s.leftDeadZone, portrait: portrait).title
            }
            if let announcement, announcement != s.announced {
                s.announced = announcement
                if NSWorkspace.shared.isVoiceOverEnabled { VoiceOverAnnouncement.post(announcement) }
            }
        }
        session = s
        let neighbourGoals = if let frame, let around = s.around {
            executor.previewedNeighbours(for: frame, in: around, displays: s.displays, changed: s.grid.changedDisplays)
        } else { [CGRect]() }
        let layers = frame.map {
            PreviewModel.layers(
                PreviewInput(target: $0, current: s.around?.isInPlace == false ? nil : s.current, neighbours: s.neighbours,
                             neighbourGoals: neighbourGoals, selection: selection, reduceMotion: s.reduceMotion, portrait: portrait),
                settings: settings.preview, hint: s.hint && s.nav == nil // clicks span columns; keys don't
            )
        }
        overlay.update(selection: selection, layers: layers, image: s.image,
                       displays: s.displays, pointMode: pointMode, cancelling: cancelling,
                       keyboard: s.nav != nil, keyboardEnabled: settings.ringKeyNavigation,
                       tapToTile: tapToTile, hasMoved: s.leftDeadZone, reduceMotion: s.reduceMotion)
    }

    private func schedulePointingDwell() {
        guard pointingDwellTask == nil, let s = session, s.nav == nil,
              s.stroke.pointingDeadline(ring: engine.ring) != nil else { return }
        let id = s.id
        pointingDwellTask = Task { [weak self] in
            while let self, let s = session, s.id == id, s.nav == nil,
                  let deadline = s.stroke.pointingDeadline(ring: engine.ring) {
                let now = Double(DispatchTime.now().uptimeNanoseconds) / 1e9
                if deadline <= now {
                    session?.pointerTime = now
                    refreshSelection()
                    break
                }
                do { try await Task.sleep(for: .seconds(deadline - now)) } catch { return }
            }
            if self?.session?.id == id { self?.pointingDwellTask = nil }
        }
    }

    private func targetFrame(for selection: Selection, in s: Session) -> CGRect? {
        switch selection {
        case .none:
            return nil
        case let .wedge(_, action):
            // Flicks act on the display where the ring opened.
            guard let display = s.displays.display(at: s.origin)
                ?? s.displays.first else { return nil }
            return GridGeometry.frame(for: action, display: display, current: s.current ?? .zero)
        case let .span(id, span):
            guard let display = s.displays.first(where: { $0.id == id }) else { return nil }
            return GridGeometry.frame(for: span, display: display)
        }
    }

    /// Column count ±1 on the keyboard-selected display, else the one under the cursor.
    private func step(_ delta: Int) {
        guard var s = session, allowsRingTarget(s.target) else { return }
        let ordered = DisplayResolver.ordered(s.displays)
        let navDisplay = s.nav.flatMap { ordered.indices.contains($0.displayIndex) ? ordered[$0.displayIndex] : nil }
        guard let display = navDisplay ?? s.displays.display(at: s.cursor) else { return }
        guard !display.id.hasTransientStorageKey else {
            showHUD(CommandExecutor.ambiguousDisplayColumnsMessage, always: true)
            return
        }
        guard s.grid.step(delta, on: display.id) else { return }
        s.anchor = nil
        if let nav = s.nav {
            s.nav = KeyNavigator.reduce(nav, delta > 0 ? .columnsPlus : .columnsMinus, displays: s.displays)
        }
        session = s
        refreshSelection()
    }

    private func canTapToTile(_ s: Session) -> Bool {
        s.selection == .none && !s.leftDeadZone && s.grid.changedDisplays.isEmpty && model.settings.ring.tapTilesWindows
    }

    private func canContinueWithoutFrontWindow(_ s: Session) -> Bool {
        canTapToTile(s) || !s.grid.changedDisplays.isEmpty
    }

    private func apply(allowTapToTile: Bool) {
        guard var s = session else { return }
        let changed = s.grid.changedDisplays
        guard allowsRingTarget(s.target), s.selection != .none || !s.leftDeadZone || !changed.isEmpty else {
            cancelSession(markHint: false)
            return
        }
        let generation = inputGeneration
        let epoch = input?.inputEpoch
        // A chord tap can tile, but Return without a keyboard selection never does.
        let tiles = allowTapToTile && canTapToTile(s)
        if s.frontWindowUnavailable, !tiles, changed.isEmpty {
            cancelForNoFrontWindow()
            return
        }
        end(s)
        if !changed.isEmpty {
            let context = windows.mutationContext
            guard context.isCurrent(s.mutationTicket, on: changed, refreshSpaces: true) else {
                s.lookup.cancel()
                return
            }
            model.settings.displayOverrides = s.grid.applying(to: model.settings.displayOverrides)
            guard let updated = context.acceptingLayoutChange(s.mutationTicket, on: changed) else {
                s.lookup.cancel()
                return
            }
            s.mutationTicket = updated
        }
        if tiles {
            s.lookup.cancel()
            Task {
                guard inputGeneration == generation, input?.inputEpoch == epoch, allowsRingTarget(s.target) else { return }
                await WindowMutationScope.$ticket.withValue(s.mutationTicket) {
                    await run(.tileWindows(display: .cursor), source: .ring)
                }
            }
            return
        }
        guard s.targetFrame != nil else { s.lookup.cancel(); return }
        let released = Date()
        // Not awaited: a glide must never hold up the next ring or hotkey.
        Task {
            await WindowMutationScope.$ticket.withValue(s.mutationTicket) {
                await applyReleased(s, at: released, inputGeneration: generation, epoch: epoch)
            }
        }
    }

    private func applyReleased(_ s: Session, at released: Date, inputGeneration generation: Int, epoch: Int?) async {
        var resolved = s
        if resolved.target == nil {
            switch await s.lookup.value {
            case let .found(found):
                resolved.target = found.window
                resolved.current = found.frame
                resolved.targetFrame = targetFrame(for: s.selection, in: resolved)  // centre needs the size
            case .unavailable: break
            case .cancelled: return
            }
        }
        guard inputGeneration == generation, input?.inputEpoch == epoch, allowsRingTarget(resolved.target) else { return }
        guard let target = resolved.target, let frame = resolved.targetFrame else {
            await reportNoFrontWindow(for: s.id, inputGeneration: generation)
            return
        }
        let began = Date()
        let finished = Diagnostics.begin(.ringSnap)
        let result = await executor.place(target, current: resolved.current, goal: frame, source: .ring)
        finished(result.diagnosticOutcome)
        await executor.reportSnap(target, result, goal: frame, began: began, source: .ring, asked: released)
        if case let .failed(reason) = result, inputGeneration == generation, allowsRingTarget(target) {
            log.notice("apply failed for \(target.bundleID ?? "?", privacy: .public): \(reason, privacy: .public)")
            showHUD(WindowService.isSpecific(reason) ? reason : "Can’t move this window", always: true)
        }
    }

    private func cancelForNoFrontWindow() {
        guard let id = session?.id else { return }
        let generation = inputGeneration
        input?.abortSession()
        cancelSession(markHint: false)
        Task { await reportNoFrontWindow(for: id, inputGeneration: generation) }
    }

    private func reportNoFrontWindow(for id: Int, inputGeneration generation: Int) async {
        let message = await windows.whyNoWindow(nil) ?? CommandExecutor.noWindowMessage
        if inputGeneration == generation, sessionCounter == id, allowsRingTarget(nil) {
            showHUD(message, always: true)
        }
    }

    func cancelSessionBeforeImport() {
        drags.cancel()
        input?.abortSession()
        cancelSession(markHint: false)
    }

    private func cancelSession(markHint: Bool = true) {
        guard let s = session else { return }
        s.lookup.cancel()
        end(s, markHint: markHint)
    }

    /// Closes the session. Doesn't cancel the window lookup: `apply` may still need its result.
    private func end(_ s: Session, markHint: Bool = true) {
        for task in s.contextTasks { task.cancel() }
        session = nil
        pointingDwellTask?.cancel()
        pointingDwellTask = nil
        overlay.hide()
        if markHint, s.hint, s.pointed {
            model.settings.ring.pointingHintsSeen = (model.settings.ring.pointingHintsSeen ?? 0) + 1
        }
    }

    // MARK: - Changes

    private func displaysChanged() {
        input?.updatePrimaryHeight(DisplayService.primaryHeight, cancelSelection: true)
        ScreenNames.refresh()  // waking posts no screen notification for it to hear itself
        presenter.updateDisplays(displays.displays)
        deskRecorder?.displaysChanged()
        drags.cancel()
        cancelSession(markHint: false) // spec §7: display unplugged mid-session
    }

    /// A Space switch on a display the ring is working on drops the ring: its move belongs to the Space it opened on.
    private func workspaceChanged() {
        drags.cancel()
        guard let s = session else { return }
        let points = [s.origin, s.cursor] + (s.current.map { [CGPoint(x: $0.midX, y: $0.midY)] } ?? [])
        let keys = Set(s.displays.filter { display in points.contains(where: { display.frame.contains($0) }) }
            .map(\.id.storageKey))
        guard !windows.mutationContext.isCurrent(s.mutationTicket, on: keys, refreshSpaces: true) else { return }
        input?.abortSession()
        cancelSession()
    }

    private func settingsChanged(_ settings: TesseraSettings) {
        if engine.ring != settings.ring { engine = SelectionEngine(ring: settings.ring) }
        executor.splitWatcher.configurationChanged(settings)
        applyInputConfig()
        drags.update(isReady: input != nil)
        displays.refreshForSettingsChange()
        presenter.updateDisplays(displays.displays)
        presenter.updateSettingsWindowLevel()
        deskRecorder?.settingsChanged()
        onSettingsChange?(settings)
        if !model.isReplacingSettings { scheduleSave(settings) }
    }
}
