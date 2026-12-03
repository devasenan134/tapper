import AVFoundation
import CoreGraphics
import Foundation

/// Live keyboard / trackpad activity for the detector.
///
/// Uses exact event times from `InputTap` when key presses are visible
/// (Input Monitoring granted). Otherwise falls back to the system's "seconds
/// since the last event" counters, which on current macOS only update every
/// 0.5 s, so the time window is widened by that much.
public final class LiveInput: InputActivitySource {
    private static let keyTypes: [CGEventType] = [.keyDown, .flagsChanged]
    private static let clickTypes: [CGEventType] = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
    /// How coarse the fallback counters are (s).
    public static let coarseResolution = 0.5

    private let tap = InputTap()
    private let lock = NSLock()
    /// Recent key / click times, newest last (a few seconds' worth).
    private var keyTimes: [Double] = []
    private var clickTimes: [Double] = []
    private var touchTimes: [Double] = []
    private static let keep = 64

    // Times Tapper itself posted key events (for the coarse fallback, which
    // can't tell them apart from real typing).
    private static let ownLock = NSLock()
    nonisolated(unsafe) private static var ownFrom = -Double.infinity
    nonisolated(unsafe) private static var ownTo = -Double.infinity

    /// Call right before posting synthetic key events, and `endSyntheticInput`
    /// right after.
    public static func beginSyntheticInput() {
        ownLock.lock(); ownFrom = Clock.now(); ownTo = .infinity; ownLock.unlock()
    }
    public static func endSyntheticInput() {
        ownLock.lock(); ownTo = Clock.now(); ownLock.unlock()
    }

    /// Every input event the tap sees: time and kind (key, mod, click, …). Event-tap thread.
    public var onInputEvent: ((Double, String) -> Void)?

    /// True when exact key timing is available.
    public var exact: Bool { tap.running && InputTap.hasKeyboardAccess }

    public init() {
        tap.onEvent = { [weak self] t, kind in
            guard let self else { return }
            self.onInputEvent?(t, kind)
            self.lock.lock()
            switch kind {
            case "key", "mod":
                self.keyTimes.append(t)
                if self.keyTimes.count > Self.keep { self.keyTimes.removeFirst() }
            case "click", "rclick":
                self.clickTimes.append(t)
                if self.clickTimes.count > Self.keep { self.clickTimes.removeFirst() }
            case "touch":
                // Gesture events stream at ~100 Hz while fingers are down;
                // one every 20 ms is plenty and keeps ~1.3 s of history.
                if let last = self.touchTimes.last, t - last < 0.02 { break }
                self.touchTimes.append(t)
                if self.touchTimes.count > Self.keep { self.touchTimes.removeFirst() }
            default: break
            }
            self.lock.unlock()
        }
    }

    /// Starts listening for exact key / click times. With `prompt: false` it
    /// only starts if Input Monitoring is already allowed (no system prompt);
    /// call again after the user allows it.
    public func startTap(prompt: Bool = true) {
        guard !tap.running else { return }
        guard prompt || InputTap.hasKeyboardAccess else { return }
        tap.start()
    }

    private func coarseLastTime(of types: [CGEventType]) -> Double {
        let ago = types.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
        return Clock.now() - ago
    }

    public func happened(_ kind: InputKind, from: Double, to: Double) -> Bool {
        // The detector asks 0.15–0.4 s after the tap; keys pressed after `to`
        // (resuming typing right after a tap) must not count against it.
        if exact {
            lock.lock(); defer { lock.unlock() }
            let times = kind == .key ? keyTimes : kind == .click ? clickTimes : touchTimes
            return times.contains { $0 >= from && $0 <= to }
        }
        // No coarse counter for touches.
        if kind == .touch { return false }
        let t = coarseLastTime(of: kind == .key ? Self.keyTypes : Self.clickTypes)
        if kind == .key {
            // The counters also see the keys Tapper posts; skip those.
            Self.ownLock.lock(); let a = Self.ownFrom, b = Self.ownTo; Self.ownLock.unlock()
            if t >= a - Self.coarseResolution, t <= b + Self.coarseResolution { return false }
        }
        return t >= from - Self.coarseResolution
    }
}

