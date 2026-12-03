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

/// A row of starter-set capsules. The one matching the current bindings is
/// highlighted; applying one can be undone.
struct StarterSetsBar: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                ForEach(StarterSet.all) { set in
                    let on = model.bindings.filter { !$0.value.isNone } == set.bindings
                    Button { model.apply(set) } label: {
                        Label(set.title, systemImage: set.symbol)
                            .font(.system(size: 12, weight: on ? .semibold : .medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .background(Capsule().fill(on ? Color.accentColor : Color.primary.opacity(0.06)))
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(on ? 0 : 0.1)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Fill all six taps with the \(set.title) set")
                    .accessibilityAddTraits(on ? .isSelected : [])
                }
            }
            Group {
                if model.bindingsBeforeStarter != nil {
                    HStack(spacing: 6) {
                        Text("All six taps filled. Change any of them below.")
                        Button("Undo") { model.undoStarter() }.buttonStyle(.link)
                    }
                } else {
                    Text("Start from a set, then change any tap you like.")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
        }
        .animation(.easeOut(duration: 0.15), value: model.bindingsBeforeStarter != nil)
    }
}
