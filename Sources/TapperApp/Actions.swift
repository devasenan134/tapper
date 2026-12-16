import AppKit
import ApplicationServices
import TapperCore

// What a tap gesture can do, and how each action is carried out.
//
// Most system actions are sent as the keyboard shortcut macOS already uses
// for them (⇧⌘4, ⌃⌘Q, media keys…). Posting key events needs the
// Accessibility permission; actions that don't need it are marked.

/// One of the six things you can tap: single / double / triple, left / right.
struct GestureSlot: Hashable, Codable, Identifiable {
    var side: TapSide
    var count: Int
    var id: String { "\(side.rawValue)-\(count)" }

    static let all: [GestureSlot] = [TapSide.left, .right].flatMap { s in (1...3).map { GestureSlot(side: s, count: $0) } }

    var countName: String { ["", "Single tap", "Double tap", "Triple tap"][count] }
    var sideName: String { side == .left ? "Left" : "Right" }
}

extension TapSide: Codable {}

/// A recorded keyboard shortcut.
struct KeyCombo: Hashable, Codable {
    var keyCode: UInt16
    var modifiers: UInt64 // CGEventFlags raw value (command/option/control/shift only)
    var display: String
    /// What it does, for ready-made app shortcuts ("Mute or Unmute"); nil for recorded ones.
    var name: String? = nil
}

enum BuiltInAction: String, CaseIterable, Codable, Identifiable {
    // Screenshots
    case screenshotToolbar, screenshotSelection, screenshotSelectionToClipboard, screenshotScreen
    // Media
    case playPause, nextTrack, previousTrack, volumeUp, volumeDown, mute
    // Windows & desktop
    case missionControl, appExpose, showDesktop, previousSpace, nextSpace, lastApp
    // System
    case spotlight, lockScreen, sleepDisplay

    var id: String { rawValue }

    enum Group: String, CaseIterable {
        case screenshots = "Screenshots", media = "Media", windows = "Windows & Desktop", system = "System"
    }

    var group: Group {
        switch self {
        case .screenshotToolbar, .screenshotSelection, .screenshotSelectionToClipboard, .screenshotScreen: return .screenshots
        case .playPause, .nextTrack, .previousTrack, .volumeUp, .volumeDown, .mute: return .media
        case .missionControl, .appExpose, .showDesktop, .previousSpace, .nextSpace, .lastApp: return .windows
        case .spotlight, .lockScreen, .sleepDisplay: return .system
        }
    }

    var title: String {
        switch self {
        case .screenshotToolbar: return "Screenshot Toolbar"
        case .screenshotSelection: return "Screenshot of Selection"
        case .screenshotSelectionToClipboard: return "Copy Selection as Image"
        case .screenshotScreen: return "Screenshot of Screen"
        case .playPause: return "Play / Pause"
        case .nextTrack: return "Next Track"
        case .previousTrack: return "Previous Track"
        case .volumeUp: return "Volume Up"
        case .volumeDown: return "Volume Down"
        case .mute: return "Mute"
        case .missionControl: return "Mission Control"
        case .appExpose: return "App Windows"
        case .showDesktop: return "Show Desktop"
        case .previousSpace: return "Previous Desktop"
        case .nextSpace: return "Next Desktop"
        case .lastApp: return "Switch to Last App"
        case .spotlight: return "Spotlight"
        case .lockScreen: return "Lock Screen"
        case .sleepDisplay: return "Turn Display Off"
        }
    }

    var symbol: String {
        switch self {
        case .screenshotToolbar: return "camera.viewfinder"
        case .screenshotSelection: return "rectangle.dashed"
        case .screenshotSelectionToClipboard: return "rectangle.dashed.badge.record"
        case .screenshotScreen: return "macwindow"
        case .playPause: return "playpause.fill"
        case .nextTrack: return "forward.fill"
        case .previousTrack: return "backward.fill"
        case .volumeUp: return "speaker.wave.3.fill"
        case .volumeDown: return "speaker.wave.1.fill"
        case .mute: return "speaker.slash.fill"
        case .missionControl: return "rectangle.3.group"
        case .appExpose: return "rectangle.stack"
        case .showDesktop: return "menubar.dock.rectangle"
        case .previousSpace: return "arrow.left.square"
        case .nextSpace: return "arrow.right.square"
        case .lastApp: return "arrow.left.arrow.right.square"
        case .spotlight: return "magnifyingglass"
        case .lockScreen: return "lock.fill"
        case .sleepDisplay: return "moon.fill"
        }
    }

