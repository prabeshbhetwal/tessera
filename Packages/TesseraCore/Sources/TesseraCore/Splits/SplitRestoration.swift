import CoreGraphics
import Foundation

/// Restores individual app sizes when no exact split matches the surviving windows.
public enum SplitRestoration {
    /// Keeps the surviving row or column in its current order and allocates its space in resize-frequency order.
    /// Returns nil if the geometry is unsuitable or there are no remembered sizes for these apps on this display.
    public static func frames(windows: [(bundleID: String?, frame: CGRect)], usable: CGRect, gap: Double,
                              portrait: Bool, display: String, splits: [LearnedSplit],
                              previousFrames: [CGRect] = []) -> [CGRect]? {
        restore(windows: windows, usable: usable, gap: gap, portrait: portrait, display: display, splits: splits,
                previousFrames: previousFrames)?.frames
    }

    /// `frames`, plus the splits the sizes came from.
    public static func restore(windows: [(bundleID: String?, frame: CGRect)], usable: CGRect, gap: Double,
                               portrait: Bool, display: String, splits: [LearnedSplit],
                               previousFrames: [CGRect] = []) -> (frames: [CGRect], used: Set<SplitKey>)? {
        guard !windows.isEmpty, gap.isFinite, gap >= 0, usable.isFiniteAndPositive else { return nil }
        let current = windows.map(\.frame)
        guard current.allSatisfy({ $0.isFiniteAndPositive && $0.intersection(usable).isFiniteAndPositive }),
              !SplitReflow.stacked(current),
              previousFrames.allSatisfy(\.isFiniteAndPositive),
              let axis = [Axis(vertical: portrait), Axis(vertical: !portrait)].first(where: {
                  $0.isSingleLine(current) && (previousFrames.isEmpty || $0.isSingleLine(previousFrames))
              }) else { return nil }
        let bounds = axis.along(usable)
        let minimum = SplitReflow.minimumSide
        let budget = bounds.length - gap * Double(current.count - 1)
        guard budget >= minimum * Double(current.count) else { return nil }

        let preferences = preferences(for: windows, along: axis, usable: usable, gap: gap, display: display, splits: splits)
        guard !preferences.isEmpty else { return nil }
        let order = current.indices.sorted { lhs, rhs in
            let (first, second) = (axis.along(current[lhs]).lo, axis.along(current[rhs]).lo)
            return first == second ? lhs < rhs : first < second
        }
        let ranked = order.enumerated().compactMap { position, index in
            preferences[index].map { (position: position, index: index, preference: $0) }
        }.sorted { lhs, rhs in
            let (first, second) = (lhs.preference, rhs.preference)
            if first.resizeCount != second.resizeCount { return first.resizeCount > second.resizeCount }
            if first.savedCount != second.savedCount { return first.savedCount > second.savedCount }
            if first.relatedCount != second.relatedCount { return first.relatedCount > second.relatedCount }
            if first.updated != second.updated { return first.updated > second.updated }
            return lhs.position < rhs.position
        }

        // Start with the widths or heights that are already working for these windows. Free space goes to
        // remembered sizes in order; a window without a preference keeps its existing size.
        var sizes = current.map { max(minimum, axis.along($0).length) }
        for candidate in ranked where candidate.preference.canContract {
            sizes[candidate.index] = min(sizes[candidate.index], max(minimum, candidate.preference.size))
        }
        var spare = budget - sizes.reduce(0, +)
        guard spare >= -0.0001 else { return nil }
        spare = max(0, spare)
        for candidate in ranked {
            let index = candidate.index
            let extra = min(max(0, candidate.preference.size - sizes[index]), spare)
            sizes[index] += extra
            spare -= extra
        }

        // In a previously packed group the departed window's slot should disappear once preferences are met,
        // including when a single survivor remains. Give any excess to an unranked survivor (frontmost first),
        // or the lowest-priority preference. A deliberately inset split keeps its empty space.
        if spare > 0, axis.coversLine(previousFrames, within: usable, gap: gap),
           let recipient = current.indices.first(where: { preferences[$0] == nil }) ?? ranked.last?.index {
            sizes[recipient] += spare
            spare = 0
        }

        var result = current
        var cursor = bounds.lo
        for index in order {
            // Use leftover space to keep existing positions as far as the restored sizes allow.
            let leadingSpace = min(max(0, axis.along(current[index]).lo - cursor), spare)
            spare -= leadingSpace
            let start = cursor + leadingSpace
            result[index] = axis.place(current[index], at: start, size: sizes[index], within: usable)
            cursor = start + sizes[index] + gap
        }
        return (result, preferences.values.reduce(into: []) { $0.formUnion($1.sources) })
    }

