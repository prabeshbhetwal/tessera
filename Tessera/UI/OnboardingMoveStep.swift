import AppKit
import SwiftUI
import TesseraCore

/// Setup's first real snap. The app delegate reports each window the person snaps (`CommandExecutor.onSnap`), so only a
/// window that really landed counts.
@MainActor @Observable
final class SetupSnap {
    enum Phase: Equatable {
        case waiting
        /// "is on the right"
        case worked(position: String)
        /// The snap landed on the frame the window already had.
        case alreadyThere(position: String)
        case undone
        case undoFailed(String)
    }

    private(set) var phase = Phase.waiting
    private(set) var isUndoing = false
    /// The move to undo, with the marker that undoes exactly that one.
    private(set) var move: HelpEvent?
    /// The window `move` moved.
    @ObservationIgnored private var movedWindow: AnyHashable?
    /// Another app has a window on screen to try it on.
    var hasWindow = true
    /// When the move page came up; nil while another page shows. A snap that began before it doesn't count.
    @ObservationIgnored var listeningSince: Date?
    /// Replaced by the native checks.
    @ObservationIgnored var lookForWindow = SetupSnap.otherWindowOnScreen
    /// Undoes one move and returns why it couldn't, or nil once it has.
    @ObservationIgnored var undo: ((HelpEvent) async -> String?)?
    @ObservationIgnored var onResult: (() -> Void)?

    var canUndo: Bool { move?.undoMarker != nil && !isUndoing }
    var didSnap: Bool {
        switch phase {
        case .worked, .undone, .undoFailed: true
        case .waiting, .alreadyThere: false
        }
    }

    func reset() {
        listeningSince = nil
        phase = .waiting
        move = nil
        movedWindow = nil
    }

    func record(_ event: HelpEvent, of window: AnyHashable, receipt: MoveReceipt, began: Date) {
        guard phase != .undone, let listeningSince, began >= listeningSince, event.source.isInteractive,
              case let .snapped(_, frame, _, _, _) = event.kind else { return }
        hasWindow = true
        let position = SnapPosition.phrase(for: frame, in: event.usable)
        if receipt.moved {
            move = event
            movedWindow = window
            move?.undoMarker = receipt.undoMarker
            phase = .worked(position: position)
            VoiceOverAnnouncement.post(Self.success(position))
        } else {
            // A repeat of the flick that worked: that success, and its Undo, still stand. Undo beside news of another
            // window would move the wrong one.
            if phase == .worked(position: position), movedWindow == window { return }
            move = nil
            phase = .alreadyThere(position: position)
            VoiceOverAnnouncement.post(Self.alreadyThere(position))
        }
        onResult?()
    }

    func undoMove() async {
        guard canUndo, let move, let undo else { return }
        isUndoing = true
        let failure = await undo(move)
        isUndoing = false
        // A snap made meanwhile is the newer news.
        guard self.move?.id == move.id else { return }
        finishUndo(failure)
    }

    func recordUndo(marker: Int, restored: [AnyHashable], began: Date) {
        guard let listeningSince, began >= listeningSince, move?.undoMarker == marker,
              let movedWindow, restored.contains(movedWindow) else { return }
        finishUndo(nil)
        onResult?()
    }

    private func finishUndo(_ failure: String?) {
        self.move = nil
        phase = failure.map(Phase.undoFailed) ?? .undone
        VoiceOverAnnouncement.post(failure ?? Self.undoneText)
    }

    static func success(_ position: String) -> String { "That worked. Your window \(position)." }
    static func alreadyThere(_ position: String) -> String {
        let place = position.hasPrefix("is ") ? "is already \(position.dropFirst(3))" : "already \(position)"
        return "Your window \(place). Try another direction."
    }
    static let undoneText = "Undone. Your window is back where it was."

    /// Whether any other app shows an ordinary window. Reads the window list only: no titles, no permission.
    static func otherWindowOnScreen() -> Bool {
        let rows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        // No list means the window server didn't answer, not that nothing is open.
        guard let rows, !rows.isEmpty else { return true }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return rows.contains { row in
            guard row[kCGWindowLayer as String] as? Int == 0, row[kCGWindowOwnerPID as String] as? pid_t != ownPID,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary) else { return false }
            return frame.width > 100 && frame.height > 100
        }
    }
}

struct OnboardingMoveStep: View {
    let model: SettingsModel
    let snap: SetupSnap
    private let access = TriggerAccess.shared
    @State private var finderOpenFailed = false