    /// Opening Mission Control and turning the display off don't post keys.
    var needsAccessibility: Bool {
        switch self {
        case .missionControl, .appExpose, .showDesktop, .sleepDisplay: return false
        default: return true
        }
    }
}

enum TapAction: Hashable, Codable {
    case none
    case builtIn(BuiltInAction)
    case openApp(path: String)
    case openURL(String)
    case runShortcut(String)
    case keyboard(KeyCombo)

    var title: String {
        switch self {
        case .none: return "Nothing"
        case .builtIn(let a): return a.title
        case .openApp(let path) where path.isEmpty: return "Open App"
        case .openApp(let path): return "Open \(FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: ""))"
        case .openURL(let url): return url.isEmpty ? "Open Website" : "Open \(URL(string: url)?.host() ?? url)"
        case .runShortcut(let name): return name.isEmpty ? "Run Shortcut" : "Run “\(name)”"
        case .keyboard(let k): return k.name ?? (k.display.isEmpty ? "Keyboard Shortcut" : "Press \(k.display)")
        }
    }

    var symbol: String {
        switch self {
        case .none: return "circle.dashed"
        case .builtIn(let a): return a.symbol
        case .openApp: return "app.dashed"
        case .openURL: return "safari"
        case .runShortcut: return "square.2.layers.3d"
        case .keyboard: return "command"
        }
    }

    var isNone: Bool { self == .none }

    /// Placed but never finished (no app, address, Shortcut or keys chosen): runs like an empty tap.
    var isIncomplete: Bool {
        switch self {
        case .openApp(let p): return p.isEmpty
        case .openURL(let u): return u.trimmingCharacters(in: .whitespaces).isEmpty
        case .runShortcut(let n): return n.isEmpty
        case .keyboard(let k): return k.display.isEmpty
        default: return false
        }
    }

    var needsAccessibility: Bool {
        switch self {
        case .builtIn(let a): return a.needsAccessibility
        case .keyboard: return true
        default: return false
        }
    }

    /// Same kind of action (ignoring its settings), for the picker.
    var kind: String {
        switch self {
        case .none: return "none"
        case .builtIn(let a): return a.rawValue
        case .openApp: return "openApp"
        case .openURL: return "openURL"
        case .runShortcut: return "runShortcut"
        case .keyboard: return "keyboard"
        }
    }
}

// MARK: - Doing it

@MainActor
enum ActionRunner {
    /// Carries out an action. Returns a problem to show, or nil.
    @discardableResult
    static func run(_ action: TapAction) -> String? {
        if action.needsAccessibility, !AXIsProcessTrusted() {
            return "Tapper needs Accessibility permission to press keys for you."
        }
        switch action {
        case .none:
            return nil
        case .builtIn(let a):
            return run(a)
        case .openApp(let path):
            guard !path.isEmpty else { return "Choose an app to open." }
            let url = URL(fileURLWithPath: path)
            guard FileManager.default.fileExists(atPath: path) else { return "\(url.lastPathComponent) wasn't found." }
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        case .openURL(let s):
            let text = s.contains("://") ? s : "https://" + s
            guard let url = URL(string: text) else { return "That web address doesn't look right." }
            NSWorkspace.shared.open(url)
        case .runShortcut(let name):
            guard !name.isEmpty else { return "Choose a shortcut to run." }
            launch("/usr/bin/shortcuts", ["run", name])
        case .keyboard(let k):
            // A combo left blank (recording cancelled) would press key code 0, the A key.
            guard !k.display.isEmpty else { return "Record a keyboard shortcut first." }
            press(CGKeyCode(k.keyCode), CGEventFlags(rawValue: k.modifiers))
        }
        return nil
    }

