import Foundation

// =====================================================================
//  TapDetector: finds palm-rest taps in the motion sensor stream and
//  decides LEFT or RIGHT.
//
//  Built from what the recordings showed (MacBook Pro 14" M4, on a desk):
//
//  1. A tap is a sharp accelerometer "shock" that starts from stillness.
//     The laptop rocks for a while after a hard tap; requiring quiet just
//     before the onset stops that wobble from counting as more taps.
//  2. Pressing a palm rest pushes the front of the laptop down, so gyro x
//     swings positive for both sides. No forward tip → not a palm-rest tap.
//  3. Vote A, gyro y (which way the laptop rolls):
//        left palm → y swings negative, right palm → y swings positive.
//  4. Vote B, shock per unit of forward tilt (×1000):
//        left ≈ 5–6.5, right ≈ 12–18. Doesn't depend on how hard you tap,
//        only on how close the tap is to the motion sensor (nearer the right).
//  5. The two votes come from different physics. If they disagree, the tap
//     is ambiguous and is ignored instead of guessed.
//
//  Those rules only held for the setup they were learned on. With a
//  calibrated `profile` (see TapModel.swift) steps 2–5 are replaced by a
//  small model trained on the user's own taps on that surface; the
//  stillness and typing / click filters stay.
// =====================================================================

public enum TapSide: String, Sendable {
    case left, right

    public var flipped: TapSide { self == .left ? .right : .left }
}

public enum InputKind: Sendable {
    case key      // key down or modifier change
    case click    // trackpad / mouse button down or up (also fires the Taptic engine)
    case touch    // a finger landing on the trackpad (tapping it shakes the chassis too)
}

/// Tells the detector whether you typed or clicked around a moment, since
/// both shake the chassis.
public protocol InputActivitySource: AnyObject {
    func happened(_ kind: InputKind, from: Double, to: Double) -> Bool
}

public struct TapDetectorConfig: Sendable {
    /// Onset: shock (|accel − slow average|, in g) must exceed this.
    public var shockThreshold = 0.035
    /// Every measurement is timed from the first sample whose shock reaches
    /// this fraction of the tap's own peak. That doesn't move with the trigger
    /// threshold, the tap's force or sensor noise, so calibration (low
    /// threshold) and live use (learned threshold) see the same tap shape.
    public var alignFraction = 0.3
    /// The 70 ms before the onset must stay below this fraction of the tap's peak shock.
    public var quietRatio = 0.35
    /// Ignore new onsets this soon after the last one (s).
    public var refractory = 0.12
    /// How long after the onset the tap is measured (s).
    public var window = 0.060
    /// Gyro y is summed over this much of the window (s).
    public var areaWindow = 0.025
    /// The decision waits this long after the onset (s) to see whether the
    /// laptop settles back where it was (a tap) or keeps moving / ends up
    /// tilted (being moved). The last 50 ms of it is the "after" measurement.
    public var settleWindow = 0.15
    /// Reject if the lid angle changed this much (degrees) around the tap.
    public var maxLidChange = 2.0
    /// Microphone: the tap's click is looked for in this window around the
    /// onset (s). The sound arrives ~15–25 ms after the motion.
    public var micFrom = -0.02
    public var micTo = 0.08
    /// Reject if the mic is running but heard no click: the click's
    /// high-frequency peak must be at least this many times the background.
    /// (Palm taps measured 10–50×; moving the laptop or the lid is quiet.)
    public var minMicSNR = 4.0
    /// Give up waiting for late audio this long after the onset (s).
    public var micWait = 0.4
    /// Second and third taps of a double / triple tap land while the laptop
    /// is still ringing from the first. Within this time (s) after an
    /// accepted tap, a tap with a clear click (mic at least
    /// `followUpMinSNR`× background) skips the stillness / rotation checks and
    /// the tap model (ringing itself is silent), and keeps the first tap's
    /// side unless the side model is very sure of the other one.
    /// Same as the gesture window (LiveTapEngine uses it for both), so a
    /// relaxed follow-up is always part of the same double / triple tap.
    public var followUpWindow = 0.35
    public var followUpMinSNR = 6.0
    /// A profile's onset threshold may be learned low because the mic
    /// confirms taps by their click. Without live mic data, use at least this.
    public var noMicMinShockThreshold = 0.018
    /// Two-tap side vote: a heard follow-up can rescue an "unsure" first tap
    /// when the two taps together are at least this sure (0.5…1) of a side.
    public var pairConfidence = 0.75

