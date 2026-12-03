import Foundation
import IOKit
import IOKit.hid

/// Reads the lid (hinge) angle sensor: Apple HID device 0x05AC/0x8104 on the
/// standard Sensor usage page (0x20, usage 0x8A). The angle in whole degrees is
/// in feature report 1, bytes 1–2 (little-endian). Method from
/// github.com/samhenrigold/LidAngleSensor. The sensor only answers when polled.
public final class LidReader {
    public var onAngle: ((Double, Double) -> Void)?
    public private(set) var ok = false
    public private(set) var hz: Double = 0

    private var manager: IOHIDManager?
    private var device: IOHIDDevice?
    private var timer: DispatchSourceTimer?
    private let queue = DispatchQueue(label: "tapper.lid", qos: .userInitiated)

    public init() {}

    public func start(hz: Double = 100) -> String? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matching: [String: Any] = [
            kIOHIDVendorIDKey: 0x05AC,
            kIOHIDProductIDKey: 0x8104,
            kIOHIDPrimaryUsagePageKey: 0x20,
            kIOHIDPrimaryUsageKey: 0x8A,
        ]
        IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
        IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        self.manager = manager

        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>, let device = devices.first else {
            return "lid: angle sensor not found on this Mac"
        }
        guard IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone)) == kIOReturnSuccess else {
            return "lid: could not open angle sensor"
        }
        self.device = device
        self.hz = hz
        ok = true

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: 1.0 / hz, leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in self?.poll() }
        timer.resume()
        self.timer = timer
        return nil
    }

    private func poll() {
        guard let device else { return }
        var report = [UInt8](repeating: 0, count: 8)
        var length = CFIndex(report.count)
        let result = IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, 1, &report, &length)
        guard result == kIOReturnSuccess, length >= 3 else { return }
        let angle = Double(UInt16(report[2]) << 8 | UInt16(report[1]))
        onAngle?(Clock.now(), angle)
    }
}
