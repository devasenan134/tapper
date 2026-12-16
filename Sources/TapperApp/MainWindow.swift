import AppKit
import SwiftUI
import TapperCore

/// Which page the main window shows.
@MainActor
final class Navigation: ObservableObject {
    enum Page: String, CaseIterable, Identifiable {
        case taps, surfaces, general
        var id: String { rawValue }
        var title: String {
            switch self {
            case .taps: return "Taps"
            case .surfaces: return "Surfaces"
            case .general: return "General"
            }
        }
        var symbol: String {
            switch self {
            case .taps: return "hand.tap"
            case .surfaces: return "square.stack.3d.up"
            case .general: return "gearshape"
            }
        }
    }
    @Published var page: Page? = .taps
}

/// The main window. Closing it leaves Tapper in the menu bar.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    var onClose: () -> Void = {}

    init(model: AppModel, nav: Navigation) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Tapper"
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.contentMinSize = NSSize(width: 640, height: 480)
        window.contentViewController = NSHostingController(rootView: MainView(model: model, nav: nav))
        window.setContentSize(NSSize(width: 760, height: 600))
        window.delegate = self
        if !window.setFrameUsingName("TapperMain") { window.center() }
        window.setFrameAutosaveName("TapperMain")
    }

    var isVisible: Bool { window.isVisible }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}

struct MainView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var nav: Navigation

    var body: some View {
        NavigationSplitView {
            List(Navigation.Page.allCases, selection: $nav.page) { page in
                Label(page.title, systemImage: page.symbol).tag(page)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 240)
        } detail: {
            switch nav.page ?? .taps {
            case .taps: TapsPage(model: model, nav: nav)
            case .surfaces: SurfacesPage(model: model)
            case .general: GeneralPage(model: model)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.refreshPermissions()
        }
        .sheet(isPresented: $model.showOnboarding) {
            OnboardingView(model: model)
                .interactiveDismissDisabled()
        }
        .background(UpdateSheetHost(updater: model.updater, blocked: model.showOnboarding))
    }
}

/// Presents the update sheet over the main window (not during onboarding).
private struct UpdateSheetHost: View {
    @ObservedObject var updater: Updater
    let blocked: Bool

    var body: some View {
        Color.clear
            .sheet(isPresented: Binding(get: { updater.showSheet && !blocked },
                                        set: { if !$0 { updater.showSheet = false; updater.justUpdated = nil } })) {
                UpdateSheet(updater: updater)
            }
    }
}

// MARK: - Taps

