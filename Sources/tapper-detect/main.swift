import Foundation
import TapperCore

// tapper-detect: run the left/right tap classifier
//
//   tapper-detect replay <recording folder>...   score it on saved recordings
//   tapper-detect gestures <recording folder>... print recording,time,side,count per gesture (CSV)
//   tapper-detect live                           classify taps as you make them
//   tapper-detect train --name Desk <folder>...  learn a surface profile from
//                                                left/right tap recordings
//
// Options (replay and live):
//   --profile NAME|FILE  use a calibrated surface profile instead of the rules
//   --no-mic             ignore the microphone (live: don't open it; replay: ignore mic_env.csv)
//   --calibrating        replay: run the detector as the calibration window does
//   --side-mic on|off    train: use the mic for left / right (default: when most taps were heard)
//   -v, --verbose        also show rejected candidates and every feature
//   --both               rules: require both votes (gyro y and shock/tilt ratio) to agree
//   --flip-y             rules: swap the meaning of gyro y

setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - Options

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ names: String...) -> Bool {
    let hit = args.contains { names.contains($0) }
    args.removeAll { names.contains($0) }
    return hit
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}
let verbose = flag("-v", "--verbose")
var profile: TapProfile?
if let name = option("--profile") {
    do { profile = try TapProfileStore.load(named: name) } catch {
        print("could not load profile \(name): \(error)")
        exit(1)
    }
}
let profileName = option("--name")
let profileOut = option("--out")
let sideMic: Bool? = option("--side-mic").map { $0 == "on" }
let noMic = flag("--no-mic")
let calibratingReplay = flag("--calibrating")
var config = TapDetectorConfig()
if flag("--both") { config.requireBothVotes = true }
if flag("--flip-y") { config.flipGyroY = true }
let useColor = isatty(STDOUT_FILENO) != 0

func color(_ s: String, _ code: String) -> String { useColor ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
func sideText(_ s: TapSide?) -> String {
    switch s {
    case .left?: return color("LEFT ", "1;34")
    case .right?: return color("RIGHT", "1;35")
    case nil: return "  -  "
    }
}
func vote(_ s: TapSide?) -> String { s.map { $0 == .left ? "L" : "R" } ?? "·" }

func describe(_ e: TapEvent) -> String {
    let f = e.features
    let ratio = f.ratio.isFinite ? String(format: "%5.1f", f.ratio) : "  inf"
    var line = String(format: "shock %.3f  tilt %+6.1f  roll %+6.1f  ratio %@  ",
                      f.shockPeak, f.gyroXPeak, f.gyroYPeak, ratio)
    if let p = e.probabilityRight {
        line += String(format: "P(right) %3.0f%%", p * 100)
        if let pt = e.probabilityTap { line += String(format: "  P(tap) %3.0f%%", pt * 100) }
    } else if let pt = e.probabilityTap {
        line += String(format: "P(tap) %3.0f%%", pt * 100)
    } else {
        line += "votes y:\(vote(e.gyroVote)) r:\(vote(e.ratioVote))"
    }
    if verbose {
        line += String(format: "  | mic %.0f× @%+.0fms", f.micSNR, f.micLag)
        line += String(format: "  | pre %.3f  rot-before %.1f  yArea %+.0f  z %+.1f  tiltΔ %.2f  after %.2f/%.1f  lidΔ %.0f",
                       f.preShock, f.rotationBefore, f.gyroYArea, f.gyroZPeak, f.tiltChange, f.motionAfter, f.rotationAfter, f.lidChange)
    }
    return line
}

func printEvent(_ e: TapEvent, time: Double) {
    switch e.outcome {
    case .tap(let side):
        let tag = e.confident ? "" : color(e.probabilityRight == nil ? "  (one vote)" : "  (less sure)", "2")
        print(String(format: "%7.2f  ", time) + sideText(side) + "  " + describe(e) + tag)
    case .rejected(let why):
        guard verbose else { return }
        print(color(String(format: "%7.2f  skip   ", time) + describe(e) + "  ← " + why, "2"))
    }
}

// MARK: - Replay

final class RecordedInput: InputActivitySource {
    var keys: [Double] = []
    var clicks: [Double] = []
    var touches: [Double] = []
    /// Recordings made before exact input timing have times on a 0.5 s grid.
    var slack = 0.0
    func happened(_ kind: InputKind, from: Double, to: Double) -> Bool {
        (kind == .key ? keys : kind == .click ? clicks : touches).contains { $0 >= from - slack && $0 <= to + slack }
    }
}

func readCSV(_ url: URL) -> [[Substring]] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(separator: "\n").dropFirst().map { $0.split(separator: ",", omittingEmptySubsequences: false) }
}

