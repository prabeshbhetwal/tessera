import CoreGraphics

extension GroupTiling {
    /// A reserved slot is a hard boundary, including when an app rounds its requested size.
    public static func keepsClear(_ frames: [CGRect], of reserved: [CGRect]) -> Bool {
        reserved.allSatisfy { slot in
            !frames.contains { frame in
                let overlap = frame.intersection(slot)
                return overlap.width >= 1 && overlap.height >= 1
            }
        }
    }

    /// If a normal join would cover a reserved slot, share an existing row (a column
    /// on portrait displays) on one side of it. Keep the rest of the display intact.
    public static func sharingTiles(_ frames: [CGRect], newcomers: Set<Int>, reserved: [CGRect],
                                    on display: DisplayContext, allowPerpendicular: Bool = true) -> [CGRect]? {
        sharingPlan(frames, newcomers: newcomers, reserved: reserved, on: display, allowPerpendicular: allowPerpendicular)?.frames
    }

    /// Only the redistributed run has to satisfy the minimum for newly arranged tiles.
    public static func sharingPlan(_ frames: [CGRect], newcomers: Set<Int>, reserved: [CGRect],
                                   on display: DisplayContext, allowPerpendicular: Bool = true)
        -> (frames: [CGRect], members: [Int])? {
        guard !reserved.isEmpty, !newcomers.isEmpty, newcomers.isSubset(of: frames.indices),
              frames.count + reserved.count <= capacity(on: display) else { return nil }
        let existing = frames.indices.filter { !newcomers.contains($0) }
        guard !existing.isEmpty, acceptsLearnedFrames(existing.map { frames[$0] } + reserved, on: display) else { return nil }
        let vertical = display.range.isPortrait
        if let goals = shareRun(frames, newcomers, reserved, on: display, vertical: vertical) { return goals }
        guard allowPerpendicular, display.profile.groupLayout?.preference != .sideBySide else { return nil }
        return shareRun(frames, newcomers, reserved, on: display, vertical: !vertical)
    }

    private static func shareRun(_ frames: [CGRect], _ newcomers: Set<Int>, _ reserved: [CGRect],
                                 on display: DisplayContext, vertical: Bool) -> (frames: [CGRect], members: [Int])? {
        let gap = max(0, display.profile.gap)
        func start(_ frame: CGRect) -> CGFloat { vertical ? -frame.maxY : frame.minX }
        func end(_ frame: CGRect) -> CGFloat { vertical ? -frame.minY : frame.maxX }
        func sameBand(_ a: CGRect, _ b: CGRect) -> Bool {
            vertical
                ? abs(a.minX - b.minX) <= 2 && abs(a.maxX - b.maxX) <= 2
                : abs(a.minY - b.minY) <= 2 && abs(a.maxY - b.maxY) <= 2
        }
        let existing = frames.indices.filter { !newcomers.contains($0) }.sorted { start(frames[$0]) < start(frames[$1]) }

        var runs: [[Int]] = []
        for index in existing {
            if let run = runs.firstIndex(where: { run in
                guard let last = run.last, sameBand(frames[last], frames[index]) else { return false }
                return abs(start(frames[index]) - end(frames[last]) - gap) <= 2
            }) {
                runs[run].append(index)
            } else {
                runs.append([index])
            }
        }

        var best: (distance: CGFloat, frames: [CGRect], members: [Int])?
        for run in runs {
            let area = run.reduce(CGRect.null) { $0.union(frames[$1]) }
            let members = (run + newcomers.sorted()).sorted { a, b in
                let first = start(frames[a]), second = start(frames[b])
                return first == second ? a < b : first < second
            }
            let slots = GridGeometry.tiles(members.count, in: area, gap: gap, portrait: vertical)
            var goals = frames
            for (index, slot) in zip(members, slots) { goals[index] = slot }
            guard keepsClear(goals, of: reserved), preservesMinimumTileSize(members.map { goals[$0] }, on: display),
                  acceptsLearnedFrames(goals + reserved, on: display) else { continue }
            let distance = members.reduce(CGFloat.zero) { sum, i in
                sum + hypot(goals[i].midX - frames[i].midX, goals[i].midY - frames[i].midY)
            }
            if distance < best?.distance ?? .infinity { best = (distance, goals, members) }
        }
        return best.map { ($0.frames, $0.members) }
    }
}
