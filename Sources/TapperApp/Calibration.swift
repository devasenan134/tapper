import AppKit
import SwiftUI
import TapperCore

// Calibration: learn how taps feel on the surface the laptop is sitting on,
// and what is NOT a tap there.
//
//   name → tap left ×10 → tap right ×10
//        → knock the desk left, right → move the laptop → move the lid   (timed, skippable)
//        → try it (live; profile saved)
//
// Every step is also saved as a recording (recorder format) under
// ~/Library/Application Support/Tapper/calibrations/, so calibrations double
// as labelled data for `tapper-detect replay` / `train`.
//
// Design notes (apple-design skill): every accepted tap or caught bump gives
// feedback on the frame it arrives (dot / count + ripple at its source); the
// highlighted zone moves between steps instead of the page changing, so the
// window stays spatially still; springs are critically damped except the dot
// "pop"; Reduce Motion swaps ripples and moves for cross-fades.

/// Things to do in the "not a tap" steps.
enum OtherKind: Int, CaseIterable {
    case rest, trackpad, deskLeft, deskRight, move, lid

    var title: String {
        switch self {
        case .rest: return "Rest your hands, don't tap"
        case .trackpad: return "Use the trackpad"
        case .deskLeft: return "Knock the desk, left of the laptop"
        case .deskRight: return "Now the desk on the right"
        case .move: return "Move the laptop around"
        case .lid: return "Move the lid"
        }
    }
    var subtitle: String {
        switch self {
        case .rest: return "Keep your hands in typing position. Shift your palms, lean on them, type a few words. These should never count."
        case .trackpad: return "Tap, click and scroll on the trackpad the way you normally do, near both edges. These should never count."
        case .deskLeft, .deskRight: return "Tap and knock the table near the laptop, softly and firmly. These should never count."
        case .move: return "Slide it, lift and set it down, tilt it forward, back and sideways."
        case .lid: return "Push the screen back and forth a little, the way you adjust it."
        }
    }
    var duration: Double {
        switch self {
        case .move, .rest: return 15
        case .trackpad: return 10
        default: return 8
        }
    }
    var label: String {
        switch self {
        case .rest: return "not-tap-resting-hands"
        case .trackpad: return "not-tap-trackpad"
        case .deskLeft: return "not-tap-desk-left"
        case .deskRight: return "not-tap-desk-right"
        case .move: return "not-tap-move-laptop"
        case .lid: return "not-tap-lid"
        }
    }
    var next: OtherKind? { OtherKind(rawValue: rawValue + 1) }
}

/// Saves raw sensor data for the current step. Called from sensor threads.
final class CalibrationTape: @unchecked Sendable {
    private let lock = NSLock()
    private var writer: SessionWriter?

    func swap(_ w: SessionWriter?) {
        lock.lock(); let old = writer; writer = w; lock.unlock()
        old?.close()
    }
    func imu(_ k: IMUReader.Kind, _ t: Double, _ x: Double, _ y: Double, _ z: Double) {
        lock.lock(); let w = writer; lock.unlock(); w?.imu(k, t, x, y, z)
    }
    func lid(_ t: Double, _ a: Double) { lock.lock(); let w = writer; lock.unlock(); w?.lid(t, a) }
    func mic(_ t: Double, _ p: Double, _ hf: Double) { lock.lock(); let w = writer; lock.unlock(); w?.mic(t, p, hf) }
    func event(_ t: Double, _ kind: String) { lock.lock(); let w = writer; lock.unlock(); w?.event(t, kind) }
    var isRecording: Bool { lock.lock(); defer { lock.unlock() }; return writer != nil }
}

@MainActor
final class CalibrationModel: ObservableObject {
    enum Step: Equatable {
        case name
        case taps(TapSide)
        case other(OtherKind)
        case trying
        case failed(String)
    }

    static let tapsPerSide = 10