func expectedSide(_ label: String) -> TapSide?? {
    // .some(side) for tap recordings, .some(nil) for "nothing should fire", nil if unknown
    if label.hasPrefix("tap-") {   // the surface can be in the label too: tap-left-single-desk
        if label.contains("left") { return .some(.left) }
        if label.contains("right") { return .some(.right) }
        if label.contains("mixed") || label.contains("after-typing") { return nil }
    }
    if label.hasPrefix("not-tap") || label.contains("desk") || label.contains("move") || label.contains("lid")
        || label.contains("typing") || label.contains("click") || label.contains("normal-use") { return .some(nil) }
    if label.contains("left") { return .some(.left) }
    if label.contains("right") { return .some(.right) }
    if label.hasPrefix("tap") || label.hasPrefix("knock") { return nil }
    return .some(nil)
}

struct Score { var correct = 0, wrong = 0, falsePositive = 0, rejected = 0, files = 0 }

/// Per-label measurements of every tap-shaped candidate (passed the stillness
/// and forward-tilt checks), whatever side it was given.
var byLabel: [String: [(roll: Double, ratio: Double, side: TapSide?)]] = [:]
var labelOrder: [String] = []

func median(_ v: [Double]) -> Double {
    let s = v.filter { $0.isFinite }.sorted()
    guard !s.isEmpty else { return .nan }
    return s.count % 2 == 1 ? s[s.count / 2] : (s[s.count / 2 - 1] + s[s.count / 2]) / 2
}

func printPositionMap() {
    guard !byLabel.isEmpty else { return }
    print("\n" + color("== by position (taps that passed the stillness and tilt checks)", "1"))
    print("   label                     n   roll (gyro y)  median   ratio  range        median   → given")
    for label in labelOrder {
        guard let rows = byLabel[label], !rows.isEmpty else { continue }
        let rolls = rows.map(\.roll), ratios = rows.map(\.ratio).filter { $0.isFinite }
        let l = rows.filter { $0.side == .left }.count, r = rows.filter { $0.side == .right }.count
        let skip = rows.count - l - r
        print("   " + label.padding(toLength: 24, withPad: " ", startingAt: 0) + String(format: " %3d   %+5.1f … %+5.1f   %+6.1f   %5.1f … %5.1f   %6.1f   → %dL %dR %d?",
                     rows.count, rolls.min() ?? .nan, rolls.max() ?? .nan, median(rolls),
                     ratios.min() ?? .nan, ratios.max() ?? .nan, median(ratios), l, r, skip))
    }
    print("   rule now: roll < -\(config.gyroYDeadzone) → L, > +\(config.gyroYDeadzone) → R;  ratio ≤ \(config.ratioLeftMax) → L, ≥ \(config.ratioRightMin) → R")
}

/// Runs a detector over one recording. Returns the label and every candidate.
var lastGestures: [Int: Int] = [:]
var lastGestureList: [TapGesture] = []

