import AppKit
import os
import TesseraCore

/// Puts a coach step on screen: a mouse-transparent dim with spotlight cut-outs (full presentation only) and a
/// clickable card beside the spotlight. One dim panel and one card panel, moved to the event's display each time:
/// the coach shows on one display at a time.
///
/// Shown on its own (`keyable == false`) the card never becomes key and never swallows a key; it reports `onClose`
/// on Esc, on any other key unless the step waits for a drag, when another app activates, or after 12 s untouched on
/// the first step (60 s on a step that waits for a drag). Opened on request it becomes key, and Esc or another app
/// activating reports `onClose`. On a step that waits for a drag only Esc closes it (besides its buttons): the drag itself may activate another app. The owner
/// decides when to `dismiss()`. Fades stay under Reduce Motion (a cross-fade isn't motion); the seam's pulse doesn't.
@MainActor
final class CoachController {
    var onAction: ((CoachAction) -> Void)?
    var onClose: (() -> Void)?
    /// -1 earlier, +1 later.
    var onBrowse: ((Int) -> Void)?
    var onDontShow: (() -> Void)?
    private(set) var isShowing = false

    /// Panels and views are allocated lazily on first presentation so startup `wireHelp` creates zero AppKit windows.
    private var dimView: CoachDimView?
    private var dimPanel: NSPanel?
    private var cardPanel: CoachCardPanel?
    private var hosting: CoachHostingView?
    private var keyable = false
    /// The app that was front before an on-request card took key; given the keyboard back on dismiss.
    private var previousPID: pid_t?
    private struct WatchTokens {
        var keyMonitor: Any?
        var activationObserver: NSObjectProtocol?
        var autoClose: Task<Void, Never>?
    }
    /// Transfers exclusive ownership of AppKit observer tokens to the main actor during `nonisolated deinit`.
    private final class TeardownBox: @unchecked Sendable {
        let keyMonitor: Any?
        let activationObserver: NSObjectProtocol?

        init(keyMonitor: Any?, activationObserver: NSObjectProtocol?) {
            self.keyMonitor = keyMonitor
            self.activationObserver = activationObserver
        }

        @MainActor func release() {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        }
    }
    private let watchTokens = OSAllocatedUnfairLock<WatchTokens>(uncheckedState: WatchTokens())
    /// Bumped by every present and dismiss, so a late fade-out or watcher never acts on a newer presentation.
    private var generation = 0

    init() {}

    deinit {
        let tokens = watchTokens.withLockUnchecked { state -> WatchTokens in
            defer { state = WatchTokens() }
            return state
        }
        tokens.autoClose?.cancel()
        guard tokens.keyMonitor != nil || tokens.activationObserver != nil else { return }
        let box = TeardownBox(keyMonitor: tokens.keyMonitor, activationObserver: tokens.activationObserver)
        if Thread.isMainThread {
            MainActor.assumeIsolated { box.release() }
        } else {
            Task { @MainActor in box.release() }
        }
    }

    func present(step: CoachStep, index: Int, count: Int, event: HelpEvent, display: DisplayContext,
                 presentation: CoachPresentation, keyable: Bool, theme: Theme,
                 appearance: AppearanceMode = .system,
                 canBrowseEarlier: Bool = false, canBrowseLater: Bool = false,
                 showsJournalControls: Bool = false, showsDontShow: Bool = true) {
        stopWatching()
        generation += 1
        if isShowing, self.keyable, !keyable {
            // On request → on its own: drop key and give the keyboard back before the card stops being keyable.
            cardPanel?.orderOut(nil)
            restoreFocus()
        }
        if keyable, let front = NSWorkspace.shared.frontmostApplication?.processIdentifier,
           front != ProcessInfo.processInfo.processIdentifier {
            previousPID = front
        }
        isShowing = true
        self.keyable = keyable

        let seam = step.spotlight == .seam
            ? CoachGeometry.seam(event.frames, portrait: event.portrait, gap: CGFloat(display.profile.gap)) : nil
        let holes = (seam.map { [$0] } ?? event.frames)
            .map { $0.insetBy(dx: -CoachGeometry.inset, dy: -CoachGeometry.inset) }
        let target: CGRect
        if presentation == .full {
            target = Self.union(holes) ?? display.visibleFrame
            showDim(holes: holes, seam: seam, display: display, theme: theme, apps: event.apps)
        } else {
            target = Self.union(event.frames) ?? display.visibleFrame
            dimView?.clearAnimations()
            dimPanel?.orderOut(nil)
        }
        showCard(step: step, index: index, count: count, age: keyable ? CoachCopy.age(of: event.date) : nil,
                 target: target, display: display, appearance: appearance,
                 canBrowseEarlier: canBrowseEarlier, canBrowseLater: canBrowseLater,
                 showsJournalControls: showsJournalControls, showsDontShow: showsDontShow)
        if !keyable {
            // The card never takes key, so VoiceOver would not notice it: announce it instead.
            VoiceOverAnnouncement.post("\(step.title). \(step.body)")
        }
        watch(step: step, index: index)
    }

