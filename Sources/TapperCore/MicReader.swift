import AVFoundation
import CoreAudio

/// Reads the built-in microphone. For the live charts it reduces the audio to
/// a 1 kHz envelope with two values per millisecond:
///   - peak:    loudest sample in that millisecond (0…1 of full scale)
///   - hfPeak:  the same, after a 2 kHz high-pass filter. A knuckle tap is a
///              sharp click with lots of high-frequency energy; handling noise
///              and desk thumps are mostly low-frequency.
/// The raw audio buffers are also passed on so recordings keep the full WAV.
///
/// It talks to the MacBook's own microphone directly through Core Audio and
/// never opens the system default input. AVAudioEngine can't do that: its
/// input node starts on the default input before it can be pointed anywhere
/// else, and when that's AirPods or other Bluetooth earbuds, opening their mic
/// even for a moment switches them to the call profile, so music turns to
/// low-quality mono for a couple of seconds every time the mic restarts.
public final class MicReader {
    public var onEnvelope: ((Double, Double, Double) -> Void)?
    public var onBuffer: ((AVAudioPCMBuffer, Double) -> Void)?

    public private(set) var state = "off"
    public private(set) var sampleRate: Double = 0
    public private(set) var deviceName = ""

    static let highPassCutoff = 2000.0

    private var lastRestart = 0.0
    /// Clock time of the newest audio buffer (used to detect a stalled device).
    public private(set) var lastBufferTime = 0.0
    public private(set) var restarts = 0

    private var device: AudioDeviceID = 0
    private var procID: AudioDeviceIOProcID?
    private var listening = false
    private let audioQueue = DispatchQueue(label: "tapper.mic", qos: .userInteractive)

    // Audio-queue state.
    private var blockSize = 48
    private var count = 0
    private var peak: Float = 0
    private var hfPeak: Float = 0
    private var blockTime = 0.0
    private var hpAlpha: Float = 0
    private var hpLastX: Float = 0
    private var hpLastY: Float = 0
    private var monoFormat: AVAudioFormat?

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

    /// Closes the microphone and opens it again, e.g. after the device list
    /// or the mic's sample rate changed.
    public func restart(reason: String) {
        DispatchQueue.main.async {
            let now = Clock.now()
            guard self.state != "denied", self.state != "off", now - self.lastRestart > 2 else { return }
            self.lastRestart = now
            self.restarts += 1
            FileHandle.standardError.write(Data("  mic: restarting (\(reason))\n".utf8))
            self.close()
            self.run()
        }
    }

    /// Stops listening (the menu-bar mic indicator goes away). `start()` resumes.
    public func stop() {
        DispatchQueue.main.async {
            self.close()
            self.state = "off"
        }
    }

    /// Call about once a second. Restarts the mic if buffers stopped arriving.
    public func checkHealth() {
        guard state == "running" || state.hasPrefix("error") else { return }
        if Clock.now() - lastBufferTime > 2 { restart(reason: "no audio for 2 s") }
    }

    // MARK: Core Audio

    private func run() {
        listen()
        guard let builtIn = Self.builtInInputDevice() else {
            // Never fall back to the default input: it may be earbuds.
            deviceName = ""
            state = "no built-in microphone"
            return
        }
        device = builtIn.id
        deviceName = builtIn.name

        var rate: Float64 = 0
        var asbd = AudioStreamBasicDescription()
        guard Self.get(device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, &rate), rate > 0,
              Self.get(device, kAudioDevicePropertyStreamFormat, kAudioObjectPropertyScopeInput, &asbd),
              asbd.mFormatID == kAudioFormatLinearPCM, asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              asbd.mBitsPerChannel == 32
        else {
            state = "error: unsupported microphone format"
            return
        }
        sampleRate = rate
        let blockSize = max(1, Int(rate / 1000))
        let dt = 1.0 / rate
        let rc = 1.0 / (2 * Double.pi * Self.highPassCutoff)
        let alpha = Float(rc / (rc + dt))
        let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)
        audioQueue.sync {
            self.blockSize = blockSize
            self.hpAlpha = alpha
            self.monoFormat = mono
            self.count = 0
            self.hpLastX = 0
            self.hpLastY = 0
        }

        var proc: AudioDeviceIOProcID?
        let made = AudioDeviceCreateIOProcIDWithBlock(&proc, device, audioQueue) { [weak self] _, input, inputTime, _, _ in
            self?.process(input, inputTime)
        }
        guard made == noErr, let proc else {
            state = "error: couldn't open the microphone (\(made))"
            return
        }
        procID = proc
        let started = AudioDeviceStart(device, proc)
        guard started == noErr else {
            close()
            state = "error: couldn't start the microphone (\(started))"
            return
        }
        lastBufferTime = Clock.now() // grace period before the health check
        state = "running"
    }

    private func close() {
        if let procID {
            AudioDeviceStop(device, procID)
            AudioDeviceDestroyIOProcID(device, procID)
        }
        procID = nil
    }

    /// Restart when microphones come or go, or the mic's rate changes. Set up once.
    private func listen() {
        guard !listening else { return }
        listening = true
        var devices = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devices, .main) { [weak self] _, _ in
            guard let self, self.state != "off", self.state != "denied" else { return }
            // Only matters if the built-in mic changed (earbuds coming and going don't).
            if Self.builtInInputDevice()?.id != self.device || self.procID == nil {
                self.restart(reason: "microphones changed")
            }
        }
    }

    private func process(_ input: UnsafePointer<AudioBufferList>, _ inputTime: UnsafePointer<AudioTimeStamp>) {
        let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
        guard let first = list.first, let data = first.mData else { return }
        let channels = max(1, Int(first.mNumberChannels))
        let frames = Int(first.mDataByteSize) / (MemoryLayout<Float>.size * channels)
        guard frames > 0 else { return }
        let samples = data.assumingMemoryBound(to: Float.self)

        let sr = sampleRate
        let now = Clock.now()
        let fallback = now - Double(frames) / sr
        let time = inputTime.pointee
        var t0 = time.mFlags.contains(.hostTimeValid) ? Clock.seconds(fromHost: time.mHostTime) : fallback
        if abs(t0 - now) > 1 { t0 = fallback }
        lastBufferTime = now

        // Recordings get channel 0 as a mono buffer.
        if let onBuffer, let monoFormat,
           let buffer = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: AVAudioFrameCount(frames)),
           let out = buffer.floatChannelData?[0] {
            for i in 0..<frames { out[i] = samples[i * channels] }
            buffer.frameLength = AVAudioFrameCount(frames)
            onBuffer(buffer, t0)
        }

        for i in 0..<frames {
            let x = samples[i * channels]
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

    private static func get<T>(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector,
                               _ scope: AudioObjectPropertyScope, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr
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
            guard get(id, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal, &transport),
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
}
