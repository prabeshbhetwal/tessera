import Foundation

/// When a system event happened, on the uptime clock. Apple's header calls an event's stamp "roughly, nanoseconds since
/// startup", and a mouse on Apple silicon was measured to give just that (macOS 27.4). Some developers report
/// `mach_absolute_time` ticks instead, which aren't nanoseconds there, so both are understood.
public enum EventTime {
    /// Nanoseconds in one tick: 1 on Intel, about 41.7 on Apple silicon.
    public static let timebase: Double = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 else { return 1 }
        return Double(info.numer) / Double(info.denom)
    }()

    /// Seconds of uptime at which an event stamped `stamp` happened, or nil when neither reading makes it `age` old at `now`.
    /// The readings can't be mistaken for each other: they differ by the timebase, so the wrong one is out by most of the
    /// uptime. Only in the first second or so after startup could both be recent.
    public static func seconds(_ stamp: UInt64, now: Double, age: ClosedRange<Double>, timebase: Double = timebase) -> Double? {
        let nanoseconds = Double(stamp) / 1e9
        return [nanoseconds, nanoseconds * timebase].first { age.contains(now - $0) }
    }
}
