import AppKit
import TesseraCore

extension SplitWatchers {
    struct ClosePlan {
        let survivors: ManagedWindowGroup
        let goals: [CGRect]
        let used: Set<SplitKey>
        let usedLearned: Bool
        let soloPolicy: SoloLayout?
        let rebuiltGrid: Bool
    }

    /// Choose from the arrangement before the first write, even when an earlier attempt
    /// partly moved a neighbour. The caller separately checks the live frames before writing.
    func closePlan(for survivors: ManagedWindowGroup, closed: ManagedWindowGroup, protected: ManagedWindowGroup,
                   original group: ManagedWindowGroup, display: DisplayContext, settings: TesseraSettings,
                   completeRead: Bool) -> ClosePlan? {
        var left = survivors
        let displayKey = display.id.storageKey
        let usable = GridGeometry.usableFrame(display.visibleFrame, profile: display.profile)
        var used: Set<SplitKey> = []
        let current = left.map(\.frame)
        let previousFrames = current + closed.map(\.frame)
        let preCloseCovered = LearnedSplit.coverage(of: previousFrames, in: usable, gap: display.profile.gap) >= SplitBalancer.fullCoverageThreshold
        func fillsVacancy(_ frames: [CGRect], pinned: Bool = false) -> Bool {
            if preCloseCovered {
                return LearnedSplit.coverage(of: frames, in: usable, gap: display.profile.gap) >= SplitBalancer.fullCoverageThreshold
            }
            // A gap the user explicitly saved is deliberate. An incidental gap in
            // learnt sizes must not keep the whole departing tile vacant too.
            return pinned || SplitFill.covers(closed.map(\.frame), with: frames, gap: display.profile.gap)
        }
        func preferredFrames(_ windows: ManagedWindowGroup, previousFrames: [CGRect]) -> [CGRect]? {
            let restored = SplitRestoration.restore(
                windows: windows.map { (bundleID: $0.window.bundleID, frame: $0.frame) },
                usable: usable, gap: display.profile.gap, portrait: display.range.isPortrait,
                display: displayKey, splits: settings.learnedSplits.map { $0.following(gap: display.profile.gap, usable: usable) },
                previousFrames: previousFrames)
            guard let restored, fillsVacancy(restored.frames) else { return nil }
            used = restored.used
            return restored.frames
        }
        let preCloseStacked = previousFrames.indices.contains { i in
            previousFrames.indices.dropFirst(i + 1).contains { j in
                let a = previousFrames[i], b = previousFrames[j]
                return min(a.maxX, b.maxX) - max(a.minX, b.minX) > SplitLearner.overlapTolerance
                    && min(a.maxY, b.maxY) - max(a.minY, b.minY) > SplitLearner.overlapTolerance
            }
        }
        let slack = display.profile.gap + SplitReflow.slack
        let allFullCross = previousFrames.allSatisfy { frame in
            display.range.isPortrait
                ? abs(frame.width - usable.width) <= slack
                : abs(frame.height - usable.height) <= slack
        }
        // Skip stale gapped learned splits when closing out of a full or corner layout so empty corners never return,
        // and never apply a solo split when closing down to a lone unreserved survivor.
        let learned: [CGRect]? = if protected.isEmpty, left.count > 1,
                                    let frames = settings.learnedFrames(for: left, display: display),
                                    fillsVacancy(frames, pinned: SplitMemory.lookup(
                                        SplitKey(left, on: display), in: settings.learnedSplits)?.pinned == true) {
            frames
        } else { nil }
        let balancerPlan = protected.isEmpty && (left.count == 1 || !preCloseStacked || !allFullCross)
            ? SplitBalancer.rebalanceAfterClose(survivors: current, closed: closed.map(\.frame),
                                                usable: usable, gap: display.profile.gap, portrait: display.range.isPortrait)
            : nil
        var usedLearned = false
        var goals = current
        var rebuiltGrid = false
        let soloPolicy = protected.isEmpty && left.count == 1 ? settings.effectiveSoloLayout(on: display) : nil
        if let soloPolicy {
            // Solo preferences never consult the multi-window history, even for a stacked corner.
            goals = [soloPolicy.target(for: left[0].window.bundleID, current: current[0], usable: usable) ?? current[0]]
        } else if let plan = balancerPlan, plan.inTrackCornerClose {
            if settings.splitCornerCloseAction == .restoreSplit, let learned {
                goals = learned
                usedLearned = true
            } else {
                goals = plan.frames
            }
        } else if let learned {
            goals = learned
            usedLearned = true
        } else if protected.isEmpty, allFullCross, let restored = preferredFrames(left, previousFrames: previousFrames) {
            goals = restored
        } else if protected.isEmpty, let plan = balancerPlan, !allFullCross {
            // 2D / mixed / stranded half-height close: unify through SplitBalancer so zero empty corners survive.
            goals = plan.frames
        } else {
            if let filled = SplitFill.frames(filling: closed.map(\.frame), frames: current, gap: display.profile.gap,
                                             requireAll: protected.isEmpty, reserved: protected.map(\.frame)),
               !protected.isEmpty || !filled.indices.contains(where: { first in
                   filled.indices.dropFirst(first + 1).contains { overlapsWindow(filled[first], filled[$0]) }
               }) {
                goals = filled
            } else if protected.isEmpty {
                // A local fill can be blocked by an overlap. Keep the same sizing policy when rebuilding a grid
                // or a configured group. An existing row with no group customisation can retain its learned widths.
                guard completeRead else { return nil }
                let portrait = display.range.isPortrait
                left = onScreenOrder(left, portrait: portrait)
                let frames = left.map(\.frame)
                let original = group.map(\.frame)
                let baseline = original.first ?? .zero
                let crossesBands = original.contains { frame in
                    if portrait { return abs(frame.minX - baseline.minX) > 2 || abs(frame.maxX - baseline.maxX) > 2 }
                    return abs(frame.minY - baseline.minY) > 2 || abs(frame.maxY - baseline.maxY) > 2
                }
                if crossesBands || display.profile.groupLayout != nil {
                    guard let plan = GroupTiling.plan(for: frames, display: display) else { return nil }
                    goals = plan.frames
                    rebuiltGrid = plan.isGrid
                } else {
                    let even = GridGeometry.tiles(left.count, display: display)
                    let seeds = SplitFill.startingFrames(frames, in: even, portrait: portrait)
                    goals = preferredFrames(Array(zip(left.map(\.window), seeds)), previousFrames: even) ?? even
                }
                lifecycleLog.notice("Window recovery rebuilding managed tiles: no neighbour could fill the vacancy")
            }
        }
        if usedLearned { used = [SplitKey(left, on: display)] }
        return ClosePlan(survivors: left, goals: goals, used: used, usedLearned: usedLearned,
                         soloPolicy: soloPolicy, rebuiltGrid: rebuiltGrid)
    }
}