    @Published var step: Step = .name
    @Published var name: String
    @Published var left: [CalibrationSample] = []
    @Published var right: [CalibrationSample] = []
    @Published var others: [OtherKind: [CalibrationSample]] = [:]
    /// Every jolt felt in a "not a tap" step, including the ones the filters
    /// already refuse (the count shows the step is working even when there is
    /// nothing left to learn).
    @Published var felt: [OtherKind: Int] = [:]
    /// Bumped on every accepted tap / caught bump; drives the ripple.
    @Published var pulse = 0
    @Published var pulseZone: Zone = .palm(.left)
    /// Short-lived note when a tap didn't count.
    @Published var note: String?
    @Published var profile: TapProfile?
    /// Live result in the "try it" step.
    @Published var lastResult: (zone: Zone?, text: String)?
    /// Timed steps: 0…1, and whether the clock has started.
    @Published var progress = 0.0
    @Published var timerRunning = false

    /// Where on the sketch something is happening.
    enum Zone: Equatable { case palm(TapSide), desk(TapSide), laptop, hinge, trackpad }

    /// Asked to change the detector's mode / install a finished profile.
    var setCalibrating: (Bool) -> Void = { _ in }
    var install: (TapProfile) -> Void = { _ in }
    var close: () -> Void = {}
    var inputTiming = "exact"

    let tape: CalibrationTape
    private var sessionDir: URL?
    private var stepIndex = 0
    private var stepStarted = Date.distantPast
    private var lastAccepted = Date.distantPast
    private var noteWork: DispatchWorkItem?
    private var timer: Timer?
    private var timerStart: Date?
    private var lastLid: Double?
    private var lastFelt = Date.distantPast

    init(name: String, tape: CalibrationTape) {
        self.name = name
        self.tape = tape
    }

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var nameExists: Bool { TapProfileStore.all().contains { $0.name.caseInsensitiveCompare(trimmedName) == .orderedSame } }

    func count(_ side: TapSide) -> Int { side == .left ? left.count : right.count }
    func caught(_ kind: OtherKind) -> Int { others[kind]?.count ?? 0 }
    func feltCount(_ kind: OtherKind) -> Int { felt[kind] ?? 0 }
    var totalCaught: Int { others.values.reduce(0) { $0 + $1.count } }

    static var calibrationsDirectory: URL {
        TapProfileStore.directory.deletingLastPathComponent().appendingPathComponent("calibrations", isDirectory: true)
    }

    // MARK: Flow

    func start() {
        guard !trimmedName.isEmpty else { return }
        left = []; right = []; others = [:]; felt = [:]
        profile = nil; lastResult = nil
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        let safe = trimmedName.map { $0.isLetter || $0.isNumber ? $0 : "-" }
        sessionDir = Self.calibrationsDirectory.appendingPathComponent("\(f.string(from: Date()))_\(String(safe))")
        stepIndex = 0
        setCalibrating(true)
        begin(.taps(.left))
    }

    func startOver() { start() }

    func undo() {
        guard case .taps(let side) = step else { return }
        if side == .left { _ = left.popLast() } else if right.isEmpty {
            _ = left.popLast()
            begin(.taps(.left))
        } else { _ = right.popLast() }
    }

    func skip() {
        guard case .other(let kind) = step else { return }
        finish(kind)
    }

    func stopEverything() {
        timer?.invalidate(); timer = nil
        tape.swap(nil)
        setCalibrating(false)
    }

