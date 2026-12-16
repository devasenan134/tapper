import SwiftUI
import TapperCore

/// A ready-made set of six shortcuts, so a new user doesn't start from an
/// empty page. The most frequent action of each set goes on single taps,
/// which run instantly.
struct StarterSet: Identifiable, Equatable {
    let id: String
    let title: String
    let symbol: String
    let bindings: [GestureSlot: TapAction]

    private static func slots(_ l: [TapAction], _ r: [TapAction]) -> [GestureSlot: TapAction] {
        var out: [GestureSlot: TapAction] = [:]
        for (i, a) in l.enumerated() where !a.isNone { out[GestureSlot(side: .left, count: i + 1)] = a }
        for (i, a) in r.enumerated() where !a.isNone { out[GestureSlot(side: .right, count: i + 1)] = a }
        return out
    }

    static let all: [StarterSet] = [
        StarterSet(id: "everyday", title: "Everyday", symbol: "sparkles", bindings: slots(
            [.builtIn(.screenshotToolbar), .builtIn(.lastApp), .builtIn(.spotlight)],
            [.builtIn(.nextSpace), .builtIn(.previousSpace), .builtIn(.missionControl)])),
        StarterSet(id: "windows", title: "Windows", symbol: "macwindow.on.rectangle", bindings: slots(
            [.builtIn(.lastApp), .builtIn(.appExpose), .builtIn(.showDesktop)],
            [.builtIn(.nextSpace), .builtIn(.previousSpace), .builtIn(.missionControl)])),
        StarterSet(id: "media", title: "Media", symbol: "music.note", bindings: slots(
            [.builtIn(.volumeDown), .builtIn(.previousTrack), .builtIn(.mute)],
            [.builtIn(.volumeUp), .builtIn(.playPause), .builtIn(.nextTrack)])),
        StarterSet(id: "slides", title: "Slides", symbol: "play.rectangle", bindings: slots(
            [.keyboard(KeyCombo(keyCode: 123, modifiers: 0, display: "←")), .none, .builtIn(.sleepDisplay)],
            [.keyboard(KeyCombo(keyCode: 124, modifiers: 0, display: "→")), .none, .none])),
    ]
}
