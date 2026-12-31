import AppKit
import TesseraCore

/// The menu carries a one-use token, never a window identifier supplied by automation.
struct SoloMenuSnapshot {
    let token = UUID().uuidString
    let window: WindowRef
    let frame: CGRect
    let appName: String
    let display: DisplayContext
    let ticket: WindowMutationContext.Ticket
    let marker: Int?
    let hasPreference: Bool

    var usable: CGRect { GridGeometry.usableFrame(display.visibleFrame, profile: display.profile) }

    @MainActor var undoTitle: String {
        CommandExecutor.sameFrame(frame, usable) ? "Undo Automatic Expansion" : "Undo Last-Window Layout"
    }

    var entries: [(String, Command)] {
        var actions: [(String, SoloAction)] = [("Centre at One Third", .centreThird)]
        if !display.id.hasTransientStorageKey {
            actions += [
                ("Remember This Size and Position for " + appName, .remember),
                ("Use This Layout for This Display", .useForDisplay),
                ("Keep " + appName + " in Place on This Display", .keep)
            ]
            if hasPreference { actions.append(("Forget Preference for " + appName, .forget)) }
        }
        return actions.map { ($0.0, .soloWindow($0.1, token: token)) }
    }
}

struct MenuFrontContext: Sendable {
    let window: WindowRef
    let frame: CGRect
    let display: DisplayContext
    let ticket: WindowMutationContext.Ticket
}

extension CommandExecutor {
    func menuFrontContext() async -> MenuFrontContext? {
        let ticket = windows.mutationContext.capture()
        guard let front = try? await frontmost(describeFailure: false), !Task.isCancelled,
              let display = try? resolve(.current, windowFrame: front.frame),
              windows.mutationContext.isCurrent(ticket, on: [display.id.storageKey]) else { return nil }
        return MenuFrontContext(window: front.window, frame: front.frame, display: display, ticket: ticket)
    }

    func soloMenu(front: MenuFrontContext) async -> SoloMenuSnapshot? {
        soloMenuSnapshot = nil
        guard let snapshot = await readSoloWindow(front: front), !Task.isCancelled else { return nil }
        soloMenuSnapshot = snapshot
        return snapshot
    }

    private func readSoloWindow(front: MenuFrontContext, allowsFastPath: Bool = true) async -> SoloMenuSnapshot? {
        let ticket = front.ticket
        let display = front.display
        let exclusions = model.settings.tilingExcludedBundleIDs
        guard let app = front.window.bundleID, SoloLayout.isValidKey(app), !exclusions.contains(app) else { return nil }
        let key = display.id.storageKey
        let read = await windows.visibleWindowsCounted(on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                                                       excluding: exclusions, includeCovered: true, soloCandidate: allowsFastPath ? front.window : nil)
        let latest = await windows.latestUndoMarker
        guard !Task.isCancelled, read.skipped == 0, read.found.count == 1, let entry = read.found.first,
              front.window == entry.window, !model.settings.tilingExcludedBundleIDs.contains(app),
              windows.mutationContext.isCurrent(ticket, on: [key], refreshSpaces: true),
              displays.displays.contains(display) else { return nil }
        let policy = model.settings.effectiveSoloLayout(on: display)
        var marker: Int?
        if let move = splitWatcher.lastSoloMove, move.marker == latest, move.window == front.window,
           move.display == key, Self.sameFrame(move.frame, entry.frame),
           windows.mutationContext.isCurrent(move.ticket, on: [key]) {
            marker = move.marker
        }
        return SoloMenuSnapshot(window: entry.window, frame: entry.frame, appName: HelpEvent.appName(entry.window),
                                display: display, ticket: ticket, marker: marker,
                                hasPreference: policy.apps[app] != nil || policy.keepApps.contains(app))
    }

    func runSolo(_ action: SoloAction, token: String) async throws(Failure) -> CommandResult {
        let changed = Failure(message: "The window or layout changed. Open the menu again.")
        guard let previous = soloMenuSnapshot, previous.token == token else { throw changed }
        soloMenuSnapshot = nil
        let key = previous.display.id.storageKey
        guard let front = await menuFrontContext(), let live = await readSoloWindow(front: front, allowsFastPath: false), previous.window == live.window, live.display == previous.display,
              Self.sameFrame(previous.frame, live.frame), let app = live.window.bundleID,
              windows.mutationContext.isCurrent(previous.ticket, on: [key], refreshSpaces: true) else { throw changed }

        if action == .undo {
            guard let marker = previous.marker, marker == live.marker else { throw changed }
            return CommandResult(ok: true, message: try await undoLast(expectedMarker: marker, expectedDisplay: key))
        }
        if action == .centreThird {
            var third = SoloLayout()
            third.mode = .third
            guard let goal = third.target(for: nil, current: live.frame, usable: live.usable) else { throw changed }
            let note = try await move(live.window, from: live.frame, to: goal, destination: live.display, source: .menu)
            return CommandResult(ok: true, message: note ?? "Centred third")
        }

        try requireSettingsEditable()
        guard !live.display.id.hasTransientStorageKey else { throw changed }
        var next = model.settings
        let message: String
        switch action {
        case .remember:
            guard next.rememberSolo(live.frame, for: app, on: live.display) else {
                throw Failure(message: "Move the window into the usable area of this display and try again.")
            }
            message = "Remembered size and position for " + live.appName
        case .useForDisplay:
            guard let rect = SoloLayout.unitRect(for: live.frame, usable: live.usable) else {
                throw Failure(message: "Move the window into the usable area of this display and try again.")
            }
            var policy = next.soloLayout(on: live.display) ?? SoloLayout()
            policy.mode = .custom
            policy.custom = rect
            next.setSoloLayout(policy, on: live.display)
            message = "Saved this display’s last-window layout"
        case .keep:
            guard next.keepSolo(app, on: live.display) else { throw changed }
            message = live.appName + " will stay in place when alone"
        case .forget:
            next.forgetSolo(app, on: live.display)
            message = "Forgot last-window preference for " + live.appName
        case .undo, .centreThird:
            throw changed
        }
        try beginChanges()
        splitWatcher.stopSolo(on: key)
        if action != .useForDisplay {
            splitWatcher.setLearning(true, for: SplitKey(display: key, bundleIDs: [app]))
        }
        model.settings = next
        splitWatcher.armSoon()
        return CommandResult(ok: true, message: message)
    }
}