    /// Gyro x must swing at least this much positive (front tips down), deg/s.
    public var minForwardTilt = 3.0
    /// Gyro y peaks smaller than this (deg/s) give no vote.
    public var gyroYDeadzone = 2.0
    /// Shock/tilt ratio (×1000): at or below → left vote, at or above → right vote, between → no vote.
    public var ratioLeftMax = 8.5
    public var ratioRightMin = 10.5
    /// If true, both votes must agree. If false, one vote is enough when the other abstains.
    public var requireBothVotes = false
    /// Swap the meaning of gyro y (for a laptop whose sensor is mounted the other way).
    public var flipGyroY = false

    /// Reject if the laptop was already rotating (|ω| above this, deg/s) just before the tap:
    /// it's being picked up, moved, or is still rocking.
    public var maxRotationBefore = 4.0
    /// Reject taps near key presses / clicks (s before the onset, and during the window).
    public var keyHoldoff = 0.25
    public var clickHoldoff = 0.15
    /// Reject taps with fingers active on the trackpad (gesture or scroll
    /// events) from this long (s) before the onset to `touchAfter` after it.
    public var touchHoldoff = 0.15
    public var touchAfter = 0.15

    /// Calibrated mode: the model must be at least this sure (0.5…1) of the side.
    public var minConfidence = 0.75
    /// While calibrating: lower onset threshold and a looser rotation gate,
    /// so soft taps and taps that rock the laptop are still collected.
    public var calibrationShockThreshold = 0.015
    /// Calibrated mode with a tap / not-a-tap model: it must be at least this sure it's a tap.
    public var minTapProbability = 0.5
    public var calibrationMaxRotation = 20.0

    public init() {}
}

public struct TapFeatures: Sendable {
    public var shockPeak = 0.0        // g
    public var preShock = 0.0         // g, max in the 80–10 ms before onset
    public var rotationBefore = 0.0   // deg/s, max |ω − bias| before onset
    public var gyroXPeak = 0.0        // deg/s, signed
    public var gyroYPeak = 0.0
    public var gyroZPeak = 0.0
    public var gyroYArea = 0.0        // deg/s·ms over areaWindow
    public var ratio = 0.0            // shockPeak / gyroXPeak × 1000
    public var rotationPeak = 0.0     // deg/s, max |ω − baseline| during the window
    public var tiltChange = 0.0       // degrees between gravity before and the accel at the end of the settle window
    public var motionAfter = 0.0      // max shock at the end of the settle window ÷ shockPeak
    public var rotationAfter = 0.0    // deg/s, max |ω − baseline| at the end of the settle window
    public var lidChange = 0.0        // degrees, lid angle range around the tap
    public var micPeak = Double.nan   // high-passed mic peak (0…1) near the tap; NaN without mic
    public var micLag = Double.nan    // ms from the onset to that peak
    public var micSNR = Double.nan    // micPeak ÷ background level

    /// Mic numbers for the models; NaN (treated as "average") without mic.
    public var micVector: [Double] {
        guard micPeak.isFinite else { return [.nan, .nan, .nan] }
        return [log(1 + micSNR), micLag / 10, log(max(micPeak, 1e-5) / max(shockPeak, 1e-4))]
    }

    /// Numbers that say "tap or not" beyond the waveform shape (see TapModel.swift).
    public var context: [Double] {
        [log(max(shockPeak, 1e-4)),
         log(1 + rotationPeak / max(shockPeak, 1e-4) / 10),
         log(1 + rotationBefore),
         log(1 + tiltChange),
         motionAfter,
         log(1 + rotationAfter),
         log(1 + lidChange)] + micVector
    }
}

