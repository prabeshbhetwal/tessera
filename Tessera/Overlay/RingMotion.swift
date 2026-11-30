import CoreGraphics
import Foundation

/// The dial's motion is sampled only when the selected direction changes.
struct RingMotion {
    static let count = 8
    static let orbitDuration = 0.28
    static let tailDelay = 0.048
    static let sampleDuration = orbitDuration + tailDelay
    static let sampleCount = 40
    private static let selectedGain = 0.16
    private static let selectedPulse = 0.11
    static let maximumScale = CGFloat(1 + selectedGain + selectedPulse)
    static let maximumLift: CGFloat = 4.4

    struct Glyph: Equatable {
        let scale: CGFloat
        let lift: CGFloat
    }

    struct Orbit: Equatable {
        let angle: Double
        let tail: Double
        let tailOpacity: Float
    }

    private struct Lift {
        var from = 0.0
        var to = 0.0
        var start = 0.0

        func at(_ time: Double) -> Double {
            let t = RingMotion.clamp((time - start) / (to > from ? 0.14 : 0.10))
            return from + (to - from) * t * t * (3 - 2 * t)
        }
    }

    private struct Turn {
        let start: Double
        let from: Double
        let distance: Double

        func at(_ time: Double) -> Double {
            let t = RingMotion.clamp((time - start) / RingMotion.orbitDuration)
            let eased = t == 1 ? 1 : 1 - exp(-5 * t) * cos(4.4 * t)
            return from + distance * eased
        }
    }

    private(set) var active: Int?
    private var lifts = Array(repeating: Lift(), count: count)
    private var pulses: [(index: Int, start: Double)] = []
    private var turns: [Turn] = []

    @discardableResult mutating func select(_ index: Int?, at time: Double) -> Bool {
        guard index != active else { return false }
        if let active { lifts[active] = Lift(from: lifts[active].at(time), to: 0, start: time) }
        active = index
        pulses.removeAll { time - $0.start >= 0.287 }
        guard let index else {
            turns.removeAll()
            return true
        }
        lifts[index] = Lift(from: lifts[index].at(time), to: Self.selectedGain, start: time)
        pulses.append((index, time))

        let prior = angle(at: time) ?? Double(index)
        let tailStart = time - Self.tailDelay
        // Keep the turn the trail is still following when the cursor reverses quickly.
        if let needed = turns.lastIndex(where: { $0.start <= tailStart }), needed > 0 {
            turns.removeFirst(needed)
        }
        turns.append(Turn(start: time, from: prior, distance: Self.shortestDelta(from: prior, to: Double(index))))
        return true
    }

    func glyph(_ index: Int, at time: Double) -> Glyph {
        var pulse = 0.0, lift = 0.0
        for event in pulses {
            let difference = abs(event.index - index)
            let distance = min(difference, Self.count - difference)
            guard distance <= 1 else { continue }
            let q = (time - event.start - (distance == 0 ? 0 : 0.052)) / (distance == 0 ? 0.245 : 0.235)
            guard q > 0, q < 1 else { continue }
            let envelope = sin(.pi * q)
            let wave = envelope * envelope
            pulse = max(pulse, wave * (distance == 0 ? Self.selectedPulse : 0.095))
            lift = max(lift, wave * (distance == 0 ? Self.maximumLift : 2.8))
        }
        return Glyph(scale: 1 + lifts[index].at(time) + pulse, lift: lift)
    }

    func orbit(at time: Double) -> Orbit? {
        guard let current = angle(at: time), let tail = angle(at: time - Self.tailDelay) else { return nil }
        let distance = abs(Self.shortestDelta(from: tail, to: current))
        return Orbit(angle: current, tail: tail, tailOpacity: distance > 0.015 ? Float(min(0.38, distance)) : 0)
    }

    static func shortestDelta(from: Double, to: Double) -> Double {
        let period = Double(count)
        let shifted = (to - from + period / 2).truncatingRemainder(dividingBy: period)
        return (shifted + period).truncatingRemainder(dividingBy: period) - period / 2
    }

    private func angle(at time: Double) -> Double? {
        (turns.last { $0.start <= time } ?? turns.first)?.at(time)
    }

    private static func clamp(_ value: Double) -> Double { min(max(0, value), 1) }
}
