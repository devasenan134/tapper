import AVFoundation

/// Reads the built-in microphone. For the live charts it reduces the audio to
/// a 1 kHz envelope with two values per millisecond:
///   - peak:    loudest sample in that millisecond (0…1 of full scale)
///   - hfPeak:  the same, after a 2 kHz high-pass filter. A knuckle tap is a
///              sharp click with lots of high-frequency energy; handling noise
///              and desk thumps are mostly low-frequency.
/// The raw audio buffers are also passed on so recordings keep the full WAV.
public final class MicReader {
    public var onEnvelope: ((Double, Double, Double) -> Void)?
    public var onBuffer: ((AVAudioPCMBuffer, Double) -> Void)?

    public private(set) var state = "off"
    public private(set) var sampleRate: Double = 0

    static let highPassCutoff = 2000.0

    private let engine = AVAudioEngine()
    private var configObserver: NSObjectProtocol?
    private var lastRestart = 0.0
    /// Clock time of the newest audio buffer (used to detect a stalled engine).
    public private(set) var lastBufferTime = 0.0
    public private(set) var restarts = 0
    private var blockSize = 48
    private var count = 0
    private var peak: Float = 0
    private var hfPeak: Float = 0
    private var blockTime = 0.0
    private var hpAlpha: Float = 0
    private var hpLastX: Float = 0
    private var hpLastY: Float = 0

    public init() {}

    /// Safe to call repeatedly: does nothing while already running or asking.
    /// Runs on the main queue, in order with `stop()` and `restart`.
    public func start() {
        DispatchQueue.main.async {
            guard self.state != "running", self.state != "waiting for permission" else { return }
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                self.run()
            case .notDetermined:
                self.state = "waiting for permission"
                AVCaptureDevice.requestAccess(for: .audio) { granted in
                    DispatchQueue.main.async {
                        if granted { self.run() } else { self.state = "denied" }
                    }
                }
            default:
                self.state = "denied"
            }
        }
    }

    public private(set) var deviceName = ""

    /// Tears the engine down and starts a fresh one. macOS stops an
    /// AVAudioEngine whenever the audio setup changes (earbuds connect, the
    /// default input switches, the mic's format changes…), and it does not
    /// restart by itself.
    public func restart(reason: String) {
        DispatchQueue.main.async {
            let now = Clock.now()
            guard self.state != "denied", now - self.lastRestart > 2 else { return }
            self.lastRestart = now
            self.restarts += 1
            FileHandle.standardError.write(Data("  mic: restarting audio engine (\(reason))\n".utf8))
            if let o = self.configObserver { NotificationCenter.default.removeObserver(o) }
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.engine.reset()
            self.count = 0
            self.run()
        }
    }

    /// Stops listening (the menu-bar mic indicator goes away). `start()` resumes.
    public func stop() {
        DispatchQueue.main.async {
            if let o = self.configObserver { NotificationCenter.default.removeObserver(o) }
            self.configObserver = nil
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.engine.reset()
            self.count = 0
            self.state = "off"
        }
    }

    /// Call about once a second. Restarts the mic if buffers stopped arriving.
    public func checkHealth() {
        guard state == "running" || state.hasPrefix("error") else { return }
        if Clock.now() - lastBufferTime > 2 { restart(reason: "no audio for 2 s") }
    }

    private func run() {
        let input = engine.inputNode
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in self?.restart(reason: "audio configuration changed") }
        // Always use the MacBook's own microphone, even when AirPods or other
        // earbuds are the system default input: we want the chassis sound.
        if let builtIn = Self.builtInInputDevice(), let unit = input.audioUnit {
            var id = builtIn.id
            AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                 &id, UInt32(MemoryLayout<AudioDeviceID>.size))
            deviceName = builtIn.name
        } else {
            deviceName = "system default input (built-in mic not found)"
        }
        // After switching devices the node's output format can be stale (e.g. the
        // earbuds' rate), and a tap in that format receives nothing. The
        // hardware-side format is always correct.
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            state = "no input device"
            return
        }
        sampleRate = format.sampleRate
        blockSize = max(1, Int(format.sampleRate / 1000))
        let dt = 1.0 / format.sampleRate
        let rc = 1.0 / (2 * Double.pi * Self.highPassCutoff)
        hpAlpha = Float(rc / (rc + dt))

        // Installing a second tap on the same bus throws; never leave one behind.
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, when in
            self?.process(buffer, when)
        }
        do {
            engine.prepare()
            try engine.start()
            lastBufferTime = Clock.now() // grace period before the health check
            state = "running"
        } catch {
            state = "error: \(error.localizedDescription)"
        }
    }

    /// Finds the built-in microphone through Core Audio.
    static func builtInInputDevice() -> (id: AudioDeviceID, name: String)? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }

        for id in ids {
            var transport: UInt32 = 0
            var tSize = UInt32(MemoryLayout<UInt32>.size)
            var tAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectGetPropertyData(id, &tAddress, 0, nil, &tSize, &transport) == noErr,
                  transport == kAudioDeviceTransportTypeBuiltIn else { continue }

            var sAddress = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyStreams,
                mScope: kAudioObjectPropertyScopeInput,
                mElement: kAudioObjectPropertyElementMain)
            var sSize: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &sAddress, 0, nil, &sSize) == noErr, sSize > 0 else { continue }

            var name: CFString = "" as CFString
            var nSize = UInt32(MemoryLayout<CFString>.size)
            var nAddress = AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain)
            _ = withUnsafeMutablePointer(to: &name) { AudioObjectGetPropertyData(id, &nAddress, 0, nil, &nSize, $0) }
            return (id, name as String)
        }
        return nil
    }

    private func process(_ buffer: AVAudioPCMBuffer, _ when: AVAudioTime) {
        let frames = Int(buffer.frameLength)
        guard frames > 0, let samples = buffer.floatChannelData?[0] else { return }
        let sr = sampleRate
        let now = Clock.now()
        let fallback = now - Double(frames) / sr
        var t0 = when.isHostTimeValid ? Clock.seconds(fromHost: when.hostTime) : fallback
        if abs(t0 - now) > 1 { t0 = fallback }

        lastBufferTime = now
        onBuffer?(buffer, t0)

        for i in 0..<frames {
            let x = samples[i]
            let y = hpAlpha * (hpLastY + x - hpLastX)
            hpLastX = x
            hpLastY = y
            if count == 0 {
                blockTime = t0 + Double(i) / sr
                peak = 0
                hfPeak = 0
            }
            peak = max(peak, abs(x))
            hfPeak = max(hfPeak, abs(y))
            count += 1
            if count == blockSize {
                onEnvelope?(blockTime, Double(peak), Double(hfPeak))
                count = 0
            }
        }
    }
}