public struct TapEvent: Sendable {
    public enum Outcome: Sendable, Equatable {
        case tap(TapSide)
        case rejected(String)
    }

    public var time: Double
    public var outcome: Outcome
    public var features: TapFeatures
    public var gyroVote: TapSide?
    public var ratioVote: TapSide?
    /// Passed the stillness, rotation and typing / click filters.
    public var passedFilters = false
    /// Waveform shape (see TapModel.swift); nil if the window was incomplete.
    public var shape: [Double]?
    /// Calibrated mode: the model's probability that the tap was on the right.
    public var probabilityRight: Double?
    /// Calibrated mode: the model's probability that this was a palm-rest tap at all.
    public var probabilityTap: Double?

    public var side: TapSide? {
        if case .tap(let s) = outcome { return s }
        return nil
    }
    /// Rules: both votes agreed. Calibrated: the model was at least 90 % sure.
    public var confident: Bool {
        if let p = probabilityRight { return abs(p - 0.5) >= 0.4 }
        return gyroVote != nil && gyroVote == ratioVote
    }
}

public final class TapDetector {
    public var config: TapDetectorConfig
    public weak var input: InputActivitySource?
    /// Every candidate, accepted or rejected (rejections are useful for tuning).
    public var onEvent: ((TapEvent) -> Void)?
    /// Surface profile. Nil = hand rules. Safe to change from any thread.
    public var profile: TapProfile? {
        get { modeLock.lock(); defer { modeLock.unlock() }; return _profile }
        set { modeLock.lock(); _profile = newValue; modeLock.unlock() }
    }
    /// Collect taps for a new profile: candidates that pass the filters are
    /// reported (with `shape`) but not classified. Safe to change from any thread.
    public var calibrating: Bool {
        get { modeLock.lock(); defer { modeLock.unlock() }; return _calibrating }
        set { modeLock.lock(); _calibrating = newValue; modeLock.unlock() }
    }
    private let modeLock = NSLock()
    private var _profile: TapProfile?
    private var _calibrating = false

    private var shockThreshold: Double {
        if calibrating { return min(config.shockThreshold, config.calibrationShockThreshold) }
        guard let p = profile else { return config.shockThreshold }
        // No mic data lately (mic off, stalled or restarting): no "silent"
        // check either, so don't go below the no-mic floor.
        let micLive = lastAccelT - lastMicT < 0.5
        return micLive ? p.shockThreshold : max(p.shockThreshold, config.noMicMinShockThreshold)
    }
    private var maxRotationBefore: Double {
        if calibrating { return config.calibrationMaxRotation }
        return profile?.maxRotationBefore ?? config.maxRotationBefore
    }

    private struct Sample { var t, x, y, z: Double }

    // accelerometer → shock
    private var gravity: (Double, Double, Double)?
    private var lastAccelT = -Double.infinity
    private var firstAccelT: Double?
    private var shockT = Ring(capacity: 512)
    private var shockV = Ring(capacity: 512)
    private var hpX = Ring(capacity: 512), hpY = Ring(capacity: 512), hpZ = Ring(capacity: 512)
    private var rawX = Ring(capacity: 512), rawY = Ring(capacity: 512), rawZ = Ring(capacity: 512)

    // lid angle
    private var lidT = Ring(capacity: 128), lidV = Ring(capacity: 128)

    // microphone envelope (1 kHz high-passed peaks)
    private var micT = Ring(capacity: 1024), micV = Ring(capacity: 1024)
    private var lastMicT = -Double.infinity

    // gyroscope
    private var gyro: [Sample] = []
    private var gyroHead = 0
    private let gyroCapacity = 512
    private var gyroBias: (Double, Double, Double)?
    private var lastGyroT = -Double.infinity

