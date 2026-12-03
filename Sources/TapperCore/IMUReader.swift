import Foundation
import IOKit
import IOKit.hid

/// Reads the undocumented Apple Silicon motion sensor that sits behind the SPU.
///
/// - accelerometer: vendor usage page 0xFF00, usage 3
/// - gyroscope:     vendor usage page 0xFF00, usage 9
///
/// Both send 22-byte reports with x/y/z as little-endian Int32 at byte
/// offsets 6, 10 and 14, scaled by 1/65536. Units: accel in g, gyro in
/// degrees per second. Each runs at about 800 Hz once the driver is woken.
public final class IMUReader {
    public enum Kind: String, Sendable { case accel, gyro }

    public var onSample: ((Kind, Double, Double, Double, Double) -> Void)?
    public private(set) var accelOK = false
    public private(set) var gyroOK = false
    /// Clock time of the newest accelerometer report. Used by the watchdog.
    public var lastAccelTime: Double = 0

    fileprivate final class Context {
        unowned let reader: IMUReader
        let kind: Kind
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
        init(reader: IMUReader, kind: Kind) {
            self.reader = reader
            self.kind = kind
        }
        deinit { buffer.deallocate() }
    }

    private var devices: [IOHIDDevice] = []
    private var contexts: [Context] = []
    private var thread: Thread?

    /// The sensors sleep until these properties are set on the SPU driver.
    /// Safe to call again (for example after the Mac wakes from sleep).
    public static func wakeDrivers() {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDriver"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            setProperty(service, "SensorPropertyReportingState", 1)
            setProperty(service, "SensorPropertyPowerState", 1)
            setProperty(service, "ReportInterval", 1250) // microseconds, 800 Hz
            IOObjectRelease(service)
        }
    }

    private static func setProperty(_ service: io_service_t, _ key: String, _ value: Int32) {
        var v = value
        if let number = CFNumberCreate(kCFAllocatorDefault, .sInt32Type, &v) {
            IORegistryEntrySetCFProperty(service, key as CFString, number)
        }
    }

    private static func intProperty(_ service: io_service_t, _ key: String) -> Int? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
    }

    private static func findService(usage: Int) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSPUHIDDevice"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != 0 {
            if intProperty(service, "PrimaryUsagePage") == 0xFF00,
               intProperty(service, "PrimaryUsage") == usage,
               intProperty(service, "MaxInputReportSize") == 22 {
                return service
            }
            IOObjectRelease(service)
        }
        return nil
    }

    /// Opens both sensors. Returns a list of problems (empty when all is well).
    public init() {}

    public func start() -> [String] {
        Self.wakeDrivers()
        var problems: [String] = []

        for (kind, usage) in [(Kind.accel, 3), (Kind.gyro, 9)] {
            guard let service = Self.findService(usage: usage) else {
                problems.append("\(kind.rawValue): sensor not found on this Mac")
                continue
            }
            defer { IOObjectRelease(service) }
            guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
                problems.append("\(kind.rawValue): could not create HID device")
                continue
            }
            let result = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
            guard result == kIOReturnSuccess else {
                problems.append("\(kind.rawValue): open failed (0x\(String(UInt32(bitPattern: result), radix: 16)))")
                continue
            }
            let context = Context(reader: self, kind: kind)
            IOHIDDeviceRegisterInputReportWithTimeStampCallback(
                device, context.buffer, 4096, imuReportCallback,
                Unmanaged.passUnretained(context).toOpaque()
            )
            devices.append(device)
            contexts.append(context)
            if kind == .accel { accelOK = true } else { gyroOK = true }
        }

        guard !devices.isEmpty else { return problems }
        let devs = devices
        let thread = Thread {
            let runLoop = CFRunLoopGetCurrent()!
            for d in devs {
                IOHIDDeviceScheduleWithRunLoop(d, runLoop, CFRunLoopMode.defaultMode.rawValue)
            }
            CFRunLoopRun()
        }
        thread.name = "tapper.imu"
        thread.qualityOfService = .userInteractive
        thread.start()
        self.thread = thread
        return problems
    }

    fileprivate func handle(_ context: Context, _ report: UnsafeMutablePointer<UInt8>, _ length: Int, _ timestamp: UInt64) {
        guard length >= 18 else { return }
        let now = Clock.now()
        var t = timestamp != 0 ? Clock.seconds(fromHost: timestamp) : now
        if abs(t - now) > 0.5 { t = now } // guard against an unexpected timestamp base

        func int32(at offset: Int) -> Double {
            let b0 = UInt32(report[offset])
            let b1 = UInt32(report[offset + 1]) << 8
            let b2 = UInt32(report[offset + 2]) << 16
            let b3 = UInt32(report[offset + 3]) << 24
            return Double(Int32(bitPattern: b0 | b1 | b2 | b3)) / 65536.0
        }
        let x = int32(at: 6), y = int32(at: 10), z = int32(at: 14)
        if context.kind == .accel { lastAccelTime = t }
        onSample?(context.kind, t, x, y, z)
    }
}

private let imuReportCallback: IOHIDReportWithTimeStampCallback = { context, _, _, _, _, report, length, timestamp in
    guard let context else { return }
    let ctx = Unmanaged<IMUReader.Context>.fromOpaque(context).takeUnretainedValue()
    ctx.reader.handle(ctx, report, length, timestamp)
}
