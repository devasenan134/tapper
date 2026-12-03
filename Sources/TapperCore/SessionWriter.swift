import Foundation

/// Writes one sensor session in the recorder's format (meta.json, accel.csv,
/// gyro.csv, lid.csv, events.csv; `t` in seconds from the start), so
/// `tapper-detect replay` / `train` can read it. Thread-safe.
public final class SessionWriter {
    public let dir: URL
    private let lock = NSLock()
    private let t0: Double
    private let label: String
    private let note: String
    private let started = Date()
    private var files: [String: (handle: FileHandle, buffer: Data)] = [:]
    private var counts: [String: Int] = [:]
    private var closed = false
    /// "exact" when key / click times come from the event tap; saved in meta.json.
    public var inputTiming = "exact"

    public init(dir: URL, label: String, note: String = "", t0: Double = Clock.now()) throws {
        self.dir = dir
        self.label = label
        self.note = note
        self.t0 = t0
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, header) in [("accel", "t,x,y,z"), ("gyro", "t,x,y,z"), ("lid", "t,angle"), ("events", "t,kind,detail"), ("mic_env", "t,peak,hf_peak")] {
            let url = dir.appendingPathComponent(name + ".csv")
            FileManager.default.createFile(atPath: url.path, contents: nil)
            files[name] = (try FileHandle(forWritingTo: url), Data((header + "\n").utf8))
        }
    }

    private func line(_ file: String, _ text: String) {
        lock.lock(); defer { lock.unlock() }
        guard !closed, var f = files[file] else { return }
        f.buffer.append(contentsOf: text.utf8)
        f.buffer.append(0x0A)
        if f.buffer.count > 1 << 16 { f.handle.write(f.buffer); f.buffer.removeAll(keepingCapacity: true) }
        files[file] = f
        counts[file, default: 0] += 1
    }

    public func imu(_ kind: IMUReader.Kind, _ t: Double, _ x: Double, _ y: Double, _ z: Double) {
        line(kind == .accel ? "accel" : "gyro", String(format: "%.6f,%.6f,%.6f,%.6f", t - t0, x, y, z))
    }
    public func mic(_ t: Double, _ peak: Double, _ hf: Double) {
        line("mic_env", String(format: "%.6f,%.6f,%.6f", t - t0, peak, hf))
    }
    public func lid(_ t: Double, _ angle: Double) { line("lid", String(format: "%.6f,%.0f", t - t0, angle)) }
    public func event(_ t: Double, _ kind: String, _ detail: String = "") {
        line("events", String(format: "%.6f,", t - t0) + kind + "," + detail.replacingOccurrences(of: ",", with: " "))
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true
        for (_, f) in files { f.handle.write(f.buffer); try? f.handle.close() }
        let meta: [String: Any] = [
            "id": dir.lastPathComponent, "label": label, "note": note,
            "started_at": ISO8601DateFormatter().string(from: started),
            "duration": Clock.now() - t0, "input_timing": inputTiming, "counts": counts,
            "units": ["accel": "g (gravity included)", "gyro": "degrees per second", "lid": "degrees",
                      "t": "seconds since the recording started"],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("meta.json"))
        }
    }
}
