import Foundation

// =====================================================================
//  Calibrated left/right classifier.
//
//  The hand rules in TapDetector were learned on one setup (laptop on a
//  bed) and fall apart on another (on a hard table): the way the chassis
//  rocks depends on what it is sitting on. So instead each surface gets a
//  small profile learned from ~10 taps per side:
//
//    shape features  the first 60 ms of the tap, in 5 time bins, for each
//                    accel and gyro axis, divided by the tap's peak shock
//                    so how hard you tap cancels out (30 numbers)
//    side model      logistic regression on the standardised features
//    tap model       a second logistic regression, "palm-rest tap or not",
//                    on the shape plus context the shape normalisation throws
//                    away (shock strength, rotation per shock, rocking before,
//                    tilt / motion / lid change after). Trained on the
//                    calibration taps versus everything caught while the user
//                    knocked the desk, moved the laptop and moved the lid.
//
//  Held-out tests on the recordings: ~88–100 % side accuracy within one
//  setup, which is why a profile is per surface ("Desk", "Bed", "Lap").
// =====================================================================

/// Time bins (ms after the onset) the tap's shape is averaged over.
public let shapeBinsMs: [(Double, Double)] = [(0, 5), (5, 10), (10, 20), (20, 35), (35, 60)]

/// Standardise, then logistic regression. Positive score = class 1.
public struct LinearModel: Codable, Sendable, Equatable {
    public var mean: [Double]
    public var scale: [Double]
    public var weights: [Double]
    public var bias: Double

    /// NaN inputs (e.g. no microphone) count as average, so they don't push either way.
    public func probability(_ x: [Double]) -> Double {
        guard x.count == weights.count else { return 0.5 }
        var s = bias
        for k in 0..<weights.count where x[k].isFinite { s += weights[k] * (x[k] - mean[k]) / scale[k] }
        return 1 / (1 + exp(-max(-30, min(30, s))))
    }

    /// Batch gradient descent with L2. `sampleWeights` lets each class count
    /// equally when one has many more examples. Tiny data, so this is instant.
    public static func fit(_ X: [[Double]], _ y: [Double], sampleWeights: [Double]? = nil,
                           l2: Double = 0.1, epochs: Int = 400, rate: Double = 0.1) -> LinearModel {
        let n = Double(X.count), m = X[0].count
        let sw = sampleWeights ?? [Double](repeating: 1, count: X.count)
        var mean = [Double](repeating: 0, count: m)
        var scale = [Double](repeating: 0, count: m)
        for k in 0..<m {
            let col = X.map { $0[k] }.filter(\.isFinite)
            guard !col.isEmpty else { mean[k] = 0; scale[k] = 1; continue }
            mean[k] = col.reduce(0, +) / Double(col.count)
            let v = col.reduce(0) { $0 + ($1 - mean[k]) * ($1 - mean[k]) } / Double(col.count)
            scale[k] = v > 1e-12 ? v.squareRoot() : 1
        }
        // Missing values (NaN) become the average: 0 after standardising.
        let Z = X.map { row in (0..<m).map { row[$0].isFinite ? (row[$0] - mean[$0]) / scale[$0] : 0 } }
        var w = [Double](repeating: 0, count: m), b = 0.0
        for _ in 0..<epochs {
            var gw = [Double](repeating: 0, count: m), gb = 0.0
            for i in 0..<Z.count {
                var s = b
                for k in 0..<m { s += w[k] * Z[i][k] }
                let e = (1 / (1 + exp(-max(-30, min(30, s)))) - y[i]) * sw[i]
                for k in 0..<m { gw[k] += e * Z[i][k] }
                gb += e
            }
            for k in 0..<m { w[k] -= rate * (gw[k] / n + l2 * w[k]) }
            b -= rate * gb / n
        }
        return LinearModel(mean: mean, scale: scale, weights: w, bias: b)
    }
}

