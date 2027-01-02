import AppKit
import TesseraCore

/// A window opening on a display gets a place there (`splitTilesNewWindow`): beside a side-by-side group it joins the
/// group, in the learned split for the apps now there when there is one, otherwise in equal shares. A hand adjustment
/// afterwards is learned as usual, so the next time those apps meet they get it. One ⌃⌥Z puts them back.
/// Equal shares wait `splitNewWindowWait` seconds and apply only if the window is still open then. A window that can't
/// zoom (a progress window such as Finder's Copy) never joins.
///
/// Only the launched or activated app's windows count as joining, so a Space switch or an unhidden app never re-tiles
/// a display. `splitNewWindowScope` picks the displays: only ones whose windows already sat side by side (a watched
/// group); also, for an app just launched or a window just created, any display where the apps now there have a
/// learned split; or any display holding two or more apps (`JoinDecision`). A window restored after the rest covered
/// its space (`minimiseFillsGap`) joins the windows it left the same way.
extension SplitWatchers {
    /// What one look needs: the groups as they stood at the event, and what the event allows.
    struct JoinRequest {
        let pid: pid_t
        let trigger: String
        /// The Space and display layout the event belongs to: a look never tiles on another one.
        let origin: WindowMutationContext.Ticket
        /// Group members at the event: never counted as new, however the groups change during the look.
        let known: [String: [WindowRef]]
        var groups: [String: [WindowRef]]
        let startsGroups: Bool
        let restored: Bool
        let existing: Set<CGWindowID>
        let restoringMinimised: Bool
        /// The app was launched, or reopened from the Dock with no window on screen until now: only such an app
        /// starts a group in equal shares (`JoinDecision`).
        let freshApp: Bool
        var holds = false
        /// First sightings: an equal-shares start waits a second to see the window is still there.
        var settles = false
        var waiting: (now: [WindowRef], allowed: [WindowRef])?
        /// The last retry decides on what it can read rather than give up on an app that never answers.
        var lastAttempt = false
        /// A look after a hold stays on the displays the newcomers were held on.
        var displaysOnly: Set<String>?
        /// An explicit AX creation can admit only IDs announced for this look.
        var admittedNewcomers: Set<CGWindowID>?
        var supersededNewcomers: [CGWindowID: Set<String>] = [:]

        func existing(on display: String) -> Set<CGWindowID> {
            existing.union(supersededNewcomers.compactMap { id, keys in keys.contains(display) ? id : nil })
        }

        func admits(_ id: CGWindowID?, on display: String) -> Bool {
            guard let id else { return admittedNewcomers == nil }
            return !existing.contains(id) && supersededNewcomers[id]?.contains(display) != true
                && (admittedNewcomers?.contains(id) ?? true)
        }
    }