    private struct Preference {
        let sources: Set<SplitKey>
        let size: Double
        let resizeCount: Int
        let savedCount: Int
        let relatedCount: Int
        let updated: Date

        var canContract: Bool { resizeCount > 0 || relatedCount > 0 }
    }

    private struct Observation {
        let size: Double
        var count: Int
        let updated: Date
        let relatedCount: Int
        var sources: Set<SplitKey>

        init(size: Double, count: Int, updated: Date, relatedCount: Int = 0, source: SplitKey) {
            self.size = size
            self.count = count
            self.updated = updated
            self.relatedCount = relatedCount
            sources = [source]
        }
    }

    private static func preferences(for windows: [(bundleID: String?, frame: CGRect)], along axis: Axis,
                                    usable: CGRect, gap: Double, display: String, splits: [LearnedSplit]) -> [Int: Preference] {
        guard !DisplayID.isTransientStorageKey(display) else { return [:] }
        let apps = Dictionary(grouping: windows.indices.filter { index in
            windows[index].bundleID.map { $0 != SplitKey.unknownApp } ?? false
        }, by: { windows[$0].bundleID ?? SplitKey.unknownApp })
        let current = windows.map { UnitRect($0.frame, in: usable) }
        let survivors = Dictionary(grouping: windows.map { $0.bundleID ?? SplitKey.unknownApp }, by: { $0 })
        let legacyTolerance = max(SplitResizePreference.sizeTolerance, axis.along(usable).length * 0.02)
        var manual = [[Observation]](repeating: [], count: windows.count)
        var saved = manual
        var appCounts: [String: Int] = [:]

        for split in splits where split.key.display == display {
            // A multi-window column width must never shrink or size a lone surviving window,
            // and a single-window frame must never size a window inside a multi-window group.
            guard (windows.count == 1) == (split.slots.count == 1) else { continue }
            guard split.slots.map(\.bundleID).sorted() == split.key.apps,
                  split.slots.allSatisfy({ $0.rect.isUsableForRestoration }) else { continue }
            let slots = Dictionary(grouping: split.slots, by: \.bundleID)
            let related = split.slots.count > 1 && slots.allSatisfy {
                $0.value.count <= (survivors[$0.key]?.count ?? 0)
            } ? split.slots.count - 1 : 0
            let shape = LegacyShape(frames: split.slots.map { $0.rect.absolute(in: usable) },
                                    axis: axis, usable: usable, gap: gap)
            let recorded = (split.resizePreferences ?? []).suffix(SplitResizePreference.capacity).filter {
                $0.count > 0 && $0.slot.rect.isUsableForRestoration && slots[$0.slot.bundleID] != nil
            }
            let resizeHistory = Dictionary(grouping: recorded, by: \.slot.bundleID)
            for (app, windowIndices) in apps {
                guard let appSlots = slots[app] else { continue }
                let matches = pair(windowIndices, in: current, with: appSlots)
                if let shape {
                    for (slot, index) in matches {
                        let size = axis.along(appSlots[slot].rect.absolute(in: usable)).length
                        guard shape.isInformative(size, related: related > 0) else { continue }
                        saved[index].append(Observation(size: size, count: 1, updated: split.updated, relatedCount: related,
                                                        source: split.key))
                    }
                }
                for sample in resizeHistory[app] ?? [] {
                    guard let slot = LearnedSplit.closestSlot(to: sample.slot.rect, among: appSlots),
                          let index = matches[slot] else { continue }
                    let count = min(sample.count, SplitResizePreference.maximumCount)
                    appCounts[app, default: 0] += count
                    let size = axis.along(sample.slot.rect.absolute(in: usable)).length
                    manual[index].append(Observation(size: size, count: count, updated: sample.updated, source: split.key))
                }
            }
        }

        var result: [Int: Preference] = [:]
        for (app, indices) in apps {
            for index in indices {
                let authored = !manual[index].isEmpty
                let relatedCount = saved[index].map(\.relatedCount).max() ?? 0
                let observations = authored ? manual[index] : saved[index].filter { $0.relatedCount == relatedCount }
                let tolerance = authored ? SplitResizePreference.sizeTolerance : legacyTolerance
                guard let mode = mostOftenObserved(observations, tolerance: tolerance) else { continue }
                let resizeCount = authored ? appCounts[app, default: 0] : 0
                result[index] = Preference(sources: mode.sources, size: mode.size, resizeCount: resizeCount, savedCount: saved[index].count,
                                           relatedCount: mode.relatedCount, updated: mode.updated)
            }
        }
        return result
    }

