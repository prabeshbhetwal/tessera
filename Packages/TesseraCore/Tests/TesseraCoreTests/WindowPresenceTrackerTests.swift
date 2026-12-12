import Foundation
import Testing
@testable import TesseraCore

@Suite struct WindowPresenceTrackerTests {
    private let space1: [String: UInt64] = ["display-1": 11]
    private let space2: [String: UInt64] = ["display-1": 12]

    @Test func detectsTrayReopenOnceAndIgnoresSubsequentActivations() {
        var tracker = WindowPresenceTracker()
        let t0 = Date(timeIntervalSinceReferenceDate: 100)
        tracker.record(visibleByPID: [100: [1]], hiddenPIDs: [], topologyVersion: 1, workspaces: space1, now: t0)

        // PID 200 (ordered-out tray app) shows window 20 before activating.
        let first = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                              topologyVersion: 1, workspaces: space1, now: t0.addingTimeInterval(0.5))
        #expect(first)
        // Subsequent activations of the now-visible app are normal switches, not reopens.
        let second = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                               topologyVersion: 1, workspaces: space1, now: t0.addingTimeInterval(1.0))
        #expect(!second)
        // An app already visible on the Space is never treated as a tray reopen.
        let alreadyOpen = tracker.consumeTrayReopen(pid: 100, nowVisible: [1], isHidden: false,
                                                    topologyVersion: 1, workspaces: space1, now: t0.addingTimeInterval(1.2))
        #expect(!alreadyOpen)
    }

    @Test func handlesTimerTickBetweenWindowShowAndActivation() {
        var tracker = WindowPresenceTracker()
        let t0 = Date(timeIntervalSinceReferenceDate: 200)
        tracker.record(visibleByPID: [100: [1]], hiddenPIDs: [], topologyVersion: 1, workspaces: space1, now: t0)
        // 1-second timer fires right after window 20 appears, before didActivateApplicationNotification arrives.
        tracker.record(visibleByPID: [100: [1], 200: [20]], hiddenPIDs: [], topologyVersion: 1, workspaces: space1,
                       now: t0.addingTimeInterval(0.9))

        let claimed = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                                topologyVersion: 1, workspaces: space1, now: t0.addingTimeInterval(1.0))
        #expect(claimed)
        // Consumed once; cannot double-fire.
        let repeated = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                                 topologyVersion: 1, workspaces: space1, now: t0.addingTimeInterval(1.1))
        #expect(!repeated)
    }

    @Test func expiredRecentAppearanceDoesNotTriggerLater() {
        var tracker = WindowPresenceTracker()
        let t0 = Date(timeIntervalSinceReferenceDate: 300)
        tracker.record(visibleByPID: [100: [1]], hiddenPIDs: [], topologyVersion: 1, workspaces: space1, now: t0)
        tracker.record(visibleByPID: [100: [1], 200: [20]], hiddenPIDs: [], topologyVersion: 1, workspaces: space1,
                       now: t0.addingTimeInterval(1.0))

        let expired = tracker.consumeTrayReopen(
            pid: 200, nowVisible: [20], isHidden: false, topologyVersion: 1, workspaces: space1,
            now: t0.addingTimeInterval(1.0 + WindowPresenceTracker.recentAppearanceWindow + 0.1))
        #expect(!expired)
    }

    @Test func hidingAndUnhidingNeverCountsAsTrayReopen() {
        var tracker = WindowPresenceTracker()
        let t0 = Date(timeIntervalSinceReferenceDate: 400)
        tracker.record(visibleByPID: [100: [1], 200: [20]], hiddenPIDs: [], topologyVersion: 1, workspaces: space1, now: t0)

        tracker.markHidden(200)
        tracker.markUnhidden(200)
        // Even if the 1-second poll runs immediately after unhide, prior hidden state prevents recent appearance.
        tracker.record(visibleByPID: [100: [1], 200: [20]], hiddenPIDs: [], topologyVersion: 1, workspaces: space1,
                       now: t0.addingTimeInterval(0.2))
        let reopened = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                                 topologyVersion: 1, workspaces: space1, now: t0.addingTimeInterval(0.3))
        #expect(!reopened)
    }

    @Test func spaceAndTopologyTransitionsSuppressReopen() {
        var tracker = WindowPresenceTracker()
        let t0 = Date(timeIntervalSinceReferenceDate: 500)
        tracker.record(visibleByPID: [100: [1]], hiddenPIDs: [], topologyVersion: 1, workspaces: space1, now: t0)

        // Switching to Space 2 where PID 200 already has a window must not trigger even before notification.
        let wrongSpace = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                                   topologyVersion: 1, workspaces: space2, now: t0.addingTimeInterval(0.2))
        #expect(!wrongSpace)
        // Display topology change must not trigger.
        let wrongTopology = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                                      topologyVersion: 2, workspaces: space1, now: t0.addingTimeInterval(0.2))
        #expect(!wrongTopology)
        // Invalidation on Space notification requires a fresh snapshot before any reopen can trigger.
        tracker.invalidateForContextChange(spaceChanged: true, now: t0.addingTimeInterval(0.3))
        let afterInvalidate = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                                        topologyVersion: 1, workspaces: space2, now: t0.addingTimeInterval(0.4))
        #expect(!afterInvalidate)
    }

    @Test func fallbackSpaceCooldownAppliesWhenSpaceIDsAreUnavailable() {
        var tracker = WindowPresenceTracker()
        let t0 = Date(timeIntervalSinceReferenceDate: 600)
        tracker.invalidateForContextChange(spaceChanged: true, now: t0)
        tracker.record(visibleByPID: [100: [1]], hiddenPIDs: [], topologyVersion: 1, workspaces: [:],
                       now: t0.addingTimeInterval(0.5))

        let duringCooldown = tracker.consumeTrayReopen(pid: 200, nowVisible: [20], isHidden: false,
                                                       topologyVersion: 1, workspaces: [:], now: t0.addingTimeInterval(1.0))
        #expect(!duringCooldown)
        let afterCooldown = tracker.consumeTrayReopen(
            pid: 200, nowVisible: [20], isHidden: false, topologyVersion: 1, workspaces: [:],
            now: t0.addingTimeInterval(WindowPresenceTracker.fallbackSpaceCooldown + 0.1))
        #expect(afterCooldown)
    }
}