    // candidate being measured
    /// Candidates still being measured, oldest first. A new one can start as
    /// soon as the previous one's 60 ms window is over, so quick double taps
    /// aren't swallowed while the first tap is still being decided.
    private struct Pending { var onset: Double; var peak: Double; var gravity: (Double, Double, Double) }
    private var pending: [Pending] = []
    /// Onset of the oldest candidate still being decided (sensor thread).
    public var oldestPendingOnset: Double? { pending.first?.onset }
    private var lastOnset = -Double.infinity
    /// The last accepted tap, for double / triple taps.
    private var lastTap: (t: Double, side: TapSide)?
    /// A heard, tap-like candidate whose side was unsure. If a heard second
    /// tap follows, the two decide the side together and both count.
    private var unsure: (t: Double, p: Double, event: TapEvent)?
    /// The rescued first tap, reported just before the tap that rescued it.
    private var rescued: TapEvent?

    private static let gravityTau = 0.5
    private static let biasTau = 2.0

    public init(config: TapDetectorConfig = TapDetectorConfig()) {
        self.config = config
        gyro.reserveCapacity(gyroCapacity)
    }

    // MARK: Input

    public func feedAccel(_ t: Double, _ x: Double, _ y: Double, _ z: Double) {
        let dt = min(max(t - lastAccelT, 0), 0.1)
        lastAccelT = t
        if firstAccelT == nil { firstAccelT = t }
        var g = gravity ?? (x, y, z)
        let a = 1 - exp(-dt / Self.gravityTau)
        g.0 += a * (x - g.0); g.1 += a * (y - g.1); g.2 += a * (z - g.2)
        gravity = g
        let hx = x - g.0, hy = y - g.1, hz = z - g.2
        let shock = (hx * hx + hy * hy + hz * hz).squareRoot()
        shockT.append(t)
        shockV.append(shock)
        hpX.append(hx); hpY.append(hy); hpZ.append(hz)
        rawX.append(x); rawY.append(y); rawZ.append(z)

        for i in pending.indices where t <= pending[i].onset + config.window {
            pending[i].peak = max(pending[i].peak, shock)
        }
        let measuring = pending.last.map { t <= $0.onset + config.window } ?? false
        if !measuring, shock > shockThreshold, t - lastOnset > config.refractory, t > (firstAccelT ?? t) + 1.0 {
            // (the first second is skipped while the gravity estimate settles)
            // Walk back to where the rise began (first sample above half the
            // threshold). Only used to start measuring; see alignFraction.
            var onset = t
            var i = shockT.count - 2
            while i >= 0, t - shockT[i] < 0.02, shockV[i] > shockThreshold / 2 {
                onset = shockT[i]
                i -= 1
            }
            pending.append(Pending(onset: onset, peak: shock, gravity: g))
            lastOnset = t
        }
        if !pending.isEmpty { tryFinish() }
    }

    public func feedGyro(_ t: Double, _ x: Double, _ y: Double, _ z: Double) {
        let dt = min(max(t - lastGyroT, 0), 0.1)
        lastGyroT = t
        let s = Sample(t: t, x: x, y: y, z: z)
        if gyro.count < gyroCapacity { gyro.append(s) } else { gyro[gyroHead] = s; gyroHead = (gyroHead + 1) % gyroCapacity }

        // Slow average = sensor bias. Frozen while a tap is being measured.
        if pending.isEmpty {
            var b = gyroBias ?? (x, y, z)
            let a = 1 - exp(-dt / Self.biasTau)
            b.0 += a * (x - b.0); b.1 += a * (y - b.1); b.2 += a * (z - b.2)
            gyroBias = b
        }
        if !pending.isEmpty { tryFinish() }
    }

    /// Lid angle in degrees (poll at ~100 Hz). Optional; without it the lid check is skipped.
    public func feedLid(_ t: Double, _ angle: Double) {
        lidT.append(t)
        lidV.append(angle)
    }

    /// High-passed microphone envelope, one value per ms (MicReader.onEnvelope
    /// hfPeak). Optional; without it the sound checks are skipped.
    public func feedMic(_ t: Double, _ hf: Double) {
        micT.append(t)
        micV.append(hf)
        lastMicT = max(lastMicT, t)
        if !pending.isEmpty { tryFinish() }
    }