    /// The groups are read now, before anything awaits: the activation also re-arms the watchers (`Coordinator`), which
    /// stops a watch once a window overlaps it. Each retry adds the groups formed since. A launch looks a few times,
    /// since its first window can take a while. `restoring` is set for a window restored after the rest covered its
    /// space (`MinimisedWindows`): it joins the windows it left, even when only one of them is left there.
    func joinSoon(pid: pid_t, launched: Bool, activated: Bool = false, focusChanged: Bool = false,
                  windowCreated: Bool = false, createdWindowID: CGWindowID? = nil,
                  creationOrigin: WindowMutationContext.Ticket? = nil,
                  restoring: (others: [WindowRef], displayKey: String)? = nil) {
        // An AX creation with an unresolved ID provides no authority to move another window of that app.
        if windowCreated, creationOrigin != nil, createdWindowID == nil { return }
        let settings = model.settings
        guard !model.isTilingPaused, settings.learnSplits, settings.splitTilesNewWindow || restoring != nil, pid != ProcessInfo.processInfo.processIdentifier
        else { return }
        // An app relaunched after quitting out of a group (the rest covered its space) comes back to the windows it left.
        let info = probe.appInfo(pid)
        let bundleID = info?.bundleID
        if let bundleID, settings.tilingExcludedBundleIDs.contains(bundleID) { return }
        // Peers whose app has quit since are no group to come back to.
        let storedContexts = bundleID.flatMap { closedOutOf[$0] } ?? [:]
        let contexts = storedContexts
            .mapValues { $0.filter { NSRunningApplication(processIdentifier: $0.pid)?.isTerminated == false } }
            .filter { !$0.value.isEmpty }
        if let bundleID, storedContexts != contexts {
            closedOutOf[bundleID] = contexts.isEmpty ? nil : contexts
        }
        let restored = restoring != nil || !contexts.isEmpty
        // AX can announce a panel while the initial Dock/tray reopen is checking for minimised windows.
        // Keep the original event's authority and carry announced IDs into its ordinary-activation fallback.
        if pendingReopenChecks[pid] != nil, windowCreated, restoring == nil {
            if let createdWindowID {
                let now = windows.mutationContext.snapshot()
                if let creationOrigin {
                    rememberExpiredCreation(createdWindowID, pid: pid, origin: creationOrigin, now: now)
                }
                pendingReopenChecks[pid]?.announced.insert(createdWindowID)
            }
            return
        }
        // A just-launched or restored app activates too: keep that look (its retries, groups and scope).
        if !launched, restoring == nil, !windowCreated, firstWindowLooks.contains(pid) { return }
        // Brought to the front with no window on screen (Dock click) or showing an ordered-out window from the menu bar
        // or tray: the window it shows is a new one, even if the app reuses the closed window's ID. Treated as a launch.
        // Not an unhide (its windows are old ones coming back), not a Space switch, not a leave-space restore, and never
        // Finder, which comes to the front with no window whenever the desktop is clicked.
        let unhiddenRecently = wasUnhidden(pid)
        let nowOnScreen = currentOnScreenWindows(of: pid)
        let eligibleForReopen = !launched && !windowCreated && restoring == nil
            && bundleID != "com.apple.finder"
            && info?.isFrontmost == true && info?.isHidden == false && !unhiddenRecently
            && !hasLeaveSpaceRestore(for: pid)
        var reopenedCandidate = false
        if let nowOnScreen {
            let nowTicket = windows.mutationContext.capture()
            if eligibleForReopen, activated || focusChanged {
                let dockReopen = activated && nowOnScreen.isEmpty
                let trayReopen = presenceTracker.consumeTrayReopen(
                    pid: pid, nowVisible: nowOnScreen, isHidden: false,
                    topologyVersion: nowTicket.topologyVersion, workspaces: nowTicket.workspaces)
                reopenedCandidate = dockReopen || trayReopen
            } else if activated || unhiddenRecently || nowOnScreen.isEmpty {
                presenceTracker.sync(
                    pid: pid, visible: nowOnScreen, isHidden: info?.isHidden ?? false,
                    topologyVersion: nowTicket.topologyVersion, workspaces: nowTicket.workspaces)
            }
        }
        let activatedOrFocused = activated || focusChanged
        if reopenedCandidate {
            let reopenOrigin = windows.mutationContext.capture()
            var restrictions = supersededNewWindows[pid] ?? [:]
            for (id, keys) in pendingStaleNewWindows[pid] ?? [:] { restrictions[id, default: []].formUnion(keys) }
            let expired = lookOrigins[pid].map { expiredDisplays(from: $0, to: reopenOrigin) }
                ?? reopenOrigin.topology.keys
            for id in pendingNewWindows[pid] ?? [] where !expired.isEmpty {
                restrictions[id, default: []].formUnion(expired)
            }
            pendingJoins[pid]?.cancel()
            clearJoinLook(for: pid)
            if !restrictions.isEmpty { supersededNewWindows[pid] = restrictions }
            let token = UUID()
            pendingJoinIDs[pid] = token
            pendingReopenChecks[pid] = ReopenCheck(id: token)
            // Protect this async check from being cancelled and downgraded by an immediate AX focus-changed callback.
            firstWindowLooks.insert(pid)
            pendingJoins[pid] = Task { [weak self] in
                guard let self else { return }
                defer { if self.pendingReopenChecks[pid]?.id == token { self.pendingReopenChecks[pid] = nil } }
                let hasMinimised = await self.windows.hasMinimisedWindow(pid: pid)
                guard !Task.isCancelled, self.pendingJoinIDs[pid] == token else { return }
                self.pendingJoins[pid] = nil
                self.pendingJoinIDs[pid] = nil
                self.firstWindowLooks.remove(pid)
                let buffered = self.pendingReopenChecks.removeValue(forKey: pid)?.announced ?? []
                let reopened = !hasMinimised
                let currentVisible = reopened ? nil : self.currentOnScreenWindows(of: pid)
                self.startJoin(pid: pid, bundleID: bundleID, launched: launched, reopened: reopened,
                               activatedOrFocused: activatedOrFocused, nowOnScreen: currentVisible,
                               windowCreated: windowCreated || (!reopened && !buffered.isEmpty),
                               createdWindowID: createdWindowID, creationOrigin: creationOrigin ?? reopenOrigin,
                               restoring: restoring, contexts: contexts, restored: restored, bufferedCreations: buffered)
                // A newer manual layout can reject the probe before it installs a join.
                // A later look must not inherit the IDs buffered under that expired ticket.
                if self.pendingJoinIDs[pid] == nil { self.clearJoinLook(for: pid) }
            }
            return
        }
        startJoin(pid: pid, bundleID: bundleID, launched: launched, reopened: false,
                  activatedOrFocused: activatedOrFocused, nowOnScreen: nowOnScreen,
                  windowCreated: windowCreated, createdWindowID: createdWindowID, creationOrigin: creationOrigin,
                  restoring: restoring, contexts: contexts, restored: restored)
    }