    /// `takenAway`: the Space, display or session went, so the panels leave at once and no app is brought forward.
    func dismiss(takenAway: Bool = false) {
        guard isShowing else { return }
        stopWatching()
        dimView?.clearAnimations()
        isShowing = false
        generation += 1
        let current = generation
        if takenAway { previousPID = nil } else if keyable { restoreFocus() }
        cardPanel?.ignoresMouseEvents = true  // a fading card takes no clicks
        let panels: [NSWindow] = [dimPanel, cardPanel].compactMap { $0 }.filter { $0.isVisible }
        if takenAway {
            for panel in panels { panel.orderOut(nil) }
            hosting?.removeFromSuperview()
            hosting = nil
            return
        }
        // Opened from Tessera's own window: give that the keyboard back now, not once the fade ends.
        if keyable, cardPanel?.isKeyWindow == true { NSApp.mainWindow?.makeKey() }
        Task { [weak self] in
            await NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                for panel in panels { panel.animator().alphaValue = 0 }
            }
            guard let self, self.generation == current else { return }
            for panel in panels { panel.orderOut(nil) }
            // Cards are rare: free the card's SwiftUI tree until the next one; showCard builds a fresh one.
            self.hosting?.removeFromSuperview()
            self.hosting = nil
        }
    }

    // MARK: Panels

    private func ensureDimPanel() -> (panel: NSPanel, view: CoachDimView) {
        if let dimPanel, let dimView { return (dimPanel, dimView) }
        let view = CoachDimView(frame: .zero)
        let panel = OverlayController.makePanel(frame: .zero)
        panel.level = .statusBar
        panel.contentView = view
        dimView = view
        dimPanel = panel
        return (panel, view)
    }

    private func ensureCardPanel() -> CoachCardPanel {
        if let cardPanel { return cardPanel }
        let panel = CoachCardPanel()
        panel.onCancel = { [weak self] in self?.onClose?() }
        panel.onHover = { [weak self] in self?.cancelAutoClose() }
        cardPanel = panel
        return panel
    }

    private func showDim(holes: [CGRect], seam: CGRect?, display: DisplayContext, theme: Theme, apps: [String]) {
        let (dimPanel, dimView) = ensureDimPanel()
        let frame = display.frame
        dimPanel.setFrame(frame, display: false)
        dimView.update(
            spotlights: holes.map { $0.offsetBy(dx: -frame.minX, dy: -frame.minY) },
            seamRect: seam?.offsetBy(dx: -frame.minX, dy: -frame.minY), outlined: seam == nil,
            dimColor: HexColor.cgColor(theme.dimHex, alpha: theme.preview.dimStrength),
            accent: HexColor.cgColor(theme.accentHex), description: CoachCopy.list(apps))
        fadeIn(dimPanel)
    }

    private func showCard(step: CoachStep, index: Int, count: Int, age: String?, target: CGRect, display: DisplayContext,
                          appearance: AppearanceMode, canBrowseEarlier: Bool, canBrowseLater: Bool,
                          showsJournalControls: Bool, showsDontShow: Bool) {
        let cardPanel = ensureCardPanel()
        let card = CoachCardView(
            step: step, index: index, count: count, age: age, keyable: keyable,
            canBrowseEarlier: canBrowseEarlier, canBrowseLater: canBrowseLater,
            showsJournalControls: showsJournalControls, showsDontShow: showsDontShow,
            onAction: { [weak self] in self?.onAction?($0) },
            onBrowse: { [weak self] in self?.onBrowse?($0) },
            onDontShow: { [weak self] in self?.onDontShow?() },
            onClose: { [weak self] in self?.onClose?() })
        cardPanel.applyStyle(appearance: appearance)
        let hosting: CoachHostingView
        if let existing = self.hosting {
            existing.rootView = card
            hosting = existing
        } else {
            hosting = CoachHostingView(rootView: card)
            cardPanel.contentView?.addSubview(hosting)
            self.hosting = hosting
        }
        let size = hosting.fittingSize
        let origin = CoachGeometry.cardOrigin(size: size, target: target, screen: display.visibleFrame)
        cardPanel.keyable = keyable
        cardPanel.ignoresMouseEvents = false
        cardPanel.setAccessibilityLabel(step.title)
        cardPanel.setFrame(CGRect(origin: origin, size: size), display: true)
        hosting.frame = CGRect(origin: .zero, size: size)
        cardPanel.invalidateShadow()
        fadeIn(cardPanel)
    }

    /// Orders the panel front (making the card key when opened on request) and fades it in unless already shown.
    private func fadeIn(_ panel: NSWindow) {
        if !panel.isVisible { panel.alphaValue = 0 }
        if let cardPanel, panel === cardPanel, keyable {
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.2
            panel.animator().alphaValue = 1
        }
    }

    /// Re-activates the app an on-request card took key from, unless the person has since moved to another app.
    private func restoreFocus() {
        defer { previousPID = nil }
        guard let previousPID else { return }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard front == previousPID || front == ProcessInfo.processInfo.processIdentifier else { return }
        NSRunningApplication(processIdentifier: previousPID)?.activate()
    }

    // MARK: Auto-close

    /// Observe-only watchers; nothing here consumes an event. Each closes only the presentation it was made for, and
    /// ignores the first 300 ms so the key or activation that brought the card up can't close it.
    private func watch(step: CoachStep, index: Int) {
        let current = generation
        let start = ContinuousClock.now
        let close: @MainActor () -> Void = { [weak self] in
            guard let self, self.isShowing, self.generation == current else { return }
            self.onClose?()
        }
        let settled: @MainActor () -> Bool = { ContinuousClock.now - start >= .milliseconds(300) }
        // A "try it" step waits for a drag, and clicking the window to drag can activate its app: only Esc, Skip or
        // the card's buttons close it. Esc is watched even on a card opened on request, which loses key on that click.
        let waits = step.waitsForLearn
        if !waits {
            // Opened on request: Tessera or the app it came from may be front. On its own: only the app that was front.
            let stays: Set<pid_t?> = keyable
                ? [ProcessInfo.processInfo.processIdentifier, previousPID]
                : [NSWorkspace.shared.frontmostApplication?.processIdentifier]
            let observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { note in
                let pid = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.processIdentifier
                MainActor.assumeIsolated {
                    if settled(), !stays.contains(pid) { close() }
                }
            }
            watchTokens.withLockUnchecked { $0.activationObserver = observer }
        }
        guard !keyable || waits else { return }
        let monitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            let escape = event.keyCode == KeyCodes.escape, repeated = event.isARepeat
            MainActor.assumeIsolated {
                if settled(), !repeated, escape || !waits { close() }
            }
        }
        watchTokens.withLockUnchecked { $0.keyMonitor = monitor }
        // The first step times out after 12 s; an auto-shown "try it" step after 60 s, so its dim can't linger.
        guard index == 0 || (waits && !keyable) else { return }
        let timeout = waits ? 60 : 12
        let task = Task {
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled else { return }
            close()
        }
        watchTokens.withLockUnchecked { $0.autoClose = task }
    }

    private func cancelAutoClose() {
        let task = watchTokens.withLockUnchecked { tokens -> Task<Void, Never>? in
            defer { tokens.autoClose = nil }
            return tokens.autoClose
        }
        task?.cancel()
    }

    private func stopWatching() {
        let tokens = watchTokens.withLockUnchecked { state -> WatchTokens in
            defer { state = WatchTokens() }
            return state
        }
        tokens.autoClose?.cancel()
        if let monitor = tokens.keyMonitor { NSEvent.removeMonitor(monitor) }
        if let observer = tokens.activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    }

    private static func union(_ rects: [CGRect]) -> CGRect? {
        rects.isEmpty ? nil : rects.dropFirst().reduce(rects[0]) { $0.union($1) }
    }
}
