import AppKit
import AVFoundation
import ApplicationServices
import ServiceManagement
import TapperCore

/// Everything the app knows and does: runs the detector, keeps settings and
/// shortcut bindings, fires actions, and tracks permissions. Main thread.
@MainActor
final class AppModel: ObservableObject {
    let engine: LiveTapEngine
    let hud = HUD()
    let tape = CalibrationTape()
    private let defaults = UserDefaults.standard

    // MARK: Settings

    @Published var enabled: Bool { didSet { defaults.set(enabled, forKey: "enabled") } }
    @Published var showHUD: Bool { didSet { defaults.set(showHUD, forKey: "showHUD") } }
    @Published var playSound: Bool { didSet { defaults.set(playSound, forKey: "playSound") } }
    @Published var swapSides: Bool { didSet { defaults.set(swapSides, forKey: "swapSides"); updateLimits() } }
    @Published var useMic: Bool {
        didSet {
            defaults.set(useMic, forKey: "useMic")
            // Turning it on asks for access if needed; that's an explicit choice.
            engine.setMic(useMic, prompt: true)
            refreshPermissions()
        }
    }
    @Published var bindings: [GestureSlot: TapAction] { didSet { saveBindings(); updateLimits() } }
    /// Shortcuts used only while one app is in front. An empty slot falls back to `bindings`.
    @Published var appShortcuts: [AppShortcuts] { didSet { saveAppShortcuts(); updateLimits() } }
    /// The app whose shortcuts the Taps page shows and edits; nil for the everyday ones.
    @Published var editingApp: String? { didSet { updateLimits() } }
    /// Bundle ID of the app in front, kept current so tap limits can follow it.
    private var frontApp: String?
    /// ⌘Q quits Tapper (the default), or only closes the window and leaves
    /// Tapper running in the menu bar.
    @Published var commandQQuits: Bool { didSet { defaults.set(commandQQuits, forKey: "commandQQuits") } }
    @Published var appearance: Appearance {
        didSet { defaults.set(appearance.rawValue, forKey: "appearance"); appearance.apply() }
    }
    /// Test mode: taps light up the shortcut they would run, but nothing runs.
    /// Not saved, and switched off when the Taps page goes away, so it can't
    /// be left on by accident.
    @Published var testMode = false {
        // Start the rhythm strip fresh with each test.
        didSet {
            if testMode, !oldValue { recentTaps = [] }
            updateLimits()
        }
    }
    @Published var showMenuBarIcon: Bool {
        didSet { defaults.set(showMenuBarIcon, forKey: "showMenuBarIcon"); onMenuBarIconChange(showMenuBarIcon) }
    }
    /// First launch: welcome + permissions + calibration, before anything prompts.
    @Published var showOnboarding: Bool
    var onMenuBarIconChange: (Bool) -> Void = { _ in }

    // MARK: Surfaces

    @Published private(set) var profiles: [TapProfile] = []
    @Published private(set) var activeProfile: String?

    // MARK: Live state

    struct Fired: Equatable {
        var slot: GestureSlot
        var action: TapAction
        var date: Date
        var problem: String?
        /// Recognised in test mode: shown, not run.
        var test = false
    }
    /// The last gesture and what it did.
    @Published private(set) var lastFired: Fired?
    /// Bumped on every accepted tap (before it is grouped into a gesture).
    @Published private(set) var tapPulse = 0
    @Published private(set) var tapSide: TapSide = .left
    @Published private(set) var sensorProblem: String?

    /// One accepted tap, timed by the sensor clock (for the rhythm practice).
    struct TapMark: Equatable {
        var side: TapSide
        var time: Double
    }
    /// The last few accepted taps, newest last.
    @Published private(set) var recentTaps: [TapMark] = []
    /// While above zero (onboarding's first tap, rhythm practice), taps are
    /// shown but no shortcut runs.
    @Published private(set) var practiceDepth = 0
    var isPracticing: Bool { practiceDepth > 0 }
    /// Bindings before the last starter set was applied, for Undo.
    @Published private(set) var bindingsBeforeStarter: [GestureSlot: TapAction]?
    /// Suggests another surface or a recalibration when taps keep coming out unsure.
    let surfaceHints = SurfaceHints()
    let updater = Updater()