/// Learned profile for one surface. Saved as JSON.
public struct TapProfile: Codable, Sendable, Equatable {
    public static let currentVersion = 3

    public var version = TapProfile.currentVersion
    public var name: String
    public var created: Date
    public var leftCount: Int
    public var rightCount: Int
    /// Things that were not taps (desk knocks, moving the laptop, the lid).
    public var otherCount: Int
    /// Share of the calibration taps put on the right side (training data).
    public var trainingAccuracy: Double
    /// Share of calibration taps and non-taps the tap model gets right (training data).
    public var tapAccuracy: Double?

    /// Left (0) or right (1), from the shape (plus mic timing and loudness
    /// when `sideUsesMic`).
    public var side: LinearModel
    public var sideUsesMic: Bool
    /// Not a tap (0) or a palm-rest tap (1), from shape + context. Nil if no
    /// non-taps were collected.
    public var tap: LinearModel?

    /// Onset threshold (g) suited to how hard taps land on this surface.
    public var shockThreshold: Double
    /// Rotation allowed just before a tap (deg/s). Some surfaces let the
    /// laptop rock a little between taps, so this is learned too.
    public var maxRotationBefore: Double

    /// Probability the tap was on the right side.
    public func probabilityRight(shape: [Double], mic: [Double]) -> Double {
        side.probability(Self.sideInput(shape: shape, mic: mic, usesMic: sideUsesMic))
    }

    /// Side model input: the shape, plus the sound's lag and loudness per shock.
    static func sideInput(shape: [Double], mic: [Double], usesMic: Bool) -> [Double] {
        usesMic ? shape + Array(mic.dropFirst()) : shape
    }

    /// Probability this was a palm-rest tap at all; nil without a tap model.
    public func probabilityTap(shape: [Double], context: [Double]) -> Double? {
        tap?.probability(shape + context)
    }
}

/// One example collected for calibration.
public struct CalibrationSample: Sendable {
    public enum Label: String, Sendable { case left, right, other }
    public var label: Label
    public var shape: [Double]
    public var context: [Double]
    /// TapFeatures.micVector (NaN without mic).
    public var mic: [Double]
    public var shockPeak: Double
    public var rotationBefore: Double

    public init(label: Label, shape: [Double], context: [Double], mic: [Double], shockPeak: Double, rotationBefore: Double) {
        self.label = label
        self.shape = shape
        self.context = context
        self.mic = mic
        self.shockPeak = shockPeak
        self.rotationBefore = rotationBefore
    }

    /// From a detector event that passed the filters.
    public init?(_ e: TapEvent, label: Label) {
        guard let shape = e.shape else { return nil }
        self.init(label: label, shape: shape, context: e.features.context, mic: e.features.micVector,
                  shockPeak: e.features.shockPeak, rotationBefore: e.features.rotationBefore)
    }
}

public enum TapTrainer {
    /// Taps needed on each side before training is allowed.
    public static let minPerSide = 6
    /// Non-taps needed before a tap / not-a-tap model is trained.
    public static let minOther = 3

    public enum TrainError: Error, CustomStringConvertible {
        case notEnough(left: Int, right: Int)
        public var description: String {
            switch self {
            case let .notEnough(l, r): return "need at least \(TapTrainer.minPerSide) taps per side (have \(l) left, \(r) right)"
            }
        }
    }

