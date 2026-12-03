import AppKit
import CoreGraphics
import Foundation

/// Exact times of keyboard and trackpad events, from a listen-only event tap.
/// It never sees which key was pressed (only that one was) and never changes
/// or blocks events.
///
/// Keyboard events need the Input Monitoring permission (System Settings →
/// Privacy & Security → Input Monitoring) for the app that runs this, e.g.
/// your terminal. Without it, `exact` is false and only mouse events (or
/// nothing) arrive; `LiveInput` then falls back to the coarse system counters.
public final class InputTap {
    /// (time, kind) where kind is one of: key, mod, click, rclick, scroll, move, drag,
    /// touch (a finger landing on the trackpad).
    public var onEvent: ((Double, String) -> Void)?
    public private(set) var running = false

    /// Marks key events Tapper posts itself (`eventSourceUserData`), so the
    /// typing filter doesn't mistake a shortcut it just ran for typing.
    public static let syntheticMarker: Int64 = 0x7A99_E7

    /// True when key presses are visible to this process.
    public static var hasKeyboardAccess: Bool { CGPreflightListenEventAccess() }

    /// Shows the system prompt (once) asking for Input Monitoring.
    @discardableResult
    public static func requestKeyboardAccess() -> Bool { CGRequestListenEventAccess() }

    private static let gestureType: UInt32 = 29
    /// Debugging: also report every gesture event as "gesture <phases>"
    /// (began / touching counts), not just fingers landing.
    nonisolated(unsafe) public static var reportAllGestures = false
    private var tap: CFMachPort?
    private var thread: Thread?

    public init() {}

    public func start() {
        guard !running else { return }
        let types: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .leftMouseUp,
                                    .rightMouseDown, .rightMouseUp, .scrollWheel, .mouseMoved, .leftMouseDragged]
        var mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
        // Trackpad touches arrive as gesture events (NSEvent type 29).
        mask |= CGEventMask(1) << CGEventMask(Self.gestureType)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly,
            eventsOfInterest: mask, callback: inputTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else { return }
        self.tap = tap
        running = true

        let thread = Thread {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetCurrent(), source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            CFRunLoopRun()
        }
        thread.name = "tapper.inputtap"
        thread.qualityOfService = .userInteractive
        thread.start()
        self.thread = thread
    }

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) {
        // Our own posted shortcuts are not the user typing.
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticMarker
            || event.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid()) { return }
        if type.rawValue == Self.gestureType {
            // Events taken from the tap carry no touch details (NSEvent
            // touches are empty), so any gesture event counts as fingers on
            // the trackpad: two-finger taps, scrolls, swipes, pinches.
            if Self.reportAllGestures {
                // Undocumented fields, for diagnosis: HID gesture type and phase.
                let f = { (k: UInt32) in event.getIntegerValueField(CGEventField(rawValue: k)!) }
                onEvent?(Clock.now(), "gesture hid=\(f(110)) phase=\(f(132)) series=\(f(117))")
            }
            onEvent?(Clock.now(), "touch")
            return
        }
        let name: String
        switch type {
        case .keyDown: name = "key"
        case .flagsChanged: name = "mod"
        case .leftMouseDown, .leftMouseUp: name = "click"
        case .rightMouseDown, .rightMouseUp: name = "rclick"
        case .scrollWheel:
            // Trackpad scrolls (continuous) mean fingers are on it.
            if event.getIntegerValueField(.scrollWheelEventIsContinuous) != 0 { onEvent?(Clock.now(), "touch") }
            name = "scroll"
        case .mouseMoved: name = "move"
        case .leftMouseDragged: name = "drag"
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return
        default: return
        }
        onEvent?(Clock.now(), name)
    }
}

private let inputTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    if let userInfo {
        Unmanaged<InputTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type, event)
    }
    return Unmanaged.passUnretained(event)
}