    private func begin(_ s: Step) {
        step = s
        stepStarted = Date()
        note = nil
        timer?.invalidate(); timer = nil
        timerStart = nil; timerRunning = false; progress = 0
        record(s)
        if case .other = s {
            // The clock starts on the first sign of activity, or after 4 s.
            let t = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    /// Saves this step's raw data as its own recording.
    private func record(_ s: Step) {
        let label: String?
        switch s {
        case .taps(let side): label = "tap-\(side.rawValue)-palm"
        case .other(let k): label = k.label
        default: label = nil
        }
        guard let label, let root = sessionDir else { tape.swap(nil); return }
        stepIndex += 1
        let dir = root.appendingPathComponent(String(format: "%02d_%@", stepIndex, label))
        let w = try? SessionWriter(dir: dir, label: label, note: "calibration for \(trimmedName)")
        w?.inputTiming = inputTiming
        tape.swap(w)
    }

    private func tick() {
        guard case .other(let kind) = step else { return }
        if timerStart == nil, Date().timeIntervalSince(stepStarted) > 4 { startClock() }
        guard let s = timerStart else { return }
        progress = min(1, Date().timeIntervalSince(s) / kind.duration)
        if progress >= 1 { finish(kind) }
    }

    private func startClock() {
        guard timerStart == nil else { return }
        timerStart = Date()
        timerRunning = true
    }

    private func finish(_ kind: OtherKind) {
        guard step == .other(kind) else { return }
        if let n = kind.next { begin(.other(n)) } else { train() }
    }

    // MARK: Sensor input (main thread)

    func handle(_ e: TapEvent) {
        switch step {
        case .taps(let side): collectTap(e, side: side)
        case .other(let kind): collectOther(e, kind: kind)
        case .trying: tryOut(e)
        default: break
        }
    }

    func lidAngle(_ angle: Double) {
        defer { lastLid = angle }
        guard case .other = step, let last = lastLid, abs(angle - last) >= 1 else { return }
        startClock()
    }

    private func collectTap(_ e: TapEvent, side: TapSide) {
        guard e.passedFilters, let sample = CalibrationSample(e, label: side == .left ? .left : .right) else {
            // The click that started this step, and a hard tap's own
            // aftershock, aren't worth mentioning.
            guard Date().timeIntervalSince(stepStarted) > 0.6,
                  Date().timeIntervalSince(lastAccepted) > 0.5,
                  case .rejected(let why) = e.outcome,
                  !why.hasPrefix("silent") else { return } // tiny silent bumps: not worth a note
            show(note: Self.friendly(why))
            return
        }
        guard count(side) < Self.tapsPerSide else { return }
        if side == .left { left.append(sample) } else { right.append(sample) }
        lastAccepted = Date()
        pulseZone = .palm(side)
        pulse += 1
        note = nil

        if count(side) == Self.tapsPerSide {
            // Let the last dot land before moving on.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
                guard let self, self.step == .taps(side) else { return }
                self.begin(side == .left ? .taps(.right) : .other(.rest))
            }
        }
    }

    private func collectOther(_ e: TapEvent, kind: OtherKind) {
        // Typing, clicks and trackpad touches are already filtered out live;
        // nothing to learn. On the trackpad step they still show as "felt · ignored".
        if case .rejected(let why) = e.outcome, ["typing", "trackpad click", "trackpad touch"].contains(why),
           kind != .trackpad || why == "typing" { return }
        startClock()
        guard timerStart != nil, progress < 1 else { return }
        let learnable = e.passedFilters ? CalibrationSample(e, label: .other) : nil
        // One knock rings for a few tenths of a second and shows up as several
        // jolts; count it once (unless one of them is something to learn from).
        let now = Date()
        guard learnable != nil || now.timeIntervalSince(lastFelt) > 0.3 else { return }
        lastFelt = now
        felt[kind, default: 0] += 1
        // Only what got past the filters matters: that's what the model must learn to refuse.
        if let learnable { others[kind, default: []].append(learnable) }
        switch kind {
        case .deskLeft: pulseZone = .desk(.left)
        case .deskRight: pulseZone = .desk(.right)
        case .move: pulseZone = .laptop
        case .lid: pulseZone = .hinge
        case .rest: pulseZone = e.side.map { .palm($0) } ?? .laptop
        case .trackpad: pulseZone = .trackpad
        }
        pulse += 1
    }

    private func train() {
        stopEverything()
        let samples = left + right + others.values.flatMap { $0 }
        do {
            let p = try TapTrainer.train(name: trimmedName, samples: samples)
            try TapProfileStore.save(p)
            profile = p
            install(p)
            lastResult = nil
            begin(.trying)
        } catch {
            begin(.failed("\(error)"))
        }
    }

    /// What to vary next, by how many taps this side has so far.
    func coach(_ side: TapSide) -> (text: String, symbol: String) {
        switch count(side) {
        case 0..<3: return ("Thumb, light taps", "hand.point.down")
        case 3..<6: return ("Thumb, firmer taps", "hand.point.down.fill")
        case 6..<8: return ("Now another finger", "hand.point.up.left")
        default: return ("A little nearer the edge", "arrow.left.and.right")
        }
    }

    /// "Try it" step: show double / triple taps once they're grouped.
    func gesture(_ g: TapperCore.TapGesture) {
        guard step == .trying, g.count > 1 else { return }
        let names = [2: "Double", 3: "Triple"]
        lastResult = (.palm(g.side), "\(names[min(g.count, 3)]!) · \(g.side == .left ? "Left" : "Right")")
        pulseZone = .palm(g.side)
        pulse += 1
    }

    private func tryOut(_ e: TapEvent) {
        if let side = e.side {
            lastResult = (.palm(side), side == .left ? "Left" : "Right")
            pulseZone = .palm(side)
            pulse += 1
            return
        }
        guard case .rejected(let why) = e.outcome else { return }
        if why.hasPrefix("not a palm tap") || why == "lid moved" || why == "laptop already moving" || why.hasPrefix("silent") && e.features.shockPeak > 0.03 {
            lastResult = (nil, "Not a tap")
        } else if why.hasPrefix("unsure") {
            lastResult = (nil, "Not sure")
        }
    }

    private func show(note text: String) {
        note = text
        noteWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.note = nil }
        noteWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.2, execute: w)
    }

    static func friendly(_ reason: String) -> String {
        switch reason {
        case "typing": return "That one didn't count — a key was pressed."
        case "trackpad click": return "That one didn't count — the trackpad clicked."
        case "trackpad touch": return "That one didn't count — a finger touched the trackpad."
        case "laptop already moving": return "That one didn't count — the laptop was still moving."
        case "lid moved": return "That one didn't count — the lid moved."
        case let r where r.hasPrefix("not still"): return "That one didn't count — wait a moment between taps."
        default: return "That one didn't count."
        }
    }
}