    private static func run(_ a: BuiltInAction) -> String? {
        let cmd = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift, ctrl = CGEventFlags.maskControl
        switch a {
        case .screenshotToolbar: press(23, [cmd, shift])              // ⇧⌘5
        case .screenshotSelection: press(21, [cmd, shift])            // ⇧⌘4
        case .screenshotSelectionToClipboard: press(21, [cmd, shift, ctrl]) // ⌃⇧⌘4
        case .screenshotScreen: press(20, [cmd, shift])               // ⇧⌘3
        case .playPause: mediaKey(16)
        case .nextTrack: mediaKey(17)
        case .previousTrack: mediaKey(18)
        case .volumeUp: mediaKey(0)
        case .volumeDown: mediaKey(1)
        case .mute: mediaKey(7)
        case .missionControl: return openMissionControl(nil)
        case .appExpose: return openMissionControl("2")
        case .showDesktop: return openMissionControl("1")
        case .previousSpace: press(123, [ctrl, .maskSecondaryFn, .maskNumericPad]) // ⌃←
        case .nextSpace: press(124, [ctrl, .maskSecondaryFn, .maskNumericPad])     // ⌃→
        case .lastApp: press(48, [cmd])                               // ⌘⇥
        case .spotlight: press(49, [cmd])                             // ⌘Space
        case .lockScreen: press(12, [cmd, ctrl])                      // ⌃⌘Q
        case .sleepDisplay: launch("/usr/bin/pmset", ["displaysleepnow"])
        }
        return nil
    }

    private static func openMissionControl(_ arg: String?) -> String? {
        let url = URL(fileURLWithPath: "/System/Applications/Mission Control.app")
        guard FileManager.default.fileExists(atPath: url.path) else { return "Mission Control wasn't found." }
        let config = NSWorkspace.OpenConfiguration()
        if let arg { config.arguments = [arg] }
        NSWorkspace.shared.openApplication(at: url, configuration: config)
        return nil
    }

    private static func launch(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
    }

    /// Modifier keys as their own key presses, so shortcuts that look at the
    /// physical modifier state (like ⌘⇥) work too.
    private static let modifierKeys: [(CGEventFlags, CGKeyCode)] = [
        (.maskCommand, 55), (.maskShift, 56), (.maskAlternate, 58), (.maskControl, 59),
    ]

    static func press(_ key: CGKeyCode, _ flags: CGEventFlags) {
        LiveInput.beginSyntheticInput()
        defer { LiveInput.endSyntheticInput() }
        let src = CGEventSource(stateID: .hidSystemState)
        // Tagged so Tapper's typing filter ignores its own key presses.
        src?.userData = InputTap.syntheticMarker
        let mods = modifierKeys.filter { flags.contains($0.0) }
        var held: CGEventFlags = []
        for (f, code) in mods {
            held.insert(f)
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
            e?.flags = held
            e?.post(tap: .cghidEventTap)
        }
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: down)
            e?.flags = flags
            e?.post(tap: .cghidEventTap)
        }
        for (f, code) in mods.reversed() {
            held.remove(f)
            let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
            e?.flags = held
            e?.post(tap: .cghidEventTap)
        }
    }

    /// Media / volume keys (NX_KEYTYPE_*), sent as the system-defined events the keyboard sends.
    static func mediaKey(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xA00 : 0xB00)
            let data1 = (key << 16) | ((down ? 0xA : 0xB) << 8)
            let e = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)
            e?.cgEvent?.post(tap: .cghidEventTap)
        }
    }

    /// Names from the Shortcuts app.
    nonisolated static func shortcutNames() async -> [String] {
        await withCheckedContinuation { cont in
            DispatchQueue.global().async {
                let p = Process(), pipe = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
                p.arguments = ["list"]
                p.standardOutput = pipe
                p.standardError = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: []); return }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                p.waitUntilExit()
                let names = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).filter { !$0.isEmpty }
                cont.resume(returning: names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending })
            }
        }
    }
}