func run(_ folder: String, calibrating: Bool = false) -> (label: String, events: [TapEvent])? {
    let dir = URL(fileURLWithPath: folder, isDirectory: true)
    guard let metaData = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
          let meta = try? JSONSerialization.jsonObject(with: metaData) as? [String: Any] else {
        print("skipping \(folder): no meta.json")
        return nil
    }
    let label = meta["label"] as? String ?? "?"

    // Merge accel + gyro into one time-ordered stream, like the live sensor.
    var samples: [(t: Double, gyro: Bool, x: Double, y: Double, z: Double)] = []
    for (file, isGyro) in [("accel.csv", false), ("gyro.csv", true)] {
        for r in readCSV(dir.appendingPathComponent(file)) where r.count >= 4 {
            samples.append((Double(r[0]) ?? 0, isGyro, Double(r[1]) ?? 0, Double(r[2]) ?? 0, Double(r[3]) ?? 0))
        }
    }
    // Lid angle, as a third kind of sample (gyro: nil).
    var lid: [(t: Double, angle: Double)] = []
    for r in readCSV(dir.appendingPathComponent("lid.csv")) where r.count >= 2 {
        lid.append((Double(r[0]) ?? 0, Double(r[1]) ?? 0))
    }
    // Microphone envelope (high-passed peak per ms).
    var mic: [(t: Double, hf: Double)] = []
    if !noMic {
        for r in readCSV(dir.appendingPathComponent("mic_env.csv")) where r.count >= 3 {
            mic.append((Double(r[0]) ?? 0, Double(r[2]) ?? 0))
        }
    }
    samples.sort { $0.t < $1.t }
    let input = RecordedInput()
    if (meta["input_timing"] as? String) != "exact" { input.slack = LiveInput.coarseResolution }
    for r in readCSV(dir.appendingPathComponent("events.csv")) where r.count >= 2 {
        let t = Double(r[0]) ?? 0
        switch r[1] {
        case "key", "mod": input.keys.append(t)
        case "click", "rclick": input.clicks.append(t)
        case "touch": input.touches.append(t)
        default: break
        }
    }

    let detector = TapDetector(config: config)
    detector.input = input
    detector.calibrating = calibrating
    if !calibrating { detector.profile = profile }
    var events: [TapEvent] = []
    // Group into single / double / triple taps, as the app does.
    let grouper = GestureGrouper(window: detector.config.followUpWindow)
    var gestures: [Int: Int] = [:]
    lastGestureList = []
    grouper.onGesture = { gestures[$0.count, default: 0] += 1; lastGestureList.append($0) }
    detector.onEvent = { e in
        events.append(e)
        if let side = e.side { grouper.add(side, at: e.time) }
    }
    var li = 0, mi = 0
    for s in samples {
        while li < lid.count, lid[li].t <= s.t { detector.feedLid(lid[li].t, lid[li].angle); li += 1 }
        while mi < mic.count, mic[mi].t <= s.t { detector.feedMic(mic[mi].t, mic[mi].hf); mi += 1 }
        if s.gyro { detector.feedGyro(s.t, s.x, s.y, s.z) } else {
            detector.feedAccel(s.t, s.x, s.y, s.z)
            grouper.tick(s.t, pendingSince: detector.oldestPendingOnset)
        }
    }
    grouper.tick(.infinity, pendingSince: nil)
    lastGestures = gestures
    return (label, events)
}

func replay(_ folders: [String]) {
    var total = Score()
    if let profile { print("profile: \(profile.name)") }
    for folder in folders {
        guard let (label, events) = run(folder, calibrating: calibratingReplay) else { continue }
        let expect = expectedSide(label)
        let g = lastGestures
        print("\n" + color("== \(URL(fileURLWithPath: folder).lastPathComponent)", "1") + "   label: \(label)")
        var score = Score(files: 1)
        if !labelOrder.contains(label) { labelOrder.append(label) }
        for e in events {
            var tapShaped = e.side != nil
            if case .rejected(let why) = e.outcome, why.hasPrefix("votes disagree") || why == "no clear side" || why.hasPrefix("unsure") { tapShaped = true }
            if tapShaped { byLabel[label, default: []].append((e.features.gyroYPeak, e.features.ratio, e.side)) }
            printEvent(e, time: e.time)
            switch (e.side, expect) {
            case (nil, _): score.rejected += 1
            case let (side?, .some(want?)): if side == want { score.correct += 1 } else { score.wrong += 1 }
            case (_?, .some(nil)): score.falsePositive += 1
            case (_?, nil): break
            }
        }
        if !g.isEmpty {
            print("   gestures: " + (1...3).map { "\(g[$0] ?? 0)× " + ["", "single", "double", "triple"][$0] }.joined(separator: ", "))
        }
        switch expect {
        case .some(let want?):
            print("   → \(score.correct) \(want.rawValue) correct, \(score.wrong) wrong side, \(score.rejected) candidates skipped")
        case .some(nil):
            print("   → \(score.falsePositive) false taps (should be 0), \(score.rejected) candidates skipped")
        case nil:
            print("   → no expected side for this label")
        }
        total.correct += score.correct; total.wrong += score.wrong
        total.falsePositive += score.falsePositive; total.rejected += score.rejected; total.files += 1
    }

    printPositionMap()
    let judged = total.correct + total.wrong
    print("\n" + color("== total over \(total.files) recording(s)", "1"))
    if judged > 0 {
        print(String(format: "   side accuracy: %d / %d = %.1f%%", total.correct, judged, 100 * Double(total.correct) / Double(judged)))
    }
    print("   false taps in non-tap recordings: \(total.falsePositive)")
    print("   candidates skipped: \(total.rejected)" + (verbose ? "" : "  (use -v to see why)"))
}

