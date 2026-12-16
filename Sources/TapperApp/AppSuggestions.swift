import AppKit
import Carbon
import TapperCore

/// Ready-made shortcuts for well-known apps, in plain words, so nobody has to
/// know or record a key combination. Adding one of these apps fills its taps
/// with the ones that have a slot.
struct AppSuggestion {
    let name: String
    let combo: KeyCombo
    /// Where it goes when the app is added; nil means it is only offered in the menu.
    let slot: GestureSlot?
}

enum AppSuggestions {
    private static let cmd = CGEventFlags.maskCommand, shift = CGEventFlags.maskShift
    private static let ctrl = CGEventFlags.maskControl, opt = CGEventFlags.maskAlternate

    private static func s(_ name: String, _ key: UInt16, _ flags: CGEventFlags, _ display: String,
                          _ side: TapSide? = nil, _ count: Int = 1) -> AppSuggestion {
        AppSuggestion(name: name, combo: KeyCombo(keyCode: key, modifiers: flags.rawValue, display: display, name: name),
                      slot: side.map { GestureSlot(side: $0, count: count) })
    }

    // Key codes: A 0, S 1, B 11, T 17, O 31, ] 30, [ 33, P 35, L 37, K 40, M 46, Tab 48, Space 49, ` 50, ← 123, → 124.
    private static let browser = [
        s("Next Tab", 48, ctrl, "⌃⇥", .right),
        s("Previous Tab", 48, [ctrl, shift], "⌃⇧⇥", .left),
        s("Forward", 30, cmd, "⌘]", .right, 2),
        s("Back", 33, cmd, "⌘[", .left, 2),
        s("Reopen Closed Tab", 17, [shift, cmd], "⇧⌘T", .right, 3),
        s("Close Tab", 13, cmd, "⌘W", .left, 3),
        s("New Tab", 17, cmd, "⌘T"),
        s("Reload Page", 15, cmd, "⌘R"),
    ]
    private static let player = [
        s("Play or Pause", 49, [], "Space", .right),
        s("Next Song", 124, cmd, "⌘→", .right, 2),
        s("Previous Song", 123, cmd, "⌘←", .left, 2),
    ]
    private static let slides = [
        s("Next Slide", 124, [], "→", .right),
        s("Previous Slide", 123, [], "←", .left),
    ]

    private static let catalog: [(ids: [String], actions: [AppSuggestion])] = [
        (["us.zoom.xos"], [
            s("Mute or Unmute", 0, [shift, cmd], "⇧⌘A", .right),
            s("Start or Stop Video", 9, [shift, cmd], "⇧⌘V", .right, 2),
            s("Raise or Lower Hand", 16, opt, "⌥Y", .left),
            // Menu only: a false tap must never share the screen.
            s("Share Screen", 1, [shift, cmd], "⇧⌘S"),
        ]),
        (["com.microsoft.teams2", "com.microsoft.teams"], [
            s("Mute or Unmute", 46, [shift, cmd], "⇧⌘M", .right),
            s("Camera On or Off", 31, [shift, cmd], "⇧⌘O", .right, 2),
            s("Raise or Lower Hand", 40, [shift, cmd], "⇧⌘K", .left),
        ]),
        (["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox", "com.microsoft.edgemac", "com.brave.Browser"], browser),
        (["com.spotify.client", "com.apple.Music"], player),
        (["com.apple.iWork.Keynote", "com.microsoft.Powerpoint"], slides),
        (["com.tinyspeck.slackmacgap"], [
            s("Jump to a Conversation", 40, cmd, "⌘K", .right),
            s("Back", 33, cmd, "⌘[", .left),
            s("Forward", 30, cmd, "⌘]", .right, 2),
            s("All Unreads", 0, [shift, cmd], "⇧⌘A", .left, 2),
        ]),
        (["com.microsoft.VSCode"], [
            s("Command Palette", 35, [shift, cmd], "⇧⌘P", .right),
            s("Show or Hide Sidebar", 11, cmd, "⌘B", .left),
            s("Show or Hide Terminal", 50, ctrl, "⌃`", .right, 2),
            s("Open File by Name", 35, cmd, "⌘P", .left, 2),
        ]),
        (["com.apple.finder"], [
            s("Back", 33, cmd, "⌘[", .left),
            s("Forward", 30, cmd, "⌘]", .right),
            s("Open Downloads", 37, [opt, cmd], "⌥⌘L", .right, 2),
            s("New Tab", 17, cmd, "⌘T", .left, 2),
        ]),
    ]

    /// The app's ready-made shortcuts that type what they say on this keyboard layout.
    static func actions(for bundleID: String?) -> [AppSuggestion] {
        guard let bundleID else { return [] }
        return (catalog.first { $0.ids.contains(bundleID) }?.actions ?? []).filter { typesItsLabel($0.combo) }
    }

    /// Key codes are positions on a US keyboard. On another layout the same key can type
    /// something else (key 0 is Q on AZERTY, which would make ⇧⌘A log out), so those are hidden.
    static func typesItsLabel(_ combo: KeyCombo) -> Bool {
        let label = combo.display.filter { !"⌃⌥⇧⌘".contains($0) }.lowercased()
        guard label.count == 1 else { return true } // Space, ⇥, arrows: same key everywhere
        return typedCharacter(combo.keyCode) == label
    }

    private static func typedCharacter(_ keyCode: UInt16) -> String? {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let ptr = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(ptr).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(data) else { return nil }
        let layout = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        var dead: UInt32 = 0, length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = UCKeyTranslate(layout, keyCode, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()),
                                    OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, chars.count, &length, &chars)
        return status == noErr ? String(utf16CodeUnits: chars, count: length).lowercased() : nil
    }

    /// Known apps installed on this Mac, for the Add App menu.
    static func installed() -> [URL] {
        catalog.flatMap(\.ids).compactMap { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    }
}