    // MARK: Measuring a candidate

    private var decisionDelay: Double { max(config.window, config.settleWindow) }
    /// The aligned onset is at most this long after the trigger's onset.
    private static let maxAlignShift = 0.03

    private func tryFinish() {
        while let p = pending.first {
            let onset = p.onset
            guard lastAccelT >= onset + Self.maxAlignShift + decisionDelay,
                  lastGyroT >= onset + Self.maxAlignShift + decisionDelay else { return }
            // Audio arrives in ~20 ms buffers, later than motion. If the mic is
            // running, wait for the sound window (but not forever).
            let micRunning = lastMicT > onset - 1
            if micRunning, lastMicT < onset + Self.maxAlignShift + config.micTo,
               lastAccelT < onset + config.micWait { return }
            pending.removeFirst()
            let e = evaluate(onset: onset, peak: p.peak, gravity: p.gravity, nextOnset: pending.first?.onset)
            if let r = rescued {
                rescued = nil
                onEvent?(r)
            }
            if let side = e.side { lastTap = (e.time, side); unsure = nil }
            onEvent?(e)
        }
    }

    private func gyroSamples(from a: Double, to b: Double) -> [Sample] {
        var out: [Sample] = []
        let n = gyro.count
        for k in 0..<n {
            let s = gyro[(gyroHead + k) % n]
            if s.t >= a && s.t <= b { out.append(s) }
        }
        return out
    }

    /// Shape features: mean high-passed accel and mean gyro change (from the
    /// pre-tap baseline) in each time bin, divided by the peak shock.
    private func shape(onset: Double, peak: Double, gyroBase: (Double, Double, Double)) -> [Double]? {
        guard peak > 0 else { return nil }
        let lo0 = onset + shapeBinsMs[0].0 / 1000
        var first = 0
        while first < shockT.count, shockT[first] < lo0 { first += 1 }
        let gyroWin = gyroSamples(from: lo0, to: onset + shapeBinsMs[shapeBinsMs.count - 1].1 / 1000)
        var out: [Double] = []
        out.reserveCapacity(shapeBinsMs.count * 6)
        for (lo, hi) in shapeBinsMs {
            let a = onset + lo / 1000, b = onset + hi / 1000
            var ax = 0.0, ay = 0.0, az = 0.0, an = 0.0
            var i = first
            while i < shockT.count, shockT[i] <= b {
                if shockT[i] >= a { ax += hpX[i]; ay += hpY[i]; az += hpZ[i]; an += 1 }
                i += 1
            }
            var gx = 0.0, gy = 0.0, gz = 0.0, gn = 0.0
            for s in gyroWin where s.t >= a && s.t <= b { gx += s.x; gy += s.y; gz += s.z; gn += 1 }
            guard an > 0, gn > 0 else { return nil }
            out += [ax / an / peak, ay / an / peak, az / an / peak]
            out += [(gx / gn - gyroBase.0) / peak / 100, (gy / gn - gyroBase.1) / peak / 100, (gz / gn - gyroBase.2) / peak / 100]
        }
        return out
    }