    /// `sideMic`: use the microphone for left / right. Default: when most taps were heard.
    public static func train(name: String, samples: [CalibrationSample], sideMic: Bool? = nil) throws -> TapProfile {
        let taps = samples.filter { $0.label != .other }
        let others = samples.filter { $0.label == .other }
        let left = taps.filter { $0.label == .left }.count
        let right = taps.count - left
        guard left >= minPerSide, right >= minPerSide else { throw TrainError.notEnough(left: left, right: right) }

        let heard = taps.filter { $0.mic[0].isFinite }.count
        let usesMic = sideMic ?? (Double(heard) >= 0.8 * Double(taps.count))
        let sideX = taps.map { TapProfile.sideInput(shape: $0.shape, mic: $0.mic, usesMic: usesMic) }
        let side = LinearModel.fit(sideX, taps.map { $0.label == .right ? 1 : 0 })
        let sideOK = zip(sideX, taps).filter { (side.probability($0) > 0.5) == ($1.label == .right) }.count

        var tap: LinearModel?
        var tapAccuracy: Double?
        if others.count >= minOther {
            let all = taps + others
            let X = all.map { $0.shape + $0.context }
            let y = all.map { $0.label == .other ? 0.0 : 1.0 }
            // Each class counts as much as the other, however many examples it has.
            let wTap = Double(all.count) / (2 * Double(taps.count)), wOther = Double(all.count) / (2 * Double(others.count))
            let m = LinearModel.fit(X, y, sampleWeights: y.map { $0 == 1 ? wTap : wOther })
            let ok = zip(X, y).filter { (m.probability($0) > 0.5) == ($1 == 1) }.count
            tap = m
            tapAccuracy = Double(ok) / Double(all.count)
        }

        // Onset threshold. With a tap model guarding against bumps it can sit
        // just under the lightest calibration taps; without one stay cautious.
        let shocks = taps.map(\.shockPeak).sorted()
        // With the mic confirming every tap by its click, it can go lower still.
        let floor = heard > 0 ? 0.012 : 0.018
        let shockThreshold = tap != nil
            ? min(0.035, max(floor, shocks[shocks.count / 10] * 0.6))
            : min(0.035, max(0.025, shocks[shocks.count / 2] * 0.5))

        // Rotation gate: comfortably above what calibration taps showed
        // (left taps on a table rock up to ~10 deg/s), far below lifting.
        // Per side, because one side can be rock-steady while the other rocks.
        func p90(_ label: CalibrationSample.Label) -> Double {
            let r = taps.filter { $0.label == label }.map(\.rotationBefore).sorted()
            return r[min(r.count - 1, Int(Double(r.count) * 0.9))]
        }

        return TapProfile(
            name: name, created: Date(), leftCount: left, rightCount: right, otherCount: others.count,
            trainingAccuracy: Double(sideOK) / Double(taps.count), tapAccuracy: tapAccuracy,
            side: side, sideUsesMic: usesMic, tap: tap,
            shockThreshold: shockThreshold,
            maxRotationBefore: min(20, max(4, max(p90(.left), p90(.right)) * 1.5))
        )
    }
}

/// Profiles on disk: ~/Library/Application Support/Tapper/profiles/<name>.json
public enum TapProfileStore {
    public static var directory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Tapper/profiles", isDirectory: true)
    }

    static func fileName(_ name: String) -> String {
        let safe = name.map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" || $0 == " " ? $0 : "-" }
        return String(safe).trimmingCharacters(in: .whitespaces) + ".json"
    }

    public static func url(for name: String) -> URL { directory.appendingPathComponent(fileName(name)) }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()

    public static func save(_ p: TapProfile, to url: URL? = nil) throws {
        let target = url ?? Self.url(for: p.name)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(p).write(to: target, options: .atomic)
    }

    public static func load(_ url: URL) throws -> TapProfile {
        try decoder.decode(TapProfile.self, from: Data(contentsOf: url))
    }

    /// A saved profile by name, or a path to a profile file.
    public static func load(named nameOrPath: String) throws -> TapProfile {
        let path = (nameOrPath as NSString).expandingTildeInPath
        if path.hasSuffix(".json") || path.contains("/") { return try load(URL(fileURLWithPath: path)) }
        return try load(url(for: nameOrPath))
    }

    public static func all() -> [TapProfile] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .compactMap { try? load($0) }
            .filter { $0.version == TapProfile.currentVersion }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public static func delete(named name: String) throws {
        try FileManager.default.removeItem(at: url(for: name))
    }
}
