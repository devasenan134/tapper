import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TapperCore

// MARK: - Live palm-rest sketch

/// Top-down sketch of the laptop's lower half. The palm rest you tap lights
/// up and ripples on the frame the tap is recognised, before it's grouped
/// into a gesture, so the feedback is immediate.
struct LivePalmRest: View {
    @ObservedObject var model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var ripple: CGFloat = 2.2 // fully faded out
    @State private var glow: [TapSide: Double] = [.left: 0, .right: 0]

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let pad = 12.0
            let keyboard = CGRect(x: pad * 2, y: pad, width: w - pad * 4, height: h * 0.42)
            let trackpad = CGRect(x: w * 0.33, y: h * 0.53, width: w * 0.34, height: h * 0.39)
            let palm: [TapSide: CGRect] = [
                .left: CGRect(x: pad, y: trackpad.minY, width: trackpad.minX - pad * 2, height: trackpad.height),
                .right: CGRect(x: trackpad.maxX + pad, y: trackpad.minY, width: w - trackpad.maxX - pad * 2, height: trackpad.height),
            ]
            let at = palm[model.tapSide]!

            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.primary.opacity(0.04))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.primary.opacity(0.09)))
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .frame(width: keyboard.width, height: keyboard.height)
                    .offset(x: keyboard.minX, y: keyboard.minY)
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.12))
                    .frame(width: trackpad.width, height: trackpad.height)
                    .offset(x: trackpad.minX, y: trackpad.minY)
                ForEach([TapSide.left, .right], id: \.self) { side in
                    let r = palm[side]!
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.accentColor.opacity(0.05 + glow[side]! * 0.30))
                        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.18 + glow[side]! * 0.5), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
                        .frame(width: r.width, height: r.height)
                        .offset(x: r.minX, y: r.minY)
                }
                if !reduceMotion {
                    Circle()
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .frame(width: 40, height: 40)
                        .scaleEffect(ripple)
                        .opacity(Double(max(0, 2.2 - ripple)) / 1.2)
                        .offset(x: at.midX - 20, y: at.midY - 20)
                        .allowsHitTesting(false)
                }
            }
        }
        .accessibilityHidden(true)
        .onChange(of: model.tapPulse) {
            let side = model.tapSide
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { glow[side] = 1; if !reduceMotion { ripple = 0.6 } }
            if !reduceMotion { withAnimation(.easeOut(duration: 0.5)) { ripple = 2.2 } }
            withAnimation(reduceMotion ? .easeOut(duration: 0.4) : .spring(response: 0.5, dampingFraction: 1)) { glow[side] = 0 }
        }
    }
}

/// "Double tap · Left — Screenshot Toolbar", or a hint before the first tap.
struct LastTapCaption: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Group {
            if let f = model.lastFired {
                HStack(spacing: 6) {
                    TapCountGlyph(count: f.slot.count, side: f.slot.side)
                    Text("\(f.slot.countName) · \(f.slot.sideName)").foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.tertiary)
                    if let p = f.problem {
                        Text(p).foregroundStyle(.orange)
                    } else {
                        Label(f.action.isNone ? "Nothing assigned" : f.action.title, systemImage: f.action.symbol)
                            .foregroundStyle(f.action.isNone ? .secondary : .primary)
                    }
                }
                .id(f.date)
                .transition(.opacity)
            } else {
                Text(model.enabled ? "Tap beside the trackpad to try it." : "Tapper is paused.")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12))
        .lineLimit(1)
        .animation(.easeOut(duration: 0.15), value: model.lastFired)
    }
}

// MARK: - One shortcut slot

struct SlotRow: View {
    @ObservedObject var model: AppModel
    let slot: GestureSlot
    @State private var flash = 0.0
    @State private var recording = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var action: TapAction { model.binding(slot) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TapCountGlyph(count: slot.count, side: slot.side, size: 6)
                    .frame(width: 30, alignment: slot.side == .left ? .leading : .trailing)
                Text(slot.countName)
                Spacer()
                ActionMenu(model: model, slot: slot, recording: $recording)
                Button { model.test(slot) } label: {
                    Image(systemName: "play.fill").font(.system(size: 10))
                }
                .buttonStyle(.borderless)
                .help("Try it now")
                .disabled(action.isNone)
                .opacity(action.isNone ? 0.35 : 1)
            }
            switch action {
            case .openURL(let url):
                TextField("Web address", text: Binding(
                    get: { url },
                    set: { model.set(slot, .openURL($0)) }), prompt: Text("example.com"))
                    .textFieldStyle(.roundedBorder)
                    .padding(.leading, 40)
            case .keyboard(let combo):
                HStack {
                    Text("Shortcut").foregroundStyle(.secondary)
                    Spacer()
                    ShortcutRecorder(combo: combo, recording: $recording) { model.set(slot, .keyboard($0)) }
                }
                .padding(.leading, 40)
            default:
                EmptyView()
            }
        }
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(flash * 0.16))
                .padding(.horizontal, -8)
                .padding(.vertical, -4)
        )
        .onChange(of: model.lastFired) {
            guard let f = model.lastFired, f.slot == slot, Date().timeIntervalSince(f.date) < 0.5 else { return }
            flash = 1
            withAnimation(reduceMotion ? .easeOut(duration: 0.5) : .spring(response: 0.6, dampingFraction: 1)) { flash = 0 }
        }
    }
}

