import Testing
@testable import TesseraCore

@Suite struct EventTimeTests {
    /// An Apple silicon Mac, 24 million ticks a second, up for almost four days.
    private let timebase = 125.0 / 3, now = 333_843.0
    private let drag = -0.01...1.0, ring = 0...0.250

    private func read(_ stamp: Double, age: ClosedRange<Double>, now: Double? = nil, timebase: Double? = nil) -> Double? {
        EventTime.seconds(UInt64(stamp), now: now ?? self.now, age: age, timebase: timebase ?? self.timebase)
    }

    private func isNear(_ value: Double?, _ expected: Double) -> Bool {
        guard let value else { return false }
        return abs(value - expected) < 0.000_01
    }

    @Test func nanosecondsAreTakenAsTheyAre() {
        for age in [0.0, 0.1, 0.2] {
            #expect(isNear(read((now - age) * 1e9, age: drag), now - age))
            #expect(isNear(read((now - age) * 1e9, age: ring), now - age))
        }
    }

    @Test func ticksAreConverted() {
        // As `mach_absolute_time` counts them: 24 a microsecond.
        for age in [0.0, 0.1, 0.2] {
            #expect(isNear(read((now - age) * 24e6, age: drag), now - age))
        }
        #expect(isNear(read((now - 0.1) * 24e6, age: ring), now - 0.1))
    }

    @Test func aMissingStampSaysNothing() {
        #expect(read(0, age: drag) == nil)
        #expect(read(0, age: ring) == nil)
    }

    @Test func aStampThatIsTooOldOrStillToComeSaysNothing() {
        for unit in [1e9, 24e6] {
            #expect(read((now - 30) * unit, age: drag) == nil)
            #expect(read((now + 600) * unit, age: drag) == nil)
            #expect(read((now - 0.3) * unit, age: ring) == nil)
        }
    }

    /// The wrong reading is out by most of the uptime, so it is never credible once the Mac has been up for two seconds.
    @Test func oneUnitIsNeverMistakenForTheOther() {
        for uptime in [2.0, 60, 3600, 333_843, 30_000_000] {
            let ticksAsNanoseconds = uptime * 24e6 / 1e9, nanosecondsAsTicks = uptime * timebase
            #expect(!drag.contains(uptime - ticksAsNanoseconds))
            #expect(!drag.contains(uptime - nanosecondsAsTicks))
            #expect(isNear(read(uptime * 24e6, age: drag, now: uptime), uptime))
            #expect(isNear(read(uptime * 1e9, age: drag, now: uptime), uptime))
        }
    }

    @Test func onIntelBothReadingsAgree() {
        #expect(isNear(read((now - 0.1) * 1e9, age: drag, timebase: 1), now - 0.1))
    }
}