struct TapsPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var nav: Navigation
    @State private var showTips = false
    @State private var selection = GestureSlot(side: .right, count: 1)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section {
                VStack(spacing: 14) {
                    AppScopeBar(model: model)
                        .frame(maxWidth: 560)
                    if model.editingApp == nil { StarterSetsBar(model: model) }
                    PalmRestMap(model: model, selection: $selection)
                        .frame(maxWidth: 560)
                    HStack(spacing: 10) {
                        LastTapCaption(model: model)
                        Spacer(minLength: 8)
                        Button("How to Tap…") { showTips = true }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                    }
                    .frame(maxWidth: 560)
                    VStack(alignment: .leading, spacing: 14) {
                        Toggle(isOn: $model.testMode) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Test Taps").font(.system(size: 12, weight: .medium))
                                Text(model.testMode
                                     ? "Tap away: each gesture lights up its shortcut, but nothing runs."
                                     : "Check single, double and triple taps without running anything.")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        RhythmPractice(model: model, active: model.testMode)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(model.testMode ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.03)))
                    .frame(maxWidth: 560)
                    .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 1), value: model.testMode)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }

            if model.sensorProblem != nil || needsCalibration || needsAccessibility {
                Section {
                    if let problem = model.sensorProblem {
                        Notice(symbol: "exclamationmark.triangle.fill", tint: .orange, title: "Motion sensor unavailable", detail: problem)
                    }
                    if needsCalibration {
                        Notice(symbol: "scope", tint: .accentColor, title: "Calibrate for this surface",
                               detail: "Takes about two minutes. Taps feel different on a desk, a bed or your lap, and calibration also teaches Tapper what to ignore.") {
                            Button("Calibrate…") { model.calibrateNew() }
                        }
                    }
                    if needsAccessibility {
                        Notice(symbol: "lock.shield", tint: .orange, title: "Allow Accessibility",
                               detail: "Some of your shortcuts press keys for you, which macOS only allows with Accessibility permission.") {
                            Button("Allow…") { model.requestAccessibility() }
                        }
                    }
                }
            }

            Section {
                SlotRow(model: model, slot: selection)
                    .id(selection)
            } header: {
                Text("\(selection.countName) · \(selection.side == .left ? "Left of the Trackpad" : "Right of the Trackpad")")
            } footer: {
                Text(footer)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Taps")
        .sheet(isPresented: $showTips) { TappingTipsView(model: model) }
        .onDisappear { model.testMode = false }
        .onChange(of: model.lastFired) {
            // Follow the gesture the user just made, so its settings are at hand.
            if let f = model.lastFired, Date().timeIntervalSince(f.date) < 0.5 { selection = f.slot }
        }
    }

    private var footer: String {
        let wait = "A side with only a single tap assigned reacts instantly; adding a double or triple tap makes single taps there wait a third of a second."
        guard let app = model.appShortcuts.first(where: { $0.bundleID == model.editingApp }) else { return wait }
        return "Used only while \(app.name) is in front. An empty slot does what it does in All Apps. " + wait
    }

    private var needsCalibration: Bool { model.activeProfile == nil && model.sensorProblem == nil }
    private var needsAccessibility: Bool { model.anyBindingNeedsAccessibility && !model.hasAccessibility }
}

/// Whose taps the page shows: All Apps, or one app's own. Apps sit in a row
/// of chips so the idea is visible at a glance; Add App suggests apps Tapper
/// knows and apps that are open, before falling back to a file dialog.
struct AppScopeBar: View {
    @ObservedObject var model: AppModel
    @State private var confirmRemove: AppShortcuts?
    /// Kept current as apps are added, launched and quit.
    @State private var suggested: [URL] = []
    @State private var running: [URL] = []

    private var current: AppShortcuts? { model.appShortcuts.first { $0.bundleID == model.editingApp } }

    var body: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    chip(title: "All Apps", selected: model.editingApp == nil) {
                        Image(systemName: "square.grid.2x2").font(.system(size: 11))
                    } action: { model.editingApp = nil }
                    ForEach(model.appShortcuts) { app in
                        chip(title: app.name, selected: model.editingApp == app.bundleID) {
                            Image(nsImage: Self.icon(app.path))
                        } action: { model.editingApp = app.bundleID }
                        .contextMenu { Button("Remove \(app.name)…") { confirmRemove = app } }
                    }
                    addMenu
                }
                .padding(.vertical, 1)
            }
            .scrollClipDisabled()
            HStack(spacing: 6) {
                if let current {
                    Text("These taps work only in \(current.name). Grey ones do what they do in all apps.")
                    Button("Remove…") { confirmRemove = current }.buttonStyle(.link)
                } else {
                    Text("Taps can do something different in each app, like mute in Zoom or next tab in a browser.")
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .confirmationDialog("Remove \(confirmRemove?.name ?? "")’s taps?", isPresented: Binding(
            get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("Remove", role: .destructive) { if let a = confirmRemove { model.removeApp(a.bundleID) } }
        } message: {
            Text("Taps in \(confirmRemove?.name ?? "this app") will do what they do in all apps.")
        }
    }

    private var addMenu: some View {
        Menu {
            if !suggested.isEmpty {
                Section("Ready-Made Taps") { ForEach(suggested, id: \.self) { appButton($0) } }
            }
            if !running.isEmpty {
                Section("Open Now") { ForEach(running, id: \.self) { appButton($0) } }
            }
            Button("Other App…") { chooseApp() }
        } label: {
            Label("Add App", systemImage: "plus")
                .font(.system(size: 12, weight: .medium))
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        .help("Give an app its own taps")
        .onAppear(perform: refreshChoices)
        .onChange(of: model.appShortcuts) { refreshChoices() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshChoices() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshChoices() }
    }

    private func appButton(_ url: URL) -> some View {
        Button {
            if !model.addApp(at: url) { NSSound.beep() }
        } label: {
            Label { Text(Self.name(url)) } icon: { Image(nsImage: Self.icon(url.path)) }
        }
    }

    private func refreshChoices() {
        let added = Set(model.appShortcuts.map(\.path))
        suggested = AppSuggestions.installed().filter { !added.contains($0.path) }
        let known = Set(suggested.map(\.path)).union(added)
        running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap(\.bundleURL)
            .filter { !known.contains($0.path) }
            .sorted { Self.name($0).localizedStandardCompare(Self.name($1)) == .orderedAscending }
    }

    private func chip<Icon: View>(title: String, selected: Bool, @ViewBuilder icon: () -> Icon,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                icon()
                Text(title)
            }
            .font(.system(size: 12, weight: selected ? .semibold : .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background(Capsule().fill(selected ? Color.accentColor : Color.primary.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Color.primary.opacity(selected ? 0 : 0.1)))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableStyle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    static func name(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func icon(_ path: String) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: path).copy() as! NSImage
        image.size = NSSize(width: 16, height: 16)
        return image
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        panel.message = "Choose an app to give its own taps."
        if panel.runModal() == .OK, let url = panel.url, !model.addApp(at: url) { NSSound.beep() }
    }
}

/// A one-line notice with an icon, explanation and optional button.
struct Notice<Accessory: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String
    @ViewBuilder var accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                Text(detail).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            accessory()
        }
        .padding(.vertical, 2)
    }
}