    private static func mostOftenObserved(_ observations: [Observation], tolerance: Double) -> Observation? {
        var sizes: [Observation] = []
        for sample in observations.sorted(by: { lhs, rhs in
            lhs.updated == rhs.updated ? lhs.size < rhs.size : lhs.updated > rhs.updated
        }) {
            if let index = sizes.firstIndex(where: { abs($0.size - sample.size) <= tolerance }) {
                sizes[index].count += sample.count
                sizes[index].sources.formUnion(sample.sources)
            } else {
                sizes.append(sample)
            }
        }
        return sizes.max { lhs, rhs in
            lhs.count == rhs.count ? lhs.updated < rhs.updated : lhs.count < rhs.count
        }
    }

    /// Legacy settings have no authorship data. Unequal or deliberately inset splits carry size evidence;
    /// an ordinary evenly tiled row has no evidence of choosing a particular app size.
    private struct LegacyShape {
        let mean: Double
        let tolerance: Double
        let unequal: Bool
        let inset: Bool

        init?(frames: [CGRect], axis: Axis, usable: CGRect, gap: Double) {
            guard !frames.isEmpty, axis.isSingleLine(frames), !SplitReflow.stacked(frames) else { return nil }
            let sizes = frames.map { axis.along($0).length }
            let occupied = sizes.reduce(0, +)
            let extent = axis.along(usable).length
            let average = occupied / Double(frames.count)
            let threshold = max(SplitResizePreference.sizeTolerance, average * 0.05)
            mean = average
            tolerance = threshold
            unequal = sizes.contains { abs($0 - average) > threshold }
            inset = extent - occupied - gap * Double(frames.count - 1) > extent * 0.05
        }

        func isInformative(_ size: Double, related: Bool) -> Bool {
            inset || (related && unequal) || abs(size - mean) > tolerance
        }
    }

    /// Match repeated instances of an app one-to-one, starting with the closest window and saved slot.
    private static func pair(_ indices: [Int], in current: [UnitRect], with slots: [Slot]) -> [Int: Int] {
        let choices = indices.flatMap { window in
            slots.indices.map { slot in
                (window: window, slot: slot, distance: current[window].centreDistance(to: slots[slot].rect))
            }
        }.sorted { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.window != rhs.window { return lhs.window < rhs.window }
            return lhs.slot < rhs.slot
        }
        var matched: [Int: Int] = [:]
        var used = Set<Int>()
        for choice in choices where matched[choice.slot] == nil && used.insert(choice.window).inserted {
            matched[choice.slot] = choice.window
        }
        return matched
    }

    private struct Axis {
        let vertical: Bool

        func along(_ rect: CGRect) -> Interval {
            vertical ? Interval(lo: -rect.maxY, hi: -rect.minY) : Interval(lo: rect.minX, hi: rect.maxX)
        }

        func across(_ rect: CGRect) -> Interval {
            vertical ? Interval(lo: rect.minX, hi: rect.maxX) : Interval(lo: rect.minY, hi: rect.maxY)
        }

        func isSingleLine(_ frames: [CGRect]) -> Bool {
            frames.indices.allSatisfy { index in
                frames.indices.dropFirst(index + 1).allSatisfy {
                    across(frames[index]).sharesBand(with: across(frames[$0]))
                }
            }
        }

        func coversLine(_ frames: [CGRect], within usable: CGRect, gap: Double) -> Bool {
            guard !frames.isEmpty, frames.allSatisfy({ $0.isFiniteAndPositive }), isSingleLine(frames) else { return false }
            let bounds = along(usable)
            let spans = frames.map(along).sorted { $0.lo < $1.lo }
            // Match SplitLearner's edge and seam tolerance. A slightly short landing in a packed
            // row must not turn a whole departed tile into an intentional inset.
            let reach = gap + SplitReflow.slack
            guard let first = spans.first, abs(first.lo - bounds.lo) <= reach else { return false }
            var end = first.hi
            for span in spans.dropFirst() {
                guard span.lo <= end + reach else { return false }
                end = max(end, span.hi)
            }
            return abs(end - bounds.hi) <= reach
        }

        func place(_ frame: CGRect, at start: Double, size: Double, within usable: CGRect) -> CGRect {
            let cross = across(frame), available = across(usable)
            let crossSize = min(cross.length, available.length)
            let crossStart = min(max(cross.lo, available.lo), available.hi - crossSize)
            return vertical
                ? CGRect(x: crossStart, y: -start - size, width: crossSize, height: size)
                : CGRect(x: start, y: crossStart, width: size, height: crossSize)
        }
    }
}

private extension CGRect {
    var isFiniteAndPositive: Bool {
        [minX, maxX, minY, maxY].allSatisfy(\.isFinite) && width > 0 && height > 0
    }
}