    private func evaluate(onset trigger: Double, peak: Double, gravity: (Double, Double, Double), nextOnset: Double?) -> TapEvent {
        // Aligned onset: where the rise crosses alignFraction × peak. If the
        // trigger already sits above that (a high threshold, a light tap), walk
        // back to the crossing so live taps line up with calibration ones.
        var onset = trigger
        let level = config.alignFraction * peak
        if let k = (0..<shockT.count).first(where: { shockT[$0] >= trigger }) {
            if shockV[k] >= level {
                var j = k
                while j > 0, trigger - shockT[j - 1] <= 0.02, shockV[j - 1] >= level { j -= 1 }
                onset = shockT[j]
            } else if let i = (k..<shockT.count).first(where: { shockT[$0] <= trigger + Self.maxAlignShift && shockV[$0] >= level }) {
                onset = shockT[i]
            }
        }
        var f = TapFeatures()
        f.shockPeak = peak
        var event = TapEvent(time: onset, outcome: .rejected(""), features: f)
        func reject(_ why: String) -> TapEvent {
            event.features = f
            event.outcome = .rejected(why)
            return event
        }

        // 1. Stillness before the tap
        for i in 0..<shockT.count where shockT[i] >= onset - 0.08 && shockT[i] <= onset - 0.01 {
            f.preShock = max(f.preShock, shockV[i])
        }
        let before = gyroSamples(from: onset - 0.10, to: onset - 0.02)
        let after = gyroSamples(from: onset - 0.005, to: onset + config.window)
        guard before.count >= 10, after.count >= 10 else { return reject("not enough gyro data") }

        let bias = gyroBias ?? (0, 0, 0)
        for s in before {
            let dx = s.x - bias.0, dy = s.y - bias.1, dz = s.z - bias.2
            f.rotationBefore = max(f.rotationBefore, (dx * dx + dy * dy + dz * dz).squareRoot())
        }

        // 2. Gyro response, relative to the 100–20 ms before the onset
        let n = Double(before.count)
        let base = (before.reduce(0) { $0 + $1.x } / n, before.reduce(0) { $0 + $1.y } / n, before.reduce(0) { $0 + $1.z } / n)
        for s in after {
            let dx = s.x - base.0, dy = s.y - base.1, dz = s.z - base.2
            if abs(dx) > abs(f.gyroXPeak) { f.gyroXPeak = dx }
            if abs(dy) > abs(f.gyroYPeak) { f.gyroYPeak = dy }
            if abs(dz) > abs(f.gyroZPeak) { f.gyroZPeak = dz }
            if s.t - onset <= config.areaWindow { f.gyroYArea += dy * 1.245 }
            f.rotationPeak = max(f.rotationPeak, (dx * dx + dy * dy + dz * dz).squareRoot())
        }

        // Settle: the last 50 ms of the settle window.
        let settleFrom = onset + decisionDelay - 0.05, settleTo = onset + decisionDelay
        for s in gyroSamples(from: settleFrom, to: settleTo) {
            let dx = s.x - base.0, dy = s.y - base.1, dz = s.z - base.2
            f.rotationAfter = max(f.rotationAfter, (dx * dx + dy * dy + dz * dz).squareRoot())
        }
        var ax = 0.0, ay = 0.0, az = 0.0, an = 0.0
        for i in 0..<shockT.count where shockT[i] >= settleFrom && shockT[i] <= settleTo {
            f.motionAfter = max(f.motionAfter, shockV[i] / max(peak, 1e-6))
            ax += rawX[i]; ay += rawY[i]; az += rawZ[i]; an += 1
        }
        if an > 0 {
            let g0 = gravity
            let dot = (ax * g0.0 + ay * g0.1 + az * g0.2) / an
            let n1 = ((ax * ax + ay * ay + az * az).squareRoot()) / an
            let n0 = (g0.0 * g0.0 + g0.1 * g0.1 + g0.2 * g0.2).squareRoot()
            if n0 > 0, n1 > 0 { f.tiltChange = acos(max(-1, min(1, dot / (n0 * n1)))) * 180 / .pi }
        }
        var lo = Double.infinity, hi = -Double.infinity
        for i in 0..<lidT.count where lidT[i] >= onset - 0.3 && lidT[i] <= settleTo {
            lo = min(lo, lidV[i]); hi = max(hi, lidV[i])
        }
        if hi >= lo { f.lidChange = hi - lo }
        // A second tap inside the settle window makes the "after" numbers
        // about that tap, not this one: leave them out (NaN = average).
        if let n = nextOnset, n < onset + decisionDelay {
            f.tiltChange = .nan; f.motionAfter = .nan; f.rotationAfter = .nan
        }

        // Sound: the click's peak near the onset vs. the background before it.
        var mp = -1.0, mt = 0.0
        var bg: [Double] = []
        for i in 0..<micT.count {
            let t = micT[i]
            if t >= onset + config.micFrom && t <= onset + config.micTo, micV[i] > mp { mp = micV[i]; mt = t }
            if t >= onset - 0.5 && t <= onset - 0.05 { bg.append(micV[i]) }
        }
        // Audio that hasn't arrived yet (a stalled or restarting engine) must
        // not read as silence: without the whole window, leave the mic out.
        let micComplete = lastMicT >= onset + config.micTo
        if micComplete, mp >= 0, bg.count >= 50 {
            bg.sort()
            f.micPeak = mp
            f.micLag = (mt - onset) * 1000
            f.micSNR = mp / max(bg[bg.count / 2], 1e-5)
        }
        if config.flipGyroY { f.gyroYPeak = -f.gyroYPeak; f.gyroYArea = -f.gyroYArea }
        f.ratio = f.gyroXPeak > 0.5 ? peak / f.gyroXPeak * 1000 : .infinity
        event.features = f
        event.shape = shape(onset: onset, peak: peak, gyroBase: base)

        // 3. Filters. A clearly heard follow-up tap (2nd / 3rd of a double /
        // triple) is allowed to start while the laptop still rings.
        let within: (Double) -> Bool = { onset > $0 && onset - $0 <= self.config.followUpWindow }
        let follow = lastTap.flatMap { within($0.t) ? $0 : nil }
        let anchor = follow == nil ? unsure.flatMap { within($0.t) ? $0 : nil } : nil
        let heard = f.micSNR.isFinite && f.micSNR >= config.followUpMinSNR
        let followUp = (follow != nil || anchor != nil) && heard
        if !followUp {
            if f.preShock > config.quietRatio * peak { return reject("not still before (aftershock / handling)") }
            if f.rotationBefore > maxRotationBefore { return reject("laptop already moving") }
        }
        if f.lidChange >= config.maxLidChange { return reject("lid moved") }
        if f.micSNR.isFinite, f.micSNR < config.minMicSNR { return reject(String(format: "silent (sound %.1f× background)", f.micSNR)) }
        if let input {
            if input.happened(.key, from: onset - config.keyHoldoff, to: onset + config.window) { return reject("typing") }
            // Tap-to-click sends its click when the finger lifts, ~0.1 s after
            // the jolt: look for clicks up to the decision time.
            if input.happened(.click, from: onset - config.clickHoldoff, to: onset + decisionDelay) { return reject("trackpad click") }
            if input.happened(.touch, from: onset - config.touchHoldoff, to: onset + config.touchAfter) { return reject("trackpad touch") }
        }
        event.passedFilters = true

        if calibrating { return reject("calibrating") }
        if let profile {
            guard let shape = event.shape else { return reject("incomplete window") }
            if let pt = profile.probabilityTap(shape: shape, context: f.context) {
                event.probabilityTap = pt
                if pt < config.minTapProbability, !followUp { return reject(String(format: "not a palm tap (%.0f%% tap)", pt * 100)) }
            }
            let p = profile.probabilityRight(shape: shape, mic: f.micVector)
            event.probabilityRight = p
            if followUp, let anchor {
                // First tap was unsure: let both taps vote on the side.
                unsure = nil
                let pair = (anchor.p + p) / 2
                guard abs(pair - 0.5) >= config.pairConfidence - 0.5 else {
                    event.outcome = .rejected(String(format: "unsure (%.0f%% right, with the tap before)", pair * 100))
                    return event
                }
                let side: TapSide = pair >= 0.5 ? .right : .left
                var first = anchor.event
                first.outcome = .tap(side)
                rescued = first
                event.outcome = .tap(side)
                return event
            }
            if followUp, let follow {
                // Ringing from the first tap blurs the shape; keep its side
                // unless the model is very sure of the other.
                let other = follow.side == .left ? p >= 0.9 : p <= 0.1
                event.outcome = .tap(other ? follow.side.flipped : follow.side)
                return event
            }
            if p >= config.minConfidence { event.outcome = .tap(.right) }
            else if p <= 1 - config.minConfidence { event.outcome = .tap(.left) }
            else {
                event.outcome = .rejected(String(format: "unsure (%.0f%% right)", p * 100))
                // Keep it in case a heard second tap follows (double tap).
                if heard { unsure = (event.time, p, event) }
            }
            return event
        }

        if f.gyroXPeak < config.minForwardTilt { return reject("front didn't tip down (not a palm-rest tap)") }

        // 4. Votes
        if abs(f.gyroYPeak) >= config.gyroYDeadzone {
            event.gyroVote = f.gyroYPeak < 0 ? .left : .right
        }
        if f.ratio <= config.ratioLeftMax {
            event.ratioVote = .left
        } else if f.ratio >= config.ratioRightMin {
            event.ratioVote = .right
        }

        switch (event.gyroVote, event.ratioVote) {
        case let (g?, r?) where g == r:
            event.outcome = .tap(g)
        case let (g?, r?):
            event.outcome = .rejected("votes disagree (gyro \(g.rawValue), ratio \(r.rawValue))")
        case let (g?, nil) where !config.requireBothVotes:
            event.outcome = .tap(g)
        case let (nil, r?) where !config.requireBothVotes:
            event.outcome = .tap(r)
        default:
            event.outcome = .rejected("no clear side")
        }
        return event
    }
}

