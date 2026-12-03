import Foundation
import TapperCore

/// Optional diagnostics: every tap candidate (with why it was rejected) and
/// every keyboard / trackpad event, written to ~/Library/Logs/Tapper/debug.log.
///
///     defaults write app.tapper.Tapper debugLog -bool true    (then reopen Tapper)
///     defaults delete app.tapper.Tapper debugLog
final class DebugLog: @unchecked Sendable {
    private let handle: FileHandle
    private let queue = DispatchQueue(label: "tapper.debuglog")

    static func makeIfEnabled(engine: LiveTapEngine) -> DebugLog? {
        guard UserDefaults.standard.bool(forKey: "debugLog") else { return nil }
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Tapper")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("debug.log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        guard let h = try? FileHandle(forWritingTo: url) else { return nil }
        InputTap.reportAllGestures = true
        let log = DebugLog(handle: h)
        log.line("started \(Date())")
        // After the engine has started its listeners.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak engine] in
            guard let engine else { return }
            log.line("exact input timing: \(engine.input.exact) · input monitoring: \(InputTap.hasKeyboardAccess) · mic: \(engine.mic.state)")
        }
        return log
    }

    private init(handle: FileHandle) { self.handle = handle }

    func line(_ s: String) {
        queue.async { self.handle.write(Data((s + "\n").utf8)) }
    }

    func event(_ e: TapEvent) {
        let what: String
        switch e.outcome {
        case .tap(let s): what = "TAP \(s.rawValue)"
        case .rejected(let why): what = "skip (\(why))"
        }
        let f = e.features
        line(String(format: "%.3f candidate %@ shock %.3f mic %.1f× P(right) %@ P(tap) %@",
                    e.time, what, f.shockPeak, f.micSNR,
                    e.probabilityRight.map { String(format: "%.0f%%", $0 * 100) } ?? "-",
                    e.probabilityTap.map { String(format: "%.0f%%", $0 * 100) } ?? "-"))
    }
}
