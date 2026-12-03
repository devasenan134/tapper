import Darwin

/// One shared clock for every sensor, in seconds since the recorder started.
/// HID reports and audio buffers both carry mach host timestamps, so all
/// streams line up on the same timeline.
public enum Clock {
    private static let ticksToNanos: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        return Double(info.numer) / Double(info.denom)
    }()

    public static let origin: UInt64 = mach_absolute_time()

    public static func seconds(fromHost host: UInt64) -> Double {
        (Double(host) - Double(origin)) * ticksToNanos / 1e9
    }

    public static func now() -> Double {
        seconds(fromHost: mach_absolute_time())
    }
}