    private func rememberExpiredCreation(_ id: CGWindowID, pid: pid_t,
                                         origin: WindowMutationContext.Ticket, now: WindowMutationContext.Ticket) {
        let invalidated = expiredDisplays(from: origin, to: now)
        if !invalidated.isEmpty {
            supersededNewWindows[pid, default: [:]][id, default: []].formUnion(invalidated)
        }
    }

    private func expiredDisplays(from origin: WindowMutationContext.Ticket, to now: WindowMutationContext.Ticket) -> Set<String> {
        now.topology.keys.filter { key in
            origin.topologyVersion != now.topologyVersion
                || origin.workspaceVersions[key, default: 0] != now.workspaceVersions[key, default: 0]
        }
    }

    private func startJoin(pid: pid_t, bundleID: String?, launched: Bool, reopened: Bool,
                           activatedOrFocused: Bool, nowOnScreen: Set<CGWindowID>?, windowCreated: Bool,
                           createdWindowID: CGWindowID?, creationOrigin: WindowMutationContext.Ticket?,
                           restoring: (others: [WindowRef], displayKey: String)?,
                           contexts: [String: [WindowRef]], restored: Bool, bufferedCreations: Set<CGWindowID> = []) {
        let settings = model.settings
        guard !model.isTilingPaused, settings.learnSplits, settings.splitTilesNewWindow || restoring != nil else { return }
        if let bundleID, settings.tilingExcludedBundleIDs.contains(bundleID) { return }
        // Normal Cmd-Tab / clicks between already-known windows have no unknown on-screen windows: skip 3 s polling.
        if !launched, !reopened, !windowCreated, restoring == nil, activatedOrFocused, let nowOnScreen {
            let knownIDs = lifecycle.windowIDs(pid).subtracting(pendingNewWindows[pid] ?? [])
            if nowOnScreen.isSubset(of: knownIDs) {
                decisionLog.debug("join skipped: no unknown window on screen; pid \(pid)")
                return
            }
        }
        // A window announced during a launch look restarts it as a launch look: the app's first window stays new.
        let asLaunch = launched || reopened || (windowCreated && restoring == nil && launchLooks.contains(pid))
        let now = windows.mutationContext.capture()
        if let creationOrigin {
            if let createdWindowID, pendingJoins[pid] != nil {
                rememberExpiredCreation(createdWindowID, pid: pid, origin: creationOrigin, now: now)
            }
            guard creationOrigin.topologyVersion == now.topologyVersion,
                  now.topology.keys.contains(where: {
                      creationOrigin.workspaceVersions[$0, default: 0] == now.workspaceVersions[$0, default: 0]
                  }) else { return }
            // An older AX lookup can complete after a newer event for this PID. Keep the newer look's
            // authority rather than coalescing a stale newcomer into it or cancelling it.
            if pendingJoins[pid] != nil, let pendingOrigin = lookOrigins[pid],
               pendingOrigin.topologyVersion == now.topologyVersion,
               now.topology.keys.contains(where: {
                   pendingOrigin.workspaceVersions[$0, default: 0] > creationOrigin.workspaceVersions[$0, default: 0]
               }) { return }
        }
        // A restarted launch look still belongs to the Space and layout the launch began on. Any other event is a new
        // one with its own origin; a look whose origin a Tile or snap has since overtaken gives up its new windows.
        let restartsLaunch = asLaunch && !launched && !reopened && pendingJoins[pid] != nil
        var staleByID = restartsLaunch ? [:] : (pendingStaleNewWindows[pid] ?? [:])
        if !restartsLaunch, let old = lookOrigins[pid], old.layoutEpochs != now.layoutEpochs,
           let ids = pendingNewWindows[pid], !ids.isEmpty {
            let moved = Set(now.topology.keys.filter { old.layoutEpochs[$0, default: 0] != now.layoutEpochs[$0, default: 0] })
            if !moved.isEmpty {
                for id in ids { staleByID[id, default: []].formUnion(moved) }
            }
        }
        let origin = (restartsLaunch ? lookOrigins[pid] : nil) ?? creationOrigin ?? now
        var tiled = watchers.filter { !$0.value.watched.isEmpty }.mapValues(\.watched)
        for (display, others) in contexts where tiled[display] == nil { tiled[display] = others }
        if let restoring, tiled[restoring.displayKey] == nil { tiled[restoring.displayKey] = restoring.others }
        let startsGroups = launched || reopened || windowCreated
        // An activation only ever joins a group that is there now; a launch may meet one formed while it loads, and on
        // the narrow scope that is the only way it can tile.
        let restoresSolo = settings.soloLayouts?.values.contains(where: { $0.restoreOnOpen }) == true
        guard !tiled.isEmpty || (startsGroups && (settings.splitNewWindowScope != .tiledDisplays || restoresSolo)) else {
            decisionLog.debug("join skipped: no group; pid \(pid)")
            return
        }
        if let createdWindowID {
            pendingNewWindows[pid, default: []].insert(createdWindowID)
            staleByID.removeValue(forKey: createdWindowID)
            if creationOrigin == nil { supersededNewWindows[pid]?[createdWindowID] = nil }
        }
        if !bufferedCreations.isEmpty { pendingNewWindows[pid, default: []].formUnion(bufferedCreations) }
        pendingStaleNewWindows[pid] = staleByID.isEmpty ? nil : staleByID
        pendingJoins[pid]?.cancel()
        pendingReopenChecks[pid] = nil
        let joinToken = UUID()
        pendingJoinIDs[pid] = joinToken
        if launched || reopened || restored || windowCreated { firstWindowLooks.insert(pid) } else { firstWindowLooks.remove(pid) }
        if asLaunch { launchLooks.insert(pid) } else { launchLooks.remove(pid) }
        lookOrigins[pid] = origin
        // Capture current-moment visibility before any off-main hop for stale window pruning.
        let preAwaitFrontmost = windowCreated && probe.appInfo(pid)?.isFrontmost == true
        let preAwaitOnScreen = preAwaitFrontmost ? (currentOnScreenWindows(of: pid) ?? []) : []
        let trigger = restoring != nil ? "restore" : launched ? "launch" : reopened ? "reopen" : windowCreated ? "created" : "activate"
        let firstLookDelay = windowCreated || restoring != nil ? 0 : 500
        let delays = startsGroups ? [firstLookDelay, 1000, 1500, 2000, 2000, 2000, 3000] : [firstLookDelay, 1000, 1500]
        let wait = restored ? 0 : settings.splitNewWindowWaitSeconds
        let staleLookup: (byID: [CGWindowID: Set<String>], topology: WindowTopology)? = staleByID.isEmpty
            ? nil : (byID: staleByID, topology: now.topology)
        let locate = locateDisplayKeys
        pendingJoins[pid] = Task { [weak self] in
            // A replaced look leaves the bookkeeping to the look that replaced it.
            defer {
                if !Task.isCancelled, self?.pendingJoinIDs[pid] == joinToken {
                    self?.clearJoinLook(for: pid)
                }
            }
            if let staleLookup {
                let located = await locate(Set(staleLookup.byID.keys), staleLookup.topology)
                guard let self, !Task.isCancelled, self.pendingJoinIDs[pid] == joinToken else { return }
                let currentSettings = self.model.settings
                guard currentSettings.learnSplits,
                      currentSettings.splitTilesNewWindow || restoring != nil else { return }
                if let bundleID, currentSettings.tilingExcludedBundleIDs.contains(bundleID) { return }
                guard NSRunningApplication(processIdentifier: pid)?.isTerminated != true else { return }
                let currentTicket = self.windows.mutationContext.capture()
                guard currentTicket.topologyVersion == origin.topologyVersion else {
                    self.decisionLog.debug("join stopped after displayKeys: topology changed; pid \(pid)")
                    return
                }
                self.pendingStaleNewWindows[pid] = nil
                let dropped = Set(staleLookup.byID.compactMap { id, movedDisplays -> CGWindowID? in
                    self.supersededNewWindows[pid, default: [:]][id, default: []].formUnion(movedDisplays)
                    // Without a verified location, an earlier receipt cannot borrow a newer layout's authority.
                    guard let display = located[id], !movedDisplays.contains(display) else { return id }
                    return nil
                })
                if !dropped.isEmpty, var pending = self.pendingNewWindows[pid] {
                    pending.subtract(dropped)
                    self.pendingNewWindows[pid] = pending
                }
            }
            guard let request: JoinRequest = {
                guard let self else { return nil }
                let pending = self.pendingNewWindows[pid] ?? []
                let existing = asLaunch ? [] : self.lifecycle.windowIDs(pid).subtracting(pending)
                // A real launch or reopen retains its original display versions and may discover a document
                // that opened before AX observation. An explicit creation in a running app only admits its IDs.
                let hasExplicitIDs = createdWindowID != nil || !bufferedCreations.isEmpty
                let admitted = hasExplicitIDs && !asLaunch ? pending : nil
                // One more window of a running app (⌘N, a pop-up from the background) starts no group; a Dock or tray reopen does.
                let freshApp = asLaunch || (preAwaitFrontmost
                    && preAwaitOnScreen.subtracting(self.pendingNewWindows[pid] ?? []).isEmpty)
                return JoinRequest(pid: pid, trigger: trigger, origin: origin, known: tiled, groups: tiled,
                                   startsGroups: startsGroups, restored: restored, existing: existing,
                                   restoringMinimised: restoring != nil, freshApp: freshApp,
                                   admittedNewcomers: admitted, supersededNewcomers: self.supersededNewWindows[pid] ?? [:])
            }() else { return }
            // An activated app's window can show late too (an Electron window shown from the Dock), so every look
            // retries. A cold launch can take several seconds to show its first window (WhatsApp, Wispr Flow, Dia), so
            // a launch looks for 12 s.
            var reason = "noWindowYet"
            // Holds add their own wait; the look still ends close to its schedule.
            let deadline = ContinuousClock.now + .milliseconds(delays.reduce(0, +) + 3000)
            // Once a newcomer was held on a display, every later look stays there: one dragged elsewhere meanwhile is
            // not tiled on the display it was dragged to.
            var pinned: Set<String>?
            for (index, delay) in delays.enumerated() {
                if delay > 0 {
                    do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                }
                guard let self, !Task.isCancelled else { return }
                if !launched, restoring == nil, !windowCreated, self.wasUnhidden(pid) { return }
                var attempt = request
                attempt.holds = wait > 0
                // The restore callback identifies a known window. Keep the first-sighting hold for
                // new or ambiguous windows that might still be a splash or sign-in window.
                attempt.settles = restoring == nil
                attempt.lastAttempt = index == delays.count - 1
                attempt.displaysOnly = pinned
                let (look, why) = await self.look(attempt)
                switch look {
                case .tiled:
                    self.logJoin(request, bundleID: bundleID, outcome: "tiled", reason: why)
                    return
                case .stopped:
                    self.logJoin(request, bundleID: bundleID, outcome: "stopped", reason: why)
                    return
                case .notFound: reason = why
                case .held(let first):
                    // A first-sighting settle is one second; the "Wait before tiling" setting is for equal shares.
                    let outcome = await self.hold(first, request: request, wait: why == "settle" ? 1 : max(wait, 1), until: deadline,
                                                  pinned: &pinned)
                    if Task.isCancelled { return }
                    // The window that waited is gone (a sign-in or loading window): the app's real one may still come.
                    if !outcome.tiled, !outcome.stop, index < delays.count - 1, ContinuousClock.now < deadline {
                        reason = outcome.reason; continue
                    }
                    self.logJoin(request, bundleID: bundleID, outcome: outcome.tiled ? "tiled" : "notTiled", reason: outcome.reason)
                    return
                }
            }
            if !Task.isCancelled { self?.logJoin(request, bundleID: bundleID, outcome: "notTiled", reason: reason) }
        }
    }