    // MARK: Permissions

    @Published private(set) var hasAccessibility = false
    @Published private(set) var hasInputMonitoring = false
    @Published private(set) var micStatus: AVAuthorizationStatus = .notDetermined
    @Published private(set) var launchAtLogin = false
    /// Input Monitoring was asked for in this run and still reads as off.
    /// macOS can keep telling a running app "no" after the switch is turned
    /// on in System Settings, until the app is reopened, so the UI offers that.
    @Published private(set) var inputMonitoringAsked = false
    /// Reopened from the onboarding permissions page: go straight back to it.
    let resumeOnboardingAtPermissions: Bool

    /// Set by the app delegate.
    var onTap: (TapSide) -> Void = { _ in }
    var calibration: CalibrationWindow?
    /// Notified when the calibration window opens or closes.
    @Published private(set) var isCalibrating = false

    init() {
        let d = UserDefaults.standard
        enabled = d.object(forKey: "enabled") as? Bool ?? true
        showHUD = d.object(forKey: "showHUD") as? Bool ?? true
        playSound = d.object(forKey: "playSound") as? Bool ?? false
        swapSides = d.bool(forKey: "swapSides")
        useMic = d.object(forKey: "useMic") as? Bool ?? true
        showMenuBarIcon = d.object(forKey: "showMenuBarIcon") as? Bool ?? true
        commandQQuits = d.object(forKey: "commandQQuits") as? Bool ?? true
        appearance = Appearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system
        showOnboarding = !d.bool(forKey: "onboarded")
        resumeOnboardingAtPermissions = d.bool(forKey: "resumeOnboardingAtPermissions")
        d.removeObject(forKey: "resumeOnboardingAtPermissions")
        bindings = Self.loadBindings()
        appShortcuts = Self.loadAppShortcuts()
        engine = LiveTapEngine(config: TapDetectorConfig())
    }

    // MARK: Start

    func start() {
        let log = DebugLog.makeIfEnabled(engine: engine)
        engine.onEvent = { [weak self] e in
            log?.event(e)
            DispatchQueue.main.async { self?.handle(e) }
        }
        engine.onGesture = { [weak self] g in DispatchQueue.main.async { self?.handle(g) } }
        // Raw data goes to the tape only while a calibration step is recording.
        engine.onSample = { [tape] k, t, x, y, z in tape.imu(k, t, x, y, z) }
        engine.input.onInputEvent = { [tape] t, kind in
            tape.event(t, kind)
            log?.line(String(format: "%.3f input %@", t, kind))
        }
        engine.onMic = { [tape] t, peak, hf in tape.mic(t, peak, hf) }
        engine.onLid = { [weak self, tape] t, angle in
            guard tape.isRecording else { return }
            tape.lid(t, angle)
            Task { @MainActor in self?.calibration?.model.lidAngle(angle) }
        }

        frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] n in
            let id = (n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
            MainActor.assumeIsolated {
                self?.frontApp = id
                self?.updateLimits()
            }
        }

        appearance.apply()
        reloadProfiles()
        if let name = defaults.string(forKey: "profile"), let p = profiles.first(where: { $0.name == name }) {
            use(p)
        } else {
            use(nil)
        }
        updateLimits()