// MARK: - Gestures (single / double tap)

public struct TapGesture: Sendable {
    public var side: TapSide
    public var count: Int
    public var time: Double
}

/// Groups accepted taps on the same side into single / double / triple taps.
///
/// A gesture is reported as soon as it can't grow any more: when the side's
/// `limit` is reached (so with only a single-tap action on a side, a tap fires
/// immediately instead of waiting to see whether a second one follows), or
/// when `window` passes without another tap.
public final class GestureGrouper {
    public var window: Double
    public var onGesture: ((TapGesture) -> Void)?

    private let lock = NSLock()
    private var limits: [TapSide: Int] = [.left: 3, .right: 3]

    private var side: TapSide?
    private var count = 0
    private var lastTap = 0.0
    private var firstTap = 0.0

    public init(window: Double = 0.35, maxCount: Int = 3) {
        self.window = window
        limits = [.left: maxCount, .right: maxCount]
    }

    /// Highest tap count that means something on this side (1…3). Safe from any thread.
    public func setLimit(_ n: Int, for side: TapSide) {
        lock.lock(); limits[side] = max(1, min(3, n)); lock.unlock()
    }

    private func limit(_ side: TapSide) -> Int {
        lock.lock(); defer { lock.unlock() }
        return limits[side] ?? 3
    }

