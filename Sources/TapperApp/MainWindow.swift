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
    /// Room for the sidebar, the map and the actions inspector side by side.
    private static let minSize = NSSize(width: 960, height: 560)

    init(model: AppModel, nav: Navigation) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Tapper"
        window.isReleasedWhenClosed = false
        window.toolbarStyle = .unified
        window.contentMinSize = Self.minSize
        window.contentViewController = NSHostingController(rootView: MainView(model: model, nav: nav))
        window.setContentSize(NSSize(width: 1040, height: 660))
        window.delegate = self
        if !window.setFrameUsingName("TapperMain") { window.center() }
        // A frame saved by an older, narrower layout isn't raised to the new minimum on its own.
        let content = window.contentRect(forFrameRect: window.frame).size
        if content.width < Self.minSize.width || content.height < Self.minSize.height {
            window.setContentSize(NSSize(width: max(content.width, 1040), height: max(content.height, 660)))
            window.center()
        }
        window.setFrameAutosaveName("TapperMain")
    }

    var isVisible: Bool { window.isVisible }

    func show() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { onClose() }
}

/// Sidebar: the taps for all apps, then each app with its own taps (added
/// from the bottom of the sidebar, like playlists in Music), then settings.
struct MainView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var nav: Navigation
    @State private var confirmRemove: AppShortcuts?

    /// One sidebar row: "taps", "app:<bundle ID>", "surfaces" or "general".
    private var sidebarSelection: Binding<String?> {
        Binding(get: {
            guard let page = nav.page else { return nil }
            if page == .taps, let app = model.editingApp { return "app:" + app }
            return page.rawValue
        }, set: { value in
            guard let value else { return }
            if value.hasPrefix("app:") {
                model.editingApp = String(value.dropFirst(4))
                nav.page = .taps
            } else {
                if value == "taps" { model.editingApp = nil }
                nav.page = Navigation.Page(rawValue: value)
            }
        })
    }

    var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                Section("Taps") {
                    Label("All Apps", systemImage: "square.grid.2x2").tag("taps")
                    ForEach(model.appShortcuts) { app in
                        Label { Text(app.name) } icon: { Image(nsImage: AppIcon.image(app.path)) }
                            .tag("app:" + app.bundleID)
                            .contextMenu { Button("Remove \(app.name)…") { confirmRemove = app } }
                    }
                }
                Section("Settings") {
                    Label(Navigation.Page.surfaces.title, systemImage: Navigation.Page.surfaces.symbol).tag("surfaces")
                    Label(Navigation.Page.general.title, systemImage: Navigation.Page.general.symbol).tag("general")
                }
            }
            .onDeleteCommand {
                if nav.page == .taps, let app = model.appShortcuts.first(where: { $0.bundleID == model.editingApp }) { confirmRemove = app }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                AddAppMenu(model: model) { nav.page = .taps }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200, max: 260)
        } detail: {
            switch nav.page ?? .taps {
            case .taps: TapsPage(model: model, nav: nav, confirmRemove: $confirmRemove)
            case .surfaces: SurfacesPage(model: model)
            case .general: GeneralPage(model: model)
            }
        }
        .confirmationDialog("Remove \(confirmRemove?.name ?? "")’s taps?", isPresented: Binding(
            get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } })) {
            Button("Remove", role: .destructive) { if let a = confirmRemove { model.removeApp(a.bundleID) } }
        } message: {
            Text("Taps in \(confirmRemove?.name ?? "this app") will do what they do in all apps.")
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

/// The map of taps in the middle, what the selected tap does under it, and
/// the actions library in the inspector on the right. Page-wide commands
/// (starter sets, Test Taps, help) live in the toolbar.
struct TapsPage: View {
    @ObservedObject var model: AppModel
    @ObservedObject var nav: Navigation
    @Binding var confirmRemove: AppShortcuts?
    @State private var showTips = false
    @State private var showLibrary = true
    @State private var selection = GestureSlot(side: .right, count: 1)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var app: AppShortcuts? { model.appShortcuts.first { $0.bundleID == model.editingApp } }

    var body: some View {
        Form {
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
                VStack(spacing: 12) {
                    PalmRestMap(model: model, selection: $selection)
                        .frame(maxWidth: 560)
                    LastTapCaption(model: model)
                        .frame(maxWidth: 560, alignment: .leading)
                    if model.testMode {
                        RhythmPractice(model: model, active: true)
                            .frame(maxWidth: 560)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .animation(reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.35, dampingFraction: 1), value: model.testMode)
            } footer: {
                Group {
                    if let app {
                        Text("These taps work only while \(app.name) is in front. Grey ones do what they do in all apps.")
                    } else if model.bindingsBeforeStarter != nil {
                        HStack(spacing: 6) {
                            Text("All six taps filled from a starter set.")
                            Button("Undo") { model.undoStarter() }.buttonStyle(.link)
                        }
                    } else if model.appShortcuts.isEmpty {
                        Text("Taps can do something else in each app, like mute in Zoom: use Add App at the bottom of the sidebar.")
                    }
                }
                .font(.footnote).foregroundStyle(.secondary)
            }

            Section {
                SlotRow(model: model, slot: selection)
                    .id(selection)
            } header: {
                Text("\(selection.countName), \(selection.side == .left ? "left of the trackpad" : "right of the trackpad")")
            } footer: {
                Text("Single taps run at once, unless that side also has a double or triple tap: then they wait a third of a second.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .navigationTitle(app?.name ?? "All Apps")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if let app {
                    Button { confirmRemove = app } label: { Label("Remove \(app.name)", systemImage: "minus.circle") }
                        .help("Remove \(app.name)’s own taps")
                } else {
                    StarterSetMenu(model: model)
                }
                Toggle(isOn: $model.testMode) { Label("Test Taps", systemImage: "hand.tap") }
                    .help(model.testMode ? "Stop testing: shortcuts run again" : "Test taps: each one lights up its shortcut, nothing runs")
                Button { showTips = true } label: { Label("How to Tap", systemImage: "questionmark.circle") }
                    .help("How to tap")
                Button { showLibrary.toggle() } label: { Label("Actions", systemImage: "sidebar.right") }
                    .help(showLibrary ? "Hide actions" : "Show actions")
            }
        }
        .inspector(isPresented: $showLibrary) {
            ActionLibrary(model: model, selection: $selection)
                .inspectorColumnWidth(min: 220, ideal: 250, max: 320)
        }
        .sheet(isPresented: $showTips) { TappingTipsView(model: model) }
        .onDisappear { model.testMode = false }
        .onChange(of: model.lastFired) {
            // Follow the gesture the user just made, so its settings are at hand.
            if let f = model.lastFired, Date().timeIntervalSince(f.date) < 0.5 { selection = f.slot }
        }
    }

    private var needsCalibration: Bool { model.activeProfile == nil && model.sensorProblem == nil }
    private var needsAccessibility: Bool { model.anyBindingNeedsAccessibility && !model.hasAccessibility }
}

/// Toolbar pull-down that fills all six taps from a starter set, with Undo.
struct StarterSetMenu: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Menu {
            ForEach(StarterSet.all) { set in
                Button { model.apply(set) } label: { Label(set.title, systemImage: set.symbol) }
            }
            if model.bindingsBeforeStarter != nil {
                Divider()
                Button("Undo Starter Set") { model.undoStarter() }
            }
        } label: {
            Label("Starter Sets", systemImage: "wand.and.stars")
        }
        .help("Fill all six taps with a ready-made set")
    }
}