    private var settings: TesseraSettings { model.settings }
    private var keys: [String] { ModifierKey.names(settings.trigger.keyCodes) }
    private var canFlick: Bool { !keys.isEmpty && settings.ring.directions && settings.ring.wedges.indices.contains(2) }
    private var canPoint: Bool { !keys.isEmpty && settings.ring.pointing }
    private var hasSnapMenu: Bool { settings.showMenuBarIcon && settings.menuBarItems.snapSubmenu }
    private var hasSnapInput: Bool { canFlick || canPoint || hasSnapMenu || snapShortcut != nil }
    private var undoPending: Bool { snap.move?.undoMarker != nil }
    private var isComplete: Bool { snap.phase == .undone }
    private var retrying: Bool {
        switch snap.phase {
        case .alreadyThere, .undoFailed: true
        default: false
        }
    }
    private var snapShortcut: String? {
        shortcut { command in
            switch command {
            case .apply, .cycle: true
            default: false
            }
        }
    }

    private func shortcut(for accepts: (Command) -> Bool) -> String? {
        guard settings.hotkeysEnabled else { return nil }
        return settings.hotkeys.first { $0.enabled && !$0.hotkey.isNone && accepts($0.command) }?.hotkey.displayString
    }

    var body: some View {
        VStack(spacing: 16) {
            hero.frame(height: 124)
            VStack(spacing: 8) {
                Text(progressLabel).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                Text(title).font(.title.weight(.bold)).accessibilityAddTraits(.isHeader)
                if !undoPending && !isComplete { instructions }
            }
            status
            if access.state == .working && !undoPending && !isComplete {
                if !hasSnapInput {
                    Button("Open Settings") {
                        Task { _ = await CommandBridge.execute(.openSettings, source: .coach) }
                    }
                    .keyboardShortcut(.defaultAction)
                } else if !snap.hasWindow {
                    Button("Open Finder") {
                        finderOpenFailed = !NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
                    }
                    .keyboardShortcut(.defaultAction)
                    if finderOpenFailed { Caption("Open Finder from the Dock and press Command–N for a window.") }
                }
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 440)
        .onAppear { snap.listeningSince = Date() }
        .onDisappear { snap.listeningSince = nil }
        .task {
            while !Task.isCancelled {
                snap.hasWindow = snap.lookForWindow()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    private var progressLabel: String {
        if isComplete { return "Practice complete" }
        return undoPending ? "Practice 2 of 2" : "Practice 1 of 2"
    }

    private var title: String {
        if isComplete { return "Snap and undo" }
        if undoPending { return "Put it back" }
        return snap.didSnap ? "Try another snap" : "Snap a window"
    }

    @ViewBuilder private var hero: some View {
        if isComplete || undoPending || !canFlick || retrying {
            Image(systemName: isComplete ? "checkmark.circle.fill" : undoPending ? "arrow.uturn.backward" : "macwindow")
                .font(.system(size: 40, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 82, height: 82)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 20))
                .accessibilityHidden(true)
        } else {
            FlickDemo(settings: settings, directions: [2])
        }
    }

    @ViewBuilder private var instructions: some View {
        if canFlick || canPoint {
            Text(snap.hasWindow ? "Click a window in another app. Hold these keys together." : "Open a Finder window, then hold these keys together.")
                .foregroundStyle(.secondary)
            KeycapRow(keys: keys)
            if case .alreadyThere = snap.phase, canFlick {
                Text("Flick in a different direction, then release the keys.").foregroundStyle(.secondary)
            } else {
                Text(canFlick ? "Flick the pointer right, then release the keys." : "Point at a column, then release when its preview appears.")
                    .foregroundStyle(.secondary)
            }
        } else if hasSnapMenu {
            Text("Click a window in another app, then choose a layout under Snap Front Window in Tessera’s menu.")
                .foregroundStyle(.secondary)
        } else if let snapShortcut {
            Text(snap.hasWindow ? "Click a window in another app, then press \(snapShortcut)." : "Open a Finder window, then press \(snapShortcut).")
                .foregroundStyle(.secondary)
        } else {
            Text("Set a trigger in Settings › Ring or a snap shortcut in Settings › Shortcuts, then come back to practise.")
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var status: some View {
        switch snap.phase {
        case .waiting:
            if access.state != .working {
                Callout(.warning, access.state == .broken
                    ? "Tessera can’t read the trigger yet, so this won’t work. Go back to Allow Accessibility to fix it."
                    : "Accessibility isn’t allowed yet, so this won’t work. Go back to Allow Accessibility.")
            }
        case let .worked(position):
            Callout(.success, SetupSnap.success(position))
            if undoPending {
                if let undoShortcut = shortcut(for: { $0 == .undo }) {
                    Caption("Choose Undo Move or press \(undoShortcut) to put it back.")
                } else {
                    Caption("Choose Undo Move to put it back.")
                }
            } else {
                Caption("Try another snap to practise Undo.")
            }
            if undoPending, access.state != .working { Callout(.warning, "Go back to restore Accessibility before using Undo.") }
        case let .alreadyThere(position): Callout(.info, SetupSnap.alreadyThere(position))
        case .undone: Callout(.success, SetupSnap.undoneText)
        case let .undoFailed(reason): Callout(.warning, reason)
        }
    }
}