    public func add(_ tap: TapSide, at t: Double) {
        if let s = side, s != tap || t - lastTap > window { flush() }
        if side == nil { side = tap; firstTap = t }
        count += 1
        lastTap = t
        if count >= limit(tap) { flush() }
    }

    /// Call regularly (e.g. on every sensor sample) to emit finished gestures.
    ///
    /// `pendingSince`: onset of the oldest tap the detector is still deciding
    /// on (TapDetector.oldestPendingOnset). A tap is only reported ~0.2 s
    /// after it starts, so without this the gesture would be closed before
    /// the second tap of a double tap is known.
    public func tick(_ now: Double, pendingSince: Double? = nil) {
        guard side != nil, now - lastTap > window else { return }
        if let p = pendingSince, p > lastTap, p - lastTap <= window { return }
        flush()
    }

    private func flush() {
        guard let s = side else { return }
        onGesture?(TapGesture(side: s, count: count, time: firstTap))
        side = nil
        count = 0
    }
}

// MARK: - Small helpers

/// Fixed-size ring of doubles, oldest first.
struct Ring {
    private var data: [Double]
    private var head = 0
    private(set) var count = 0

    init(capacity: Int) { data = [Double](repeating: 0, count: capacity) }

    mutating func append(_ v: Double) {
        let cap = data.count
        data[(head + count) % cap] = v
        if count < cap { count += 1 } else { head = (head + 1) % cap }
    }

    subscript(i: Int) -> Double { data[(head + i) % data.count] }
}