/// "Add App" at the bottom of the sidebar: apps Tapper has ready-made taps
/// for, then apps open now, then any app.
struct AddAppMenu: View {
    @ObservedObject var model: AppModel
    var onAdd: () -> Void
    @State private var suggested: [URL] = []
    @State private var running: [URL] = []

    var body: some View {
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
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("Give an app its own taps")
        .onAppear(perform: refreshChoices)
        .onChange(of: model.appShortcuts) { refreshChoices() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in refreshChoices() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in refreshChoices() }
    }

    private func appButton(_ url: URL) -> some View {
        Button { add(url) } label: {
            Label { Text(AppIcon.name(url)) } icon: { Image(nsImage: AppIcon.image(url.path)) }
        }
    }

    private func add(_ url: URL) {
        if model.addApp(at: url) { onAdd() } else { NSSound.beep() }
    }

    private func refreshChoices() {
        let added = Set(model.appShortcuts.map(\.path))
        suggested = AppSuggestions.installed().filter { !added.contains($0.path) }
        let known = Set(suggested.map(\.path)).union(added)
        running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .compactMap(\.bundleURL)
            .filter { !known.contains($0.path) }
            .sorted { AppIcon.name($0).localizedStandardCompare(AppIcon.name($1)) == .orderedAscending }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.application]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add"
        panel.message = "Choose an app to give its own taps."
        if panel.runModal() == .OK, let url = panel.url { add(url) }
    }
}

enum AppIcon {
    static func name(_ url: URL) -> String {
        FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    static func image(_ path: String) -> NSImage {
        let image = NSWorkspace.shared.icon(forFile: path).copy() as! NSImage
        image.size = NSSize(width: 16, height: 16)
        return image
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
