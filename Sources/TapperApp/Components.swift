import AppKit
import SwiftUI
import UniformTypeIdentifiers
import TapperCore

// MARK: - Last tap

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
                    if f.test {
                        Label(f.action.isNone ? "Nothing assigned" : f.action.title, systemImage: f.action.symbol)
                            .foregroundStyle(f.action.isNone ? .secondary : .primary)
                        Text("Test · not run")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.15)))
                    } else if let p = f.problem {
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

// MARK: - The selected tap

/// What the selected tap does, with the one field it may still need
/// (an app, a web address, a Shortcut or a key combination).
struct SlotRow: View {
    @ObservedObject var model: AppModel
    let slot: GestureSlot
    @State private var flash = 0.0
    @State private var recording = false
    @State private var shortcuts: [String] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var action: TapAction { model.binding(slot) }
    /// An app's empty tap isn't "nothing": it does what it does in all apps.
    private var inherited: TapAction { model.editingApp == nil ? .none : model.action(slot, in: nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TapCountGlyph(count: slot.count, side: slot.side, size: 6)
                    .frame(width: 30, alignment: slot.side == .left ? .leading : .trailing)
                if action.isNone {
                    Text(inherited.isNone ? "Nothing yet: pick an action on the right." : "Same as All Apps: \(inherited.title)")
                        .foregroundStyle(.secondary)
                } else {
                    Label(action.title, systemImage: action.symbol)
                        .font(.system(size: 13, weight: .medium))
                }
                Spacer()
                if !action.isNone {
                    Button("Clear") { model.set(slot, .none) }
                        .help(model.editingApp == nil ? "This tap does nothing" : "Use the All Apps action again")
                }
                Button { model.test(slot) } label: { Label("Try", systemImage: "play.fill") }
                    .help("Run it now, without tapping")
                    .disabled(model.action(slot, in: model.editingApp).isNone)
            }
            detail.padding(.leading, 40)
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
        .onAppear(perform: finishSetup)
        .onChange(of: model.needsSetup) { finishSetup() }
        .task(id: action.kind) { if action.kind == "runShortcut" { shortcuts = await ActionRunner.shortcutNames() } }
    }

    @ViewBuilder private var detail: some View {
        switch action {
        case .openURL(let url):
            TextField("Web address", text: Binding(get: { url }, set: { model.set(slot, .openURL($0)) }),
                      prompt: Text("example.com"))
                .textFieldStyle(.roundedBorder)
        case .keyboard(let combo) where combo.name == nil:
            HStack {
                Text("Keys to press").foregroundStyle(.secondary)
                Spacer()
                ShortcutRecorder(combo: combo, recording: $recording) { model.set(slot, .keyboard($0)) }
            }
        case .openApp(let path):
            HStack {
                Text(path.isEmpty ? "No app chosen" : FileManager.default.displayName(atPath: path))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(path.isEmpty ? "Choose App…" : "Change…") { chooseApp() }
            }
        case .runShortcut(let name):
            Picker("Shortcut", selection: Binding(get: { name }, set: { model.set(slot, .runShortcut($0)) })) {
                if name.isEmpty { Text("Choose…").tag("") }
                if shortcuts.isEmpty, !name.isEmpty { Text(name).tag(name) }
                ForEach(shortcuts, id: \.self) { Text($0).tag($0) }
            }
        default:
            EmptyView()
        }
    }

    /// Right after an action that needs a detail is placed here, ask for it.
    private func finishSetup() {
        guard model.needsSetup == slot else { return }
        model.needsSetup = nil
        switch action {
        case .keyboard(let k) where k.display.isEmpty: recording = true
        case .openApp(let path) where path.isEmpty: DispatchQueue.main.async { chooseApp() }
        default: break
        }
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

// MARK: - Actions library

/// Every action in one list, grouped by kind, in the inspector beside the map
/// (like the action library in the Shortcuts app). Drag a row onto a tap, or
/// click it to give it to the selected tap, which also works from the keyboard.
struct ActionLibrary: View {
    @ObservedObject var model: AppModel
    @Binding var selection: GestureSlot
    @State private var query = ""

    struct Item: Identifiable {
        let title: String
        let symbol: String
        let action: TapAction
        /// Custom items match any action of their kind (any app, any keys).
        var custom = false
        var id: String { title }
    }

    private var groups: [(title: String, items: [Item])] {
        var out: [(String, [Item])] = []
        let own = AppSuggestions.actions(for: model.editingApp)
        if !own.isEmpty {
            let name = model.appShortcuts.first { $0.bundleID == model.editingApp }?.name ?? "This App"
            out.append((name, own.map { Item(title: $0.name, symbol: "command", action: .keyboard($0.combo)) }))
        }
        for group in BuiltInAction.Group.allCases {
            out.append((group.rawValue, BuiltInAction.allCases.filter { $0.group == group }
                .map { Item(title: $0.title, symbol: $0.symbol, action: .builtIn($0)) }))
        }
        out.append(("Custom", [
            Item(title: "Open App", symbol: "app.dashed", action: .openApp(path: ""), custom: true),
            Item(title: "Open Website", symbol: "safari", action: .openURL(""), custom: true),
            Item(title: "Run Shortcut", symbol: "square.2.layers.3d", action: .runShortcut(""), custom: true),
            Item(title: "Press Keys", symbol: "command", action: .keyboard(KeyCombo(keyCode: 0, modifiers: 0, display: "")), custom: true),
        ]))
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return out }
        return out.map { ($0.0, $0.1.filter { $0.title.localizedCaseInsensitiveContains(q) }) }.filter { !$0.1.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("Search Actions", text: $query, prompt: Text("Search"))
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 6)
            List {
                ForEach(groups, id: \.title) { group in
                    Section(group.title) {
                        ForEach(group.items) { item in
                            LibraryRow(item: item, current: isCurrent(item)) { model.assign(item.action, to: selection) }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .overlay {
                if groups.isEmpty { Text("No Actions Found").foregroundStyle(.secondary) }
            }
            Text("Drag an action onto a tap, or click it to use it for the selected tap.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
        }
    }

    private func isCurrent(_ item: Item) -> Bool {
        let now = model.binding(selection)
        guard item.custom else { return now == item.action }
        if case .keyboard(let k) = now, k.name != nil { return false }
        return now.kind == item.action.kind
    }
}

private struct LibraryRow: View {
    let item: ActionLibrary.Item
    let current: Bool
    let assign: () -> Void

    var body: some View {
        Button(action: assign) {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 18)
                Text(item.title).lineLimit(1)
                Spacer(minLength: 4)
                if current {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .draggable(item.action.dragPayload) {
            Label(item.title, systemImage: item.symbol)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor))
                .foregroundStyle(.white)
        }
        .help("Drag onto a tap, or click to use for the selected tap")
        .accessibilityAddTraits(current ? .isSelected : [])
    }
}

extension TapAction {
    /// Dragged between the actions panel and the map as JSON text.
    var dragPayload: String { (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "" }
    init?(dragPayload: String) {
        guard let a = try? JSONDecoder().decode(TapAction.self, from: Data(dragPayload.utf8)) else { return nil }
        self = a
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