        // Nothing here asks for permissions: onboarding does, on first launch.
        let problems = engine.start(promptForInput: false)
        if !engine.imu.accelOK || !engine.imu.gyroOK {
            sensorProblem = problems.first ?? "The motion sensor isn't available on this Mac."
        }
        engine.setMic(useMic, prompt: false)
        refreshPermissions()
        updater.start()
    }

    func finishOnboarding() {
        defaults.set(true, forKey: "onboarded")
        showOnboarding = false
    }

    // MARK: Taps

    private func handle(_ e: TapEvent) {
        if let calibration {
            calibration.model.handle(e)
            return
        }
        guard enabled else { return }
        if !isPracticing { surfaceHints.note(e, active: engine.detector.profile, all: profiles, model: self) }
        guard var side = e.side else { return }
        if swapSides { side = side.flipped }
        tapSide = side
        tapPulse += 1
        recentTaps = Array((recentTaps + [TapMark(side: side, time: e.time)]).suffix(6))
        onTap(side)
    }

    func beginPractice() { practiceDepth += 1 }
    func endPractice() { practiceDepth = max(0, practiceDepth - 1) }

    private func handle(_ g: TapGesture) {
        if let calibration {
            calibration.model.gesture(g)
            return
        }
        guard enabled, !isPracticing else { return }
        let side = swapSides ? g.side.flipped : g.side
        let slot = GestureSlot(side: side, count: min(g.count, 3))
        if testMode {
            // Show what the page being edited would do, not what the front app (Tapper) would.
            lastFired = Fired(slot: slot, action: action(slot, in: editingApp), date: Date(), test: true)
            return
        }
        let action = self.action(slot, in: frontApp)
        let problem = ActionRunner.run(action)
        lastFired = Fired(slot: slot, action: action, date: Date(), problem: problem)
        if showHUD { hud.show(slot: slot, action: action, problem: problem) }
        if playSound, !action.isNone { NSSound(named: side == .left ? "Tink" : "Pop")?.play() }
        if problem != nil { refreshPermissions() }
    }

    /// Fire a slot's action from the UI (to try it without tapping).
    func test(_ slot: GestureSlot) {
        let action = self.action(slot, in: editingApp)
        let problem = ActionRunner.run(action)
        lastFired = Fired(slot: slot, action: action, date: Date(), problem: problem)
        if problem != nil { refreshPermissions() }
    }

    /// With nothing bound to a double or triple tap on a side, a single tap
    /// there fires at once instead of waiting to see if another follows.
    private func updateLimits() {
        // Test Taps shows the app being edited, so wait as that app would.
        let app = testMode ? editingApp : frontApp
        for side in [TapSide.left, .right] {
            // Bindings are stored by the side the user sees; the detector's side is swapped back.
            let n = (1...3).last { !action(GestureSlot(side: side, count: $0), in: app).isNone } ?? 1
            engine.grouper.setLimit(n, for: swapSides ? side.flipped : side)
        }
    }

    /// What a slot does while `app` is in front: its own shortcut, else the everyday one.
    func action(_ slot: GestureSlot, in app: String?) -> TapAction {
        if let own = appShortcuts.first(where: { $0.bundleID == app })?.bindings[slot.id], !own.isNone, !own.isIncomplete { return own }
        let all = bindings[slot] ?? .none
        return all.isIncomplete ? .none : all
    }

    /// The slot's own setting on the page being edited (an app's slot can be empty).
    func binding(_ slot: GestureSlot) -> TapAction {
        guard let editingApp else { return bindings[slot] ?? .none }
        return appShortcuts.first { $0.bundleID == editingApp }?.bindings[slot.id] ?? .none
    }

    func set(_ slot: GestureSlot, _ action: TapAction) {
        if let editingApp, let i = appShortcuts.firstIndex(where: { $0.bundleID == editingApp }) {
            appShortcuts[i].bindings[slot.id] = action.isNone ? nil : action
            return
        }
        bindings[slot] = action
        bindingsBeforeStarter = nil
    }

    /// Set when an action that still needs a detail (an app to open, keys to
    /// press) is placed on a tap, so the page asks for it straight away.
    @Published var needsSetup: GestureSlot?

    /// Puts an action on a tap from the actions panel (by click or drag).
    func assign(_ action: TapAction, to slot: GestureSlot) {
        set(slot, action)
        needsSetup = slot
    }

    /// Adds an app (or picks it if already there) and starts editing its shortcuts.
    /// A well-known app starts with its usual shortcuts filled in.
    func addApp(at url: URL) -> Bool {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return false }
        if !appShortcuts.contains(where: { $0.bundleID == id }) {
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            var filled: [String: TapAction] = [:]
            for a in AppSuggestions.actions(for: id) { if let slot = a.slot { filled[slot.id] = .keyboard(a.combo) } }
            appShortcuts.append(AppShortcuts(bundleID: id, name: name, path: url.path, bindings: filled))
            appShortcuts.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        editingApp = id
        return true
    }

    func removeApp(_ id: String) {
        appShortcuts.removeAll { $0.bundleID == id }
        if editingApp == id { editingApp = nil }
    }

    /// Fills all six slots from a starter set. Undo restores what was there.
    func apply(_ set: StarterSet) {
        let before = bindings
        bindings = set.bindings
        bindingsBeforeStarter = before
    }

    func undoStarter() {
        guard let before = bindingsBeforeStarter else { return }
        bindings = before
        bindingsBeforeStarter = nil
    }

    var anyBindingNeedsAccessibility: Bool {
        bindings.values.contains { $0.needsAccessibility }
            || appShortcuts.contains { $0.bindings.values.contains { $0.needsAccessibility } }
    }
    var boundCount: Int { bindings.values.filter { !$0.isNone }.count }

    private static func loadBindings() -> [GestureSlot: TapAction] {
        guard let data = UserDefaults.standard.data(forKey: "bindings"),
              let raw = try? JSONDecoder().decode([String: TapAction].self, from: data) else { return [:] }
        var out: [GestureSlot: TapAction] = [:]
        for slot in GestureSlot.all { if let a = raw[slot.id] { out[slot] = a } }
        return out
    }

    private func saveBindings() {
        var raw: [String: TapAction] = [:]
        for (slot, a) in bindings { raw[slot.id] = a }
        if let data = try? JSONEncoder().encode(raw) { defaults.set(data, forKey: "bindings") }
    }

    private static func loadAppShortcuts() -> [AppShortcuts] {
        guard let data = UserDefaults.standard.data(forKey: "appShortcuts") else { return [] }
        return (try? JSONDecoder().decode([AppShortcuts].self, from: data)) ?? []
    }

    private func saveAppShortcuts() {
        if let data = try? JSONEncoder().encode(appShortcuts) { defaults.set(data, forKey: "appShortcuts") }
    }

    // MARK: Surfaces

    func reloadProfiles() { profiles = TapProfileStore.all() }

    func use(_ profile: TapProfile?) {
        engine.detector.profile = profile
        activeProfile = profile?.name
        defaults.set(profile?.name, forKey: "profile")
    }

    func useProfile(named name: String?) {
        use(name.flatMap { n in profiles.first { $0.name == n } })
    }

    func delete(profile name: String) {
        try? TapProfileStore.delete(named: name)
        if activeProfile == name { use(nil) }
        reloadProfiles()
    }

    func calibrateNew() {
        let taken = Set(profiles.map { $0.name.lowercased() })
        let suggestion = ["Desk", "Lap", "Bed", "Sofa", "Table"].first { !taken.contains($0.lowercased()) } ?? ""
        openCalibration(name: suggestion)
    }

    func recalibrate(_ name: String) { openCalibration(name: name) }

    private func openCalibration(name: String) {
        if let calibration { calibration.show(); return }
        let model = CalibrationModel(name: name, tape: tape)
        model.inputTiming = engine.input.exact ? "exact" : "coarse-0.5s"
        let previous = engine.detector.profile
        model.setCalibrating = { [engine] on in engine.detector.calibrating = on }
        model.install = { [weak self] p in
            self?.reloadProfiles()
            self?.use(p)
        }
        let window = CalibrationWindow(model: model)
        window.onClose = { [weak self] in
            guard let self else { return }
            // Cancelled before finishing: keep whatever was in use before.
            if model.profile == nil { self.engine.detector.profile = previous }
            self.calibration = nil
            self.isCalibrating = false
            self.reloadProfiles()
            self.updateLimits()
        }
        calibration = window
        isCalibrating = true
        // Let the "try it" step show double and triple taps on both sides.
        engine.grouper.setLimit(3, for: .left)
        engine.grouper.setLimit(3, for: .right)
        window.show()
    }

    // MARK: Permissions

    func refreshPermissions() {
        hasAccessibility = AXIsProcessTrusted()
        hasInputMonitoring = CGPreflightListenEventAccess()
        micStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        launchAtLogin = SMAppService.mainApp.status == .enabled
        // Start whatever was just allowed.
        if hasInputMonitoring { engine.input.startTap(prompt: false) }
        if useMic, micStatus == .authorized, engine.mic.state == "off" || engine.mic.state == "denied" { engine.setMic(true, prompt: false) }
    }

    // Pressing Allow while a permission is missing clears Tapper's entry for
    // it first, then asks again. An entry can be stale: after an update with a
    // different signature, System Settings still lists Tapper as allowed but
    // macOS no longer matches it to this app, and switching it on does nothing.
    // Clearing it makes the system prompt appear again (it has its own "Open
    // System Settings" button), with a fresh entry that matches this build.

    func requestAccessibility() {
        guard !AXIsProcessTrusted() else { return refreshPermissions() }
        resetPermission("Accessibility")
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    // Input Monitoring is less dependable than the others: the system prompt
    // often doesn't appear (macOS just adds Tapper to the list, switched off),
    // so Allow always ends in System Settings. A second press only reopens the
    // pane: clearing the entry again would undo a switch the user just turned
    // on that this run can't see yet.
    func requestInputMonitoring() {
        guard !CGPreflightListenEventAccess() else { return refreshPermissions() }
        if !inputMonitoringAsked {
            NSApp.activate(ignoringOtherApps: true)
            resetPermission("ListenEvent")
            _ = CGRequestListenEventAccess()
            refreshPermissions()
            guard !hasInputMonitoring else { return }
            inputMonitoringAsked = true
        }
        openSettings("Privacy_ListenEvent")
    }

    /// Closes the setup and update sheets so Tapper can quit. Setup isn't
    /// marked done, so it shows again next time.
    func closeSheets() {
        showOnboarding = false
        updater.showSheet = false
    }

    /// Quits and opens Tapper again, so a newly allowed permission takes hold.
    func reopen() {
        if showOnboarding { defaults.set(true, forKey: "resumeOnboardingAtPermissions") }
        Updater.relaunch(Bundle.main.bundleURL)
    }

    func requestMicrophone() {
        guard micStatus != .authorized else { return refreshPermissions() }
        if micStatus != .notDetermined { resetPermission("Microphone") }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            Task { @MainActor in
                // refreshPermissions starts the mic if it's wanted.
                self.refreshPermissions()
                // No prompt came up (macOS still remembers a "no"): let the user switch it on.
                if !granted { self.openSettings("Privacy_Microphone") }
            }
        }
    }

    /// Removes Tapper's entry for one privacy service (no admin rights needed
    /// for an app's own entry).
    private func resetPermission(_ service: String) {
        guard let id = Bundle.main.bundleIdentifier else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        p.arguments = ["reset", service, id]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do {
            try p.run()
            p.waitUntilExit()
        } catch {
            NSLog("Tapper: tccutil reset \(service): \(error)")
        }
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Only possible when running as Tapper.app.
    var canLaunchAtLogin: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Tapper: launch at login: \(error)")
        }
        refreshPermissions()
    }
}

/// The app's light or dark look, or the system's.
enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// One app's own shortcuts, keyed by `GestureSlot.id`.
struct AppShortcuts: Codable, Equatable, Identifiable {
    var bundleID: String
    var name: String
    var path: String
    var bindings: [String: TapAction]
    var id: String { bundleID }
}
