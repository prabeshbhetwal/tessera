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

    func reset() {
        phase = .waiting
        move = nil
    }

    func record(_ event: HelpEvent, of window: AnyHashable, receipt: MoveReceipt, began: Date) {
        guard let listeningSince, began >= listeningSince, event.source != .automation, event.source != .coach,
              case let .snapped(_, frame, _, _, _) = event.kind else { return }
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

    private var trigger: TriggerChord { model.settings.trigger }

    var body: some View {
        VStack(spacing: 18) {
            FlickDemo(settings: model.settings, directions: [2])
                .frame(height: 170)
            VStack(spacing: 8) {
                Text("Move your first window").font(.title.weight(.bold))
                Text(trigger.keyCodes.isEmpty ? "Set a trigger in Settings › Ring first." : "Hold \(trigger.shortName) and flick right.")
                    .foregroundStyle(.secondary)
            }
            // Room for two lines, so the step stays still when the message changes.
            status.frame(maxWidth: 440, minHeight: 52, alignment: .top)
        }
        .onAppear { snap.listeningSince = Date() }
        .onDisappear { snap.listeningSince = nil }
        .task {
            while !Task.isCancelled {
                snap.hasWindow = snap.lookForWindow()
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
            }
        }
    }

    @ViewBuilder private var status: some View {
        switch snap.phase {
        case .waiting:
            if access.state != .working {
                Callout(.warning, access.state == .broken
                    ? "Tessera can’t read the trigger yet, so this won’t work. Go back to Allow Accessibility to fix it."
                    : "Accessibility isn’t allowed yet, so this won’t work. Go back to Allow Accessibility.")
            } else if snap.hasWindow {
                Caption("Click any other app’s window first. Any direction works, and you can skip this.")
            } else {
                Callout(.info, "No other window is open. Open one, such as a Finder window, then try this on it.")
            }
        case let .worked(position):
            Callout(.success, SetupSnap.success(position)) {
                // No longer offered once something else has moved.
                if snap.move?.undoMarker != nil {
                    Button("Undo it") { Task { await snap.undoMove() } }.disabled(!snap.canUndo)
                }
            }
        case let .alreadyThere(position): Callout(.info, SetupSnap.alreadyThere(position))
        case .undone: Callout(.info, SetupSnap.undoneText + " Flick again, or continue.")
        case let .undoFailed(reason): Callout(.warning, reason)
        }
    }
}

extension TriggerChord {
    /// "⌃⌥⌘" for left-hand keys, the usual ones; anything else is spelt out so the right key is held.
    @MainActor var shortName: String {
        let names = ModifierKey.names(keyCodes)
        guard names.allSatisfy({ $0.hasPrefix("Left ") }) else { return ModifierKey.describe(keyCodes) }
        return names.map { $0.dropFirst("Left ".count) }.joined()
    }
}
