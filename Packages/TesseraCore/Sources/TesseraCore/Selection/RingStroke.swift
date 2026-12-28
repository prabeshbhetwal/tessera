import CoreGraphics
import Foundation

/// Pointer intent for one Ring gesture. The inputs are unclipped pointer positions and monotonic seconds.
public struct RingStroke: Sendable {
    public static let flickSpeed = 650.0  // points per second
    public static let slowSpeed = 400.0
    public static let speedWindow = 0.032
    public static let slowTime = 0.045
    public static let dwellTime = 0.250

    public let origin: CGPoint
    public private(set) var cursor: CGPoint
    private var timestamp: TimeInterval
    private var sampledDistance: Double = 0
    private var speed = 0.0
    private var lastMotion: TimeInterval
    private var motionOrigin: CGPoint
    private var slowMotion: (time: TimeInterval, origin: CGPoint)?
    private var pointing = false

    public init(origin: CGPoint, at time: TimeInterval) {
        self.origin = origin
        cursor = origin
        motionOrigin = origin
        timestamp = time
        lastMotion = time
    }

    public var distance: Double { hypot(cursor.x - origin.x, cursor.y - origin.y) }

    public mutating func move(to point: CGPoint, at time: TimeInterval, ring: RingSettings) {
        let time = max(timestamp, time)
        let elapsed = time - timestamp
        let wasBeyondThreshold = sampledDistance >= ring.flickDistance
        if let deadline = pointingDeadline(ring: ring), time >= deadline { pointing = true }
        cursor = point
        timestamp = time

        if distance < max(ring.cancelRadius, ring.flickDistance - SelectionEngine.pointHysteresis) {
            pointing = false
            slowMotion = nil
        }
        if hypot(point.x - motionOrigin.x, point.y - motionOrigin.y) >= SelectionEngine.jitterTolerance {
            lastMotion = time
            motionOrigin = point
        }
        // Samples with identical timestamps still contribute their distance to the next interval.
        guard elapsed > 0 else { return }
        let weight = 1 - exp(-elapsed / Self.speedWindow)
        // Inward movement slows the stroke without carrying negative speed into an opposite flick.
        speed = max(0, speed + ((distance - sampledDistance) / elapsed - speed) * weight)
        sampledDistance = distance
        guard !pointing, distance >= ring.flickDistance else { return }
        if !wasBeyondThreshold, speed < Self.flickSpeed {
            pointing = true
        } else if speed <= Self.slowSpeed {
            let start = slowMotion ?? (time: time, origin: point)
            slowMotion = start
            // Both ends of the interval can jitter. Compare net displacement from its fixed start.
            if time - start.time >= Self.slowTime,
               hypot(point.x - start.origin.x, point.y - start.origin.y) >= 2 * SelectionEngine.jitterTolerance {
                pointing = true
            }
        } else {
            slowMotion = nil
        }
    }

    public mutating func beginPointing() { pointing = true }

    public func pointingDeadline(ring: RingSettings) -> TimeInterval? {
        guard ring.directions, ring.pointing, !pointing, distance >= ring.flickDistance else { return nil }
        return lastMotion + Self.dwellTime
    }

    public func isPointing(at time: TimeInterval, ring: RingSettings) -> Bool {
        guard ring.pointing, distance >= ring.cancelRadius else { return false }
        return !ring.directions || pointing || pointingDeadline(ring: ring).map { time >= $0 } == true
    }
}