/// Starts the motion sensor and runs the detector on it.
public final class LiveTapEngine {
    public let detector: TapDetector
    public let grouper: GestureGrouper
    public let imu = IMUReader()
    public let input = LiveInput()
    public let lid = LidReader()
    public let mic = MicReader()
    private var watchdog: DispatchSourceTimer?

    // The lid is polled on its own queue; hand the latest reading to the
    // detector on the sensor thread so the detector is only touched there.
    private let lidLock = NSLock()
    private var lidLatest: (t: Double, angle: Double)?
    private var lidFedT = -Double.infinity

    // Audio envelope comes from the audio thread in bursts; queue it and hand
    // it to the detector on the sensor thread.
    private var micQueue: [(Double, Double)] = []

    /// Microphone envelope: time, peak, high-passed peak (audio thread).
    public var onMic: ((Double, Double, Double) -> Void)?
    /// Raw sensor samples (sensor thread), e.g. to save a recording.
    public var onSample: ((IMUReader.Kind, Double, Double, Double, Double) -> Void)?
    /// Lid angle readings (lid queue).
    public var onLid: ((Double, Double) -> Void)?

    /// Every candidate tap, accepted or rejected (sensor thread).
    public var onEvent: ((TapEvent) -> Void)?
    /// Finished single / double / triple taps (sensor thread).
    public var onGesture: ((TapGesture) -> Void)?

    public init(config: TapDetectorConfig = TapDetectorConfig()) {
        detector = TapDetector(config: config)
        grouper = GestureGrouper(window: config.followUpWindow)
        detector.input = input
        detector.onEvent = { [weak self] event in
            self?.onEvent?(event)
            if let side = event.side { self?.grouper.add(side, at: event.time) }
        }
        grouper.onGesture = { [weak self] g in self?.onGesture?(g) }
    }

    /// Listen with the built-in microphone (confirms taps by their click).
    /// Only a per-millisecond loudness level is computed; no audio is kept.
    public func setMic(_ on: Bool, prompt: Bool = true) {
        if on {
            // Without `prompt`, only start when access was already given.
            if !prompt, AVCaptureDevice.authorizationStatus(for: .audio) != .authorized { return }
            mic.start()
        } else { mic.stop() }
    }

    /// `promptForInput: false`: don't trigger the Input Monitoring prompt.
    public func start(promptForInput: Bool) -> [String] {
        input.startTap(prompt: promptForInput)
        return start()
    }

    /// Returns problems opening the sensor (empty on success). Callbacks run
    /// on the sensor thread; hop to the main queue for UI work.
    public func start() -> [String] {
        lid.onAngle = { [weak self] t, angle in
            guard let self else { return }
            self.lidLock.lock(); self.lidLatest = (t, angle); self.lidLock.unlock()
            self.onLid?(t, angle)
        }
        _ = lid.start()
        mic.onEnvelope = { [weak self] t, peak, hf in
            guard let self else { return }
            self.lidLock.lock(); self.micQueue.append((t, hf)); self.lidLock.unlock()
            self.onMic?(t, peak, hf)
        }
        imu.onSample = { [weak self, detector, grouper] kind, t, x, y, z in
            self?.onSample?(kind, t, x, y, z)
            if kind == .accel {
                if let self {
                    self.lidLock.lock()
                    let l = self.lidLatest
                    let m = self.micQueue
                    self.micQueue.removeAll(keepingCapacity: true)
                    self.lidLock.unlock()
                    if let l, l.t > self.lidFedT { detector.feedLid(l.t, l.angle); self.lidFedT = l.t }
                    for (mt, hf) in m { detector.feedMic(mt, hf) }
                }
                detector.feedAccel(t, x, y, z)
                grouper.tick(t, pendingSince: detector.oldestPendingOnset)
            } else {
                detector.feedGyro(t, x, y, z)
            }
        }
        let problems = imu.start()

        // The sensor can go quiet after sleep/wake; poke it if it does.
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + 2, repeating: 1)
        timer.setEventHandler { [imu, mic] in
            if imu.accelOK, Clock.now() - imu.lastAccelTime > 1.5 { IMUReader.wakeDrivers() }
            mic.checkHealth()
        }
        timer.resume()
        watchdog = timer
        return problems
    }
}