    func clearJoinLook(for pid: pid_t) {
        pendingJoins[pid] = nil
        pendingJoinIDs[pid] = nil
        pendingReopenChecks[pid] = nil
        firstWindowLooks.remove(pid)
        launchLooks.remove(pid)
        lookOrigins[pid] = nil
        pendingNewWindows[pid] = nil
        pendingStaleNewWindows[pid] = nil
        supersededNewWindows[pid] = nil
    }

    /// `stopped`: the setting went off, Accessibility went away, or the user's own layout or Space took over.
    enum JoinLook: Equatable { case tiled, held([WindowRef]), notFound, stopped }

    static let mouseHeld = "mouseHeld"

    /// One attempt, on a fresh ticket and with the groups formed since the event. The ticket must still describe the
    /// event's display layout; each display is checked against the event's Space in `join`.
    private func look(_ request: JoinRequest) async -> (JoinLook, String) {
        while true {
            let displays = displays.displays.map(\.id.storageKey).filter { request.displaysOnly?.contains($0) != false }
            guard await mouseReleased(on: displays, ticket: windows.mutationContext.capture()) else {
                return Task.isCancelled ? (.notFound, "cancelled") : (.stopped, "mouseWaitEnded")
            }
            let ticket = windows.mutationContext.capture()
            guard ticket.topologyVersion == request.origin.topologyVersion else { return (.notFound, "displaysChanged") }
            var attempt = request
            for (display, watcher) in watchers where !watcher.watched.isEmpty { attempt.groups[display] = watcher.watched }
            let result = await WindowMutationScope.$ticket.withValue(ticket) { await join(attempt) }
            // A button pressed while this look read the windows doesn't use the attempt up.
            if result != (.notFound, Self.mouseHeld) { return result }
        }
    }