// MARK: - Window

@MainActor
final class CalibrationWindow: NSObject, NSWindowDelegate {
    let model: CalibrationModel
    private let window: NSWindow
    var onClose: () -> Void = {}

    init(model: CalibrationModel) {
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 480),
                          styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init()
        window.title = "Calibrate"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: CalibrationView(model: model))
        window.delegate = self
        model.close = { [weak self] in self?.window.close() }
    }

    func show() {
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        model.stopEverything()
        onClose()
    }
}

// MARK: - Views

struct CalibrationView: View {
    @ObservedObject var model: CalibrationModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var spring: Animation { reduceMotion ? .easeOut(duration: 0.2) : .spring(response: 0.35, dampingFraction: 1) }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.top, 36)
                .padding(.horizontal, 32)
            Spacer(minLength: 16)
            if model.step == .name {
                CalibrationTips()
                    .frame(height: 190)
                    .padding(.horizontal, 36)
                    .transition(.opacity)
            } else {
                Sketch(model: model)
                    .frame(height: 170)
                    .padding(.horizontal, 20)
                    .transition(.opacity)
            }
            Spacer(minLength: 16)
            footer
                .padding(.horizontal, 32)
                .padding(.bottom, 24)
        }
        .frame(width: 440, height: 480)
        .animation(spring, value: model.step)
    }

    // Title + one line of instruction. Cross-fades between steps.
    @ViewBuilder private var header: some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.system(size: 20, weight: .semibold))
                .tracking(-0.2)
            Text(subtitle)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .id(title)
        .transition(.opacity)
    }

    private var title: String {
        switch model.step {
        case .name: return "Calibrate a surface"
        case .taps(.left): return "Tap the left palm rest"
        case .taps(.right): return "Now the right palm rest"
        case .other(let k): return k.title
        case .trying: return "\(model.trimmedName) is ready"
        case .failed: return "Couldn't learn this surface"
        }
    }

    private var subtitle: String {
        switch model.step {
        case .name:
            return "Taps feel different on a desk, a bed or your lap. Name where the laptop is now. About two minutes."
        case .taps(let side):
            return "Hands on the keyboard as if typing, then tap the \(side == .left ? "left" : "right") palm rest. Follow the hint below each tap."
        case .other(let k):
            return k.subtitle
        case .trying:
            let p = model.profile
            let acc = Int(((p?.trainingAccuracy ?? 0) * 100).rounded())
            if acc < 90 { return "It told \(acc)% of your taps apart. Tapping nearer the edges may help." }
            return "Try single, double and triple taps on either side. Double tap like a double-click: two quick taps, under a third of a second apart."
        case .failed(let why):
            return why
        }
    }

    /// "12 felt · 10 already ignored · 2 to learn from"
    private func feltCaption(_ kind: OtherKind) -> String {
        guard model.timerRunning else { return "Starts when you begin" }
        let felt = model.feltCount(kind), learn = model.caught(kind)
        if felt == 0 { return "Nothing felt yet" }
        let blocked = max(0, felt - learn)
        var parts = ["\(felt) felt"]
        if blocked > 0 { parts.append("\(blocked) already ignored") }
        if learn > 0 { parts.append("\(learn) to learn from") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var footer: some View {
        switch model.step {
        case .name:
            VStack(spacing: 14) {
                TextField("Surface name", text: $model.name, prompt: Text("Desk"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 15))
                    .frame(width: 220)
                    .onSubmit { model.start() }
                Text(model.nameExists ? "Replaces the existing “\(model.trimmedName)” profile." : " ")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Start") { model.start() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
                    .disabled(model.trimmedName.isEmpty)
            }
        case .taps(let side):
            VStack(spacing: 14) {
                // Like Touch ID's "adjust your grip": a new way to tap every
                // few taps, so the profile sees the variety real use has.
                Label(model.coach(side).text, systemImage: model.coach(side).symbol)
                    .font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    .foregroundStyle(Color.accentColor)
                    .id(model.coach(side).text)
                    .transition(.opacity)
                    .animation(.easeOut(duration: 0.2), value: model.coach(side).text)
                Dots(filled: model.count(side), total: CalibrationModel.tapsPerSide)
                    .id(side)
                Text(model.note ?? " ")
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
                    .animation(.easeOut(duration: 0.15), value: model.note)
                HStack {
                    Button("Start Over") { model.startOver() }
                    Spacer()
                    Button("Undo Last Tap") { model.undo() }
                        .disabled(model.left.isEmpty && model.right.isEmpty)
                }
            }
        case .other(let kind):
            VStack(spacing: 12) {
                Ring(progress: model.progress, count: model.feltCount(kind))
                Text(feltCaption(kind))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                HStack {
                    Button("Start Over") { model.startOver() }
                    Spacer()
                    Button("Skip") { model.skip() }
                }
            }
        case .trying:
            VStack(spacing: 14) {
                Text(model.lastResult?.text ?? " ")
                    .font(.system(size: 28, weight: .semibold))
                    .tracking(-0.4)
                    .foregroundStyle(model.lastResult?.zone == nil ? Color.secondary : Color.accentColor)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.12), value: model.lastResult?.text)
                HStack {
                    Button("Recalibrate") { model.startOver() }
                    Spacer()
                    Button("Done") { model.close() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        case .failed:
            HStack {
                Button("Cancel") { model.close() }
                Spacer()
                Button("Try Again") { model.startOver() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

/// Ten dots; each fills the instant its tap is accepted.
struct Dots: View {
    let filled: Int
    let total: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<total, id: \.self) { i in
                Circle()
                    .fill(i < filled ? Color.accentColor : Color.secondary.opacity(0.22))
                    .frame(width: 10, height: 10)
                    .scaleEffect(i < filled || reduceMotion ? 1 : 0.8)
                    // A tap is a physical impulse, so the dot gets a little bounce.
                    .animation(reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.25, dampingFraction: 0.7), value: filled)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("\(filled) of \(total) taps")
    }
}

/// Time left in a timed step, with the number of bumps caught in the middle.
struct Ring: View {
    let progress: Double
    let count: Int

    var body: some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.18), lineWidth: 4)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(count)")
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .contentTransition(.numericText())
                .animation(.easeOut(duration: 0.15), value: count)
        }
        .frame(width: 44, height: 44)
        .accessibilityElement()
        .accessibilityLabel("\(count) jolts felt, \(Int(progress * 100)) percent done")
    }
}

/// Top-down sketch: the desk, the laptop's lower half (hinge, keyboard,
/// trackpad, palm rests). The zone for the current step is highlighted;
/// taps and bumps ripple from where they happened.
struct Sketch: View {
    @ObservedObject var model: CalibrationModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ripple: CGFloat = 2.2 // fully faded out
    @State private var flash: Double = 0

    private var active: CalibrationModel.Zone? {
        switch model.step {
        case .taps(let s): return .palm(s)
        case .other(.deskLeft): return .desk(.left)
        case .other(.deskRight): return .desk(.right)
        case .other(.move), .other(.rest): return .laptop
        case .other(.lid): return .hinge
        case .other(.trackpad): return .trackpad
        case .trying: return model.lastResult?.zone
        default: return nil
        }
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let deskW = 44.0
            let laptop = CGRect(x: deskW, y: 0, width: w - deskW * 2, height: h)
            let pad = 12.0
            let hinge = CGRect(x: laptop.minX + pad, y: 0, width: laptop.width - pad * 2, height: 8)
            let keyboard = CGRect(x: laptop.minX + pad * 2, y: pad + 6, width: laptop.width - pad * 4, height: h * 0.40)
            let trackpad = CGRect(x: laptop.midX - laptop.width * 0.17, y: h * 0.53, width: laptop.width * 0.34, height: h * 0.39)
            let palmL = CGRect(x: laptop.minX + pad, y: trackpad.minY, width: trackpad.minX - laptop.minX - pad * 2, height: trackpad.height)
            let palmR = CGRect(x: trackpad.maxX + pad, y: trackpad.minY, width: laptop.maxX - trackpad.maxX - pad * 2, height: trackpad.height)
            let deskL = CGRect(x: 0, y: h * 0.2, width: deskW - 8, height: h * 0.6)
            let deskR = CGRect(x: w - deskW + 8, y: h * 0.2, width: deskW - 8, height: h * 0.6)

            let rect: (CalibrationModel.Zone) -> CGRect = { z in
                switch z {
                case .palm(.left): return palmL
                case .palm(.right): return palmR
                case .desk(.left): return deskL
                case .desk(.right): return deskR
                case .laptop: return laptop
                case .hinge: return hinge
                case .trackpad: return trackpad
                }
            }
            let zone = rect(active ?? model.pulseZone)
            let rippleAt = rect(model.pulseZone)

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.10)))
                    .frame(width: laptop.width, height: laptop.height)
                    .offset(x: laptop.minX)
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.07))
                    .frame(width: keyboard.width, height: keyboard.height)
                    .offset(x: keyboard.minX, y: keyboard.minY)
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14))
                    .frame(width: trackpad.width, height: trackpad.height)
                    .offset(x: trackpad.minX, y: trackpad.minY)

                // Highlighted zone: moves between steps instead of the page changing.
                RoundedRectangle(cornerRadius: active == .hinge ? 4 : (active == .laptop ? 18 : 10), style: .continuous)
                    .fill(Color.accentColor.opacity((active == .laptop ? 0.06 : 0.16) + flash * 0.25))
                    .overlay(RoundedRectangle(cornerRadius: active == .hinge ? 4 : (active == .laptop ? 18 : 10), style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.55)))
                    .frame(width: zone.width, height: zone.height)
                    .offset(x: zone.minX, y: zone.minY)
                    .opacity(active == nil ? 0 : 1)

                if !reduceMotion {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .frame(width: 44, height: 44)
                        .scaleEffect(ripple)
                        .opacity(Double(max(0, 2.2 - ripple)) / 1.2)
                        .offset(x: rippleAt.midX - 22, y: rippleAt.midY - 22)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityHidden(true)
        .onChange(of: model.pulse) {
            if reduceMotion {
                flash = 1
                withAnimation(.easeOut(duration: 0.35)) { flash = 0 }
            } else {
                // Restart from the start every time, even mid-ripple.
                var t = Transaction(); t.disablesAnimations = true
                withTransaction(t) { ripple = 0.6; flash = 1 }
                withAnimation(.easeOut(duration: 0.5)) { ripple = 2.2 }
                withAnimation(.spring(response: 0.4, dampingFraction: 1)) { flash = 0 }
            }
        }
    }
}