/// Pick what a slot does.
struct ActionMenu: View {
    @ObservedObject var model: AppModel
    let slot: GestureSlot
    @Binding var recording: Bool
    @State private var shortcuts: [String] = []

    private var action: TapAction { model.binding(slot) }

    var body: some View {
        Menu {
            Button { model.set(slot, .none) } label: { Label("Nothing", systemImage: "circle.dashed") }
            ForEach(BuiltInAction.Group.allCases, id: \.self) { group in
                Section(group.rawValue) {
                    ForEach(BuiltInAction.allCases.filter { $0.group == group }) { a in
                        Button { model.set(slot, .builtIn(a)) } label: { Label(a.title, systemImage: a.symbol) }
                    }
                }
            }
            Section("Custom") {
                Button { chooseApp() } label: { Label("Open App…", systemImage: "app.dashed") }
                Button { model.set(slot, .openURL("")) } label: { Label("Open Website…", systemImage: "safari") }
                Menu {
                    if shortcuts.isEmpty {
                        Text("No shortcuts in the Shortcuts app")
                    }
                    ForEach(shortcuts, id: \.self) { name in
                        Button(name) { model.set(slot, .runShortcut(name)) }
                    }
                } label: { Label("Run Shortcut", systemImage: "square.2.layers.3d") }
                Button {
                    model.set(slot, .keyboard(KeyCombo(keyCode: 0, modifiers: 0, display: "")))
                    recording = true
                } label: { Label("Keyboard Shortcut…", systemImage: "command") }
            }
        } label: {
            Label(action.title, systemImage: action.symbol)
                .foregroundStyle(action.isNone ? .secondary : .primary)
        }
        .fixedSize()
        .task { shortcuts = await ActionRunner.shortcutNames() }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the app a \(slot.countName.lowercased()) on the \(slot.sideName.lowercased()) should open."
        if panel.runModal() == .OK, let url = panel.url {
            model.set(slot, .openApp(path: url.path))
        }
    }
}

// MARK: - Recording a keyboard shortcut

struct ShortcutRecorder: View {
    let combo: KeyCombo
    @Binding var recording: Bool
    let onRecord: (KeyCombo) -> Void
    @State private var monitor: Any?

    var body: some View {
        Button {
            recording.toggle()
        } label: {
            Text(recording ? "Type a shortcut…" : (combo.display.isEmpty ? "Record Shortcut" : combo.display))
                .font(.system(size: 12, weight: combo.display.isEmpty || recording ? .regular : .medium).monospaced())
                .frame(minWidth: 120)
        }
        .buttonStyle(.bordered)
        .tint(recording ? .accentColor : nil)
        .onChange(of: recording) { updateMonitor() }
        .onAppear { updateMonitor() }
        .onDisappear { stop() }
    }

    private func updateMonitor() {
        stop()
        guard recording else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            if e.keyCode == 53 { recording = false; return nil } // Esc cancels
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            let isFunctionKey = Self.functionKeys[e.keyCode] != nil
            guard !mods.isEmpty || isFunctionKey else { NSSound.beep(); return nil }
            onRecord(KeyCombo(keyCode: e.keyCode, modifiers: Self.cgFlags(mods), display: Self.display(e, mods)))
            recording = false
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    static func cgFlags(_ m: NSEvent.ModifierFlags) -> UInt64 {
        var f: CGEventFlags = []
        if m.contains(.command) { f.insert(.maskCommand) }
        if m.contains(.option) { f.insert(.maskAlternate) }
        if m.contains(.control) { f.insert(.maskControl) }
        if m.contains(.shift) { f.insert(.maskShift) }
        return f.rawValue
    }

    static let functionKeys: [UInt16: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
        98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
    ]
    static let namedKeys: [UInt16: String] = [
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
        115: "↖", 119: "↘", 116: "⇞", 121: "⇟",
    ]

    static func display(_ e: NSEvent, _ m: NSEvent.ModifierFlags) -> String {
        var s = ""
        if m.contains(.control) { s += "⌃" }
        if m.contains(.option) { s += "⌥" }
        if m.contains(.shift) { s += "⇧" }
        if m.contains(.command) { s += "⌘" }
        if let k = functionKeys[e.keyCode] ?? namedKeys[e.keyCode] { return s + k }
        return s + (e.charactersIgnoringModifiers ?? "?").uppercased()
    }
}