extension Notice where Accessory == EmptyView {
    init(symbol: String, tint: Color, title: String, detail: String) {
        self.init(symbol: symbol, tint: tint, title: title, detail: detail) { EmptyView() }
    }
}

// MARK: - Surfaces

struct SurfacesPage: View {
    @ObservedObject var model: AppModel
    @State private var confirmDelete: String?

    private static let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        Form {
            Section {
                SurfaceRow(title: "Not Calibrated", detail: "Built-in rules. Less accurate, and nothing taught it what to ignore.",
                           symbol: "wand.and.rays", selected: model.activeProfile == nil) {
                    model.useProfile(named: nil)
                }
                ForEach(model.profiles, id: \.name) { p in
                    SurfaceRow(title: p.name, detail: detail(p), symbol: "square.stack.3d.up.fill",
                               selected: model.activeProfile == p.name) {
                        model.useProfile(named: p.name)
                    }
                    .contextMenu {
                        Button("Recalibrate…") { model.recalibrate(p.name) }
                        Button("Delete…", role: .destructive) { confirmDelete = p.name }
                    }
                }
            } header: {
                Text("Where the Laptop Is")
            } footer: {
                Text("Taps feel different depending on what the laptop sits on. Calibrate once for each place you use it, then pick it here or from the menu bar.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Button("Calibrate New Surface…") { model.calibrateNew() }
                    Spacer()
                    if let name = model.activeProfile {
                        Button("Recalibrate “\(name)”…") { model.recalibrate(name) }
                        Button("Delete…", role: .destructive) { confirmDelete = name }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Surfaces")
        .onAppear { model.reloadProfiles() }
        .confirmationDialog("Delete “\(confirmDelete ?? "")”?", isPresented: Binding(
            get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) { if let n = confirmDelete { model.delete(profile: n) } }
        } message: {
            Text("You can calibrate it again at any time.")
        }
    }

    private func detail(_ p: TapProfile) -> String {
        var parts = ["Calibrated \(Self.dateFormat.string(from: p.created))"]
        parts.append("\(p.leftCount + p.rightCount) taps, \(p.otherCount) things to ignore")
        if p.sideUsesMic { parts.append("uses sound") }
        return parts.joined(separator: " · ")
    }
}

struct SurfaceRow: View {
    let title: String
    let detail: String
    let symbol: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 15))
                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(.primary)
                    Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .opacity(selected ? 1 : 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - General

struct GeneralPage: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Form {
            Section {
                Toggle("Respond to taps", isOn: $model.enabled)
                Toggle("Show a pop-up when a shortcut runs", isOn: $model.showHUD)
                Toggle("Play a sound", isOn: $model.playSound)
                Toggle("Swap left and right", isOn: $model.swapSides)
            }

            Section {
                Toggle("Listen for tap sounds", isOn: $model.useMic)
            } header: {
                Text("Microphone")
            } footer: {
                Text("The click of a finger on the palm rest tells taps apart from bumps, desk knocks and the lid. Tapper only measures how loud each millisecond is; nothing is recorded or sent. macOS shows the microphone indicator while this is on.")
                    .font(.footnote).foregroundStyle(.secondary)
            }

            Section("Permissions") {
                PermissionRow(title: "Accessibility", detail: "To press keys for screenshot, media and keyboard shortcuts.",
                              granted: model.hasAccessibility) { model.requestAccessibility() }
                PermissionRow(title: "Input Monitoring", detail: "To ignore taps while you type or click.",
                              granted: model.hasInputMonitoring,
                              reopen: model.inputMonitoringAsked ? { model.reopen() } as () -> Void : nil) { model.requestInputMonitoring() }
                PermissionRow(title: "Microphone", detail: "To hear the click of a tap.",
                              granted: model.micStatus == .authorized) { model.requestMicrophone() }
            }

            Section {
                Picker("Appearance", selection: $model.appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Toggle("Show Tapper in the menu bar", isOn: $model.showMenuBarIcon)
                Toggle("⌘Q quits Tapper", isOn: $model.commandQQuits)
            } footer: {
                Text(menuBarFooter)
                    .font(.footnote).foregroundStyle(.secondary)
            }

            UpdatesSection(updater: model.updater)

            Section {
                Toggle("Open Tapper at login", isOn: Binding(
                    get: { model.launchAtLogin }, set: { model.setLaunchAtLogin($0) }))
                    .disabled(!model.canLaunchAtLogin)
            } footer: {
                if !model.canLaunchAtLogin {
                    Text("Available when Tapper runs as an app (build it with scripts/build-app.sh).")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tapper \(Self.version)")
                        HStack(spacing: 4) {
                            Text("Made by")
                            Link("devasenan134", destination: URL(string: "https://github.com/devasenan134")!)
                        }
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link(destination: URL(string: "https://github.com/\(Updater.repo)")!) {
                        Label {
                            Text("Star on GitHub")
                        } icon: {
                            Image(systemName: "star.fill").foregroundStyle(.yellow)
                        }
                    }
                    .buttonStyle(.bordered)
                    .help("Opens Tapper's GitHub page, where you can star it")
                    Button("Quit Tapper") { quitTapper() }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("General")
    }

    private var menuBarFooter: String {
        var parts: [String] = []
        if !model.commandQQuits { parts.append("⌘Q closes the window and Tapper keeps working in the menu bar. Use Quit Tapper to stop it.") }
        if !model.showMenuBarIcon { parts.append("To get back here, open Tapper again from Finder, Launchpad or Spotlight.") }
        return parts.joined(separator: " ")
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "(development)"
    }
}

struct PermissionRow: View {
    let title: String
    let detail: String
    let granted: Bool
    /// Offered once the permission was asked for and still reads as off.
    var reopen: (() -> Void)? = nil
    let request: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 15))
                .foregroundStyle(granted ? Color.green : .secondary)
                .contentTransition(.symbolEffect(.replace))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(reopen != nil && !granted ? "Switch Tapper on in System Settings, then reopen Tapper." : detail)
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer()
            if !granted, let reopen {
                Button("Settings…", action: request)
                Button("Reopen", action: reopen)
                    .help("Quit and open Tapper again")
            } else if !granted {
                Button("Allow…", action: request)
            }
        }
        .animation(.easeOut(duration: 0.2), value: granted)
    }
}