// MARK: - Train

func train(_ folders: [String]) {
    guard let name = profileName else {
        print("train needs --name (e.g. --name Desk)")
        exit(2)
    }
    var samples: [CalibrationSample] = []
    for folder in folders {
        guard let (label, events) = run(folder, calibrating: true) else { continue }
        guard case .some(let want) = expectedSide(label) else { continue }
        let kind: CalibrationSample.Label = want == .left ? .left : want == .right ? .right : .other
        let got = events.filter(\.passedFilters).compactMap { CalibrationSample($0, label: kind) }
        samples += got
        print("  \(URL(fileURLWithPath: folder).lastPathComponent): \(got.count) \(kind.rawValue)")
    }
    do {
        let p = try TapTrainer.train(name: name, samples: samples, sideMic: sideMic)
        let url = profileOut.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? TapProfileStore.url(for: name)
        try TapProfileStore.save(p, to: url)
        print(String(format: "profile %@ (side uses mic: %@): %d left, %d right, %d not taps; side fits %.0f%%, tap/not fits %@; shock threshold %.3f g, rotation gate %.1f deg/s",
                     p.name, p.sideUsesMic ? "yes" : "no", p.leftCount, p.rightCount, p.otherCount, p.trainingAccuracy * 100,
                     p.tapAccuracy.map { String(format: "%.0f%%", $0 * 100) } ?? "-", p.shockThreshold, p.maxRotationBefore))
        print("saved → \(url.path)")
    } catch {
        print("training failed: \(error)")
        exit(1)
    }
}

// MARK: - Live

func live() {
    let engine = LiveTapEngine(config: config)
    engine.detector.profile = profile
    if let profile { print("profile: \(profile.name)") }
    let start = Clock.now()
    engine.onEvent = { e in printEvent(e, time: e.time - start) }
    engine.onGesture = { g in
        let name = ["", "single", "double", "triple"][min(g.count, 3)]
        print(color("         → \(name) tap \(g.side.rawValue)", "1;32"))
    }
    let problems = engine.start(promptForInput: true)
    engine.setMic(!noMic)
    for p in problems { print("! \(p)") }
    guard engine.imu.accelOK, engine.imu.gyroOK else {
        print("motion sensor unavailable")
        exit(1)
    }
    print("Listening. Tap the palm rest left or right of the trackpad. Ctrl-C to quit.\n")
    signal(SIGINT, SIG_IGN)
    let sig = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
    sig.setEventHandler { print(""); exit(0) }
    sig.resume()
    dispatchMain()
}

// MARK: - Main

func allRecordings(_ given: [String]) -> [String] {
    var folders = given
    if folders.isEmpty {
        // default: every recording
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("recorder/recordings")
        folders = ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
            .filter { !$0.hasPrefix(".") }.sorted().map { root.appendingPathComponent($0).path }
    }
    return folders
}

switch args.first {
case "replay":
    replay(allRecordings(Array(args.dropFirst())))
case "gestures":
    for folder in args.dropFirst() where run(folder) != nil {
        let id = URL(fileURLWithPath: folder).lastPathComponent
        for g in lastGestureList { print(String(format: "%@,%.3f,%@,%d", id, g.time, g.side.rawValue, g.count)) }
    }
case "train":
    train(allRecordings(Array(args.dropFirst())))
case "live":
    live()
default:
    print("""
    usage:
      tapper-detect replay [recording folder...]   score the classifier (default: all recordings)
      tapper-detect gestures <recording folder...> print recording,time,side,count per gesture (CSV)
      tapper-detect live                           classify taps as you make them
      tapper-detect train --name NAME [folder...]  learn a surface profile from left/right recordings
                                                   (--out FILE to save somewhere else)

    options: --profile NAME|FILE (use a calibrated profile), -v (show skipped candidates + all features),
             --both (rules: require both votes), --flip-y
    """)
    exit(args.isEmpty ? 0 : 2)
}
