import CoreGraphics
import Foundation

/// Pointer intent for one Ring gesture. The inputs are unclipped pointer positions and monotonic seconds.
public struct RingStroke: Sendable {
    public static let flickSpeed = 650.0  // points per second
    public static let slowSpeed = 400.0
    public static let speedWindow = 0.032
    public static let slowTime = 0.045
    public static let dwellTime = 0.120

    public let origin: CGPoint
    public private(set) var cursor: CGPoint
    private var timestamp: TimeInterval
    private var speed = 0.0
    private var lastMotion: TimeInterval
    private var motionOrigin: CGPoint
    private var slowSince: TimeInterval?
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
        let previousDistance = distance
        let wasBeyondThreshold = previousDistance >= ring.flickDistance
        if let deadline = pointingDeadline(ring: ring), time >= deadline { pointing = true }
        cursor = point
        timestamp = time

        if distance < ring.cancelRadius {
            pointing = false
            slowSince = nil
        }
        if hypot(point.x - motionOrigin.x, point.y - motionOrigin.y) >= SelectionEngine.jitterTolerance {
            lastMotion = time
            motionOrigin = point
        }
        if elapsed > 0 {
            // Use outward progress so a sustained bend or reversal slows a flick. Weight by elapsed time
            // so fast and coalesced event streams smooth over the same interval.
            let weight = 1 - exp(-elapsed / Self.speedWindow)
            speed += ((distance - previousDistance) / elapsed - speed) * weight
        }
        guard !pointing, distance >= ring.flickDistance else { return }
        if !wasBeyondThreshold, speed < Self.flickSpeed {
            pointing = true
        } else if speed <= Self.slowSpeed {
            let start = slowSince ?? time
            slowSince = start
            if time - start >= Self.slowTime { pointing = true }
        } else {
            slowSince = nil
        }
    }

    public func pointingDeadline(ring: RingSettings) -> TimeInterval? {
        guard ring.directions, ring.pointing, !pointing, distance >= ring.flickDistance else { return nil }
        return lastMotion + Self.dwellTime
    }

    public func isPointing(at time: TimeInterval, ring: RingSettings) -> Bool {
        guard ring.pointing, distance >= ring.cancelRadius else { return false }
        return !ring.directions || pointing || pointingDeadline(ring: ring).map { time >= $0 } == true
    }
}