    /// No learned split for these apps: only a window still open after the wait is tiled in, so one opened for a moment
    /// (Wispr Flow, Finder) is left alone. A window the app opens during the wait waits its own turn.
    private func hold(_ first: [WindowRef], request: JoinRequest, wait: Int, until deadline: ContinuousClock.Instant,
                      pinned: inout Set<String>?) async -> (tiled: Bool, stop: Bool, reason: String) {
        var waiting = (now: first, allowed: first)
        var tiledAny = false
        waiting: while true {
            // Baseline only once Tessera's own glides have settled, or a frame read mid-glide looks like a hand change.
            for _ in 0..<30 where ownMoves > 0 {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return (tiledAny, true, "cancelled") }
            }
            let movesBefore = ownMoveCount
            // Only the groups on the displays the newcomers wait on: a hand change to a split on another display must
            // not cancel this join. The newcomers themselves only have to stay open; an app may still size its window.
            var waitingOn = Set<String>()
            for ref in waiting.allowed {
                guard let frame = await windows.frame(of: ref) else { continue }
                if let display = displays.displays.display(at: CGPoint(x: frame.midX, y: frame.midY)) {
                    waitingOn.insert(display.id.storageKey)
                }
            }
            // The look stays on the displays the newcomers were first held on: one dragged elsewhere is not tiled there.
            if pinned == nil, !waitingOn.isEmpty { pinned = waitingOn }
            let groups = waitingOn.isEmpty ? request.groups.values.flatMap { $0 } : waitingOn.flatMap { request.groups[$0] ?? [] }
            var baseline: [(WindowRef, CGRect)] = []
            for ref in groups {
                if let frame = await windows.frame(of: ref) { baseline.append((ref, frame)) }
            }
            // No group there yet: the windows the newcomer would be tiled with stand in, so moving one by hand during
            // the wait calls the tile off.
            if groups.isEmpty {
                let ticket = windows.mutationContext.capture()
                for display in displays.displays where waitingOn.contains(display.id.storageKey) {
                    let peers = await windows.visibleWindowsCounted(
                        on: display.frame, primaryHeight: ticket.topology.primaryHeight,
                        excluding: model.settings.tilingExcludedBundleIDs, includingNewWindowsOf: request.pid,
                        existingWindowIDs: request.existing(on: display.id.storageKey),
                        admittedNewcomerIDs: request.admittedNewcomers, keepingCoveredByNewcomer: true).found
                    baseline += peers.filter { !waiting.allowed.contains($0.window) }.map { ($0.window, $0.frame) }
                }
            }
            do { try await Task.sleep(for: .seconds(wait)) } catch { return (tiledAny, true, "cancelled") }
            for (window, frame) in baseline {
                guard let current = await windows.frame(of: window),
                      CommandExecutor.sameFrame(frame, current) else {
                    // Another app's tile moved these windows while this one waited: that is Tessera's doing, not a hand
                    // change. Baseline again and wait again, so the second app opened in a row is not dropped.
                    if ownMoveCount != movesBefore, ContinuousClock.now < deadline { continue waiting }
                    return (tiledAny, true, "groupChangedDuringWait")
                }
            }
            // Another app's tile can be moving right then (it answers notFound): try again briefly.
            var result = (JoinLook.notFound, "noWindowYet")
            for attempt in 0..<4 {
                var after = request
                after.waiting = waiting
                after.displaysOnly = pinned
                after.lastAttempt = attempt == 3
                result = await look(after)
                if result.0 != .notFound || attempt == 3 { break }
                do { try await Task.sleep(for: .milliseconds(300)) } catch { return (tiledAny, true, "cancelled") }
            }
            if result.0 == .tiled { tiledAny = true }
            if result.0 == .stopped { return (tiledAny, true, result.1) }
            guard case .held(let newcomers) = result.0 else { return (tiledAny, false, result.1) }
            waiting = (now: newcomers, allowed: waiting.allowed + newcomers)
        }
    }

    private nonisolated static let joinCGQueue = DispatchQueue(
        label: "com.prabeshbhetwal.Tessera.join-cg", qos: .utility
    )

    /// The display each of `ids` is on, from the window server's bounds (any layer, on or off screen).
    /// Runs off `@MainActor` so `.optionAll` IPC never blocks the UI thread.
    nonisolated static func displayKeys(of ids: Set<CGWindowID>, in topology: WindowTopology) async -> [CGWindowID: String] {
        guard !ids.isEmpty else { return [:] }
        return await withCheckedContinuation { continuation in
            joinCGQueue.async {
                let rows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? []
                var keys: [CGWindowID: String] = [:]
                for row in rows {
                    guard let id = row[kCGWindowNumber as String] as? CGWindowID, ids.contains(id),
                          let bounds = (row[kCGWindowBounds as String] as? NSDictionary).flatMap({ CGRect(dictionaryRepresentation: $0) })
                    else { continue }
                    keys[id] = topology.key(containing: bounds)
                }
                continuation.resume(returning: keys)
            }
        }
    }

    /// An app unhidden in the last few seconds brings back windows it already had; none of them is joining.
    private func wasUnhidden(_ pid: pid_t) -> Bool {
        unhidden = unhidden.filter { $0.value.timeIntervalSinceNow > -3 }
        return unhidden[pid] != nil
    }

    /// One line per look, so "it did not tile" has a reason in the log (`log show --predicate 'category == "split-decision"'`).
    private func logJoin(_ request: JoinRequest, bundleID: String?, outcome: String, reason: String) {
        decisionLog.notice("""
            join \(outcome, privacy: .public): \(reason, privacy: .public); trigger \(request.trigger, privacy: .public), \
            app \(bundleID ?? "?", privacy: .public), scope \(self.model.settings.splitNewWindowScope.rawValue, privacy: .public), \
            groups \(request.groups.count)
            """)
    }
}
