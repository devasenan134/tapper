import AppKit
import SwiftUI
import TapperCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = AppModel()
    private let nav = Navigation()
    private var statusItem: NSStatusItem!
    private let popover = NSPopover()
    private var mainWindow: MainWindowController?
    private var iconReset: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMainMenu()
        setUpStatusItem()
        model.onTap = { [weak self] side in self?.flashIcon(side) }
        model.onMenuBarIconChange = { [weak self] show in self?.statusItem.isVisible = show }
        statusItem.isVisible = model.showMenuBarIcon
        model.updater.onPresent = { [weak self] in self?.showMainWindow() }
        model.start()
        // System Settings' "Quit & Reopen" (after Input Monitoring is switched
        // on), logging out and other apps quit Tapper with this event; route it
        // through quitTapper so an open sheet doesn't block it.
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handleQuit(_:withReply:)),
            forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))

        if CommandLine.arguments.contains("--calibrate"), !model.showOnboarding { model.calibrateNew() } else { showMainWindow() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// With "⌘Q quits Tapper" off, ⌘Q only closes the window and Tapper keeps
    /// running in the menu bar. Quit buttons, logging out and shutting down
    /// still quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isCommandQClose {
            closeWindows()
            return .terminateCancel
        }
        return .terminateNow
    }

    private var isCommandQClose: Bool {
        guard !model.commandQQuits, let e = NSApp.currentEvent, e.type == .keyDown else { return false }
        return e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            && e.charactersIgnoringModifiers?.lowercased() == "q"
    }

    private func closeWindows() {
        NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }.forEach { $0.performClose(nil) }
    }

    @objc private func quitFromMenu() {
        if isCommandQClose { closeWindows() } else { quitTapper() }
    }

    @objc private func handleQuit(_ event: NSAppleEventDescriptor, withReply reply: NSAppleEventDescriptor) {
        quitTapper()
    }

    /// Opening Tapper again (Finder, Launchpad, Spotlight, the Dock) brings the window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) { model.refreshPermissions() }

    // MARK: Main window

    func showMainWindow(page: Navigation.Page? = nil) {
        popover.performClose(nil)
        if let page { nav.page = page }
        if mainWindow == nil {
            let w = MainWindowController(model: model, nav: nav)
            w.onClose = { [weak self] in
                // Back to a menu-bar-only app: no Dock icon, no app menu.
                DispatchQueue.main.async {
                    if self?.mainWindow?.isVisible != true { NSApp.setActivationPolicy(.accessory) }
                }
            }
            mainWindow = w
        }
        NSApp.setActivationPolicy(.regular)
        mainWindow?.show()
    }

    @objc private func openSettings() { showMainWindow(page: .general) }
    @objc private func openMain() { showMainWindow() }
    @objc private func openGitHub() { NSWorkspace.shared.open(URL(string: "https://github.com/\(Updater.repo)")!) }

    // MARK: Menu bar

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon(nil)
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)

        popover.behavior = .transient
        popover.animates = true
        let actions = PanelActions(
            openApp: { [weak self] in self?.showMainWindow() },
            openSettings: { [weak self] in self?.showMainWindow(page: .general) },
            calibrate: { [weak self] in
                self?.popover.performClose(nil)
                self?.model.calibrateNew()
            },
            quit: { quitTapper() })
        popover.contentViewController = NSHostingController(rootView: MenuBarPanel(model: model, actions: actions))
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    private func setIcon(_ flash: TapSide?) {
        let name: String
        switch flash {
        case .left?: name = "hand.point.left.fill"
        case .right?: name = "hand.point.right.fill"
        case nil: name = model.enabled ? "hand.tap" : "hand.raised.slash"
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Tapper")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    /// The icon points to the side you tapped, the instant the tap registers.
    private func flashIcon(_ side: TapSide) {
        setIcon(side)
        iconReset?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.setIcon(nil) }
        iconReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: App menu (shown while the window is open)

    private func makeMainMenu() -> NSMenu {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let app = NSMenu()
        app.addItem(withTitle: "About Tapper", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        let star = app.addItem(withTitle: "Star Tapper on GitHub…", action: #selector(openGitHub), keyEquivalent: "")
        star.target = self
        app.addItem(.separator())
        let settings = app.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settings.target = self
        app.addItem(.separator())
        app.addItem(withTitle: "Hide Tapper", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
        app.addItem(.separator())
        let quit = app.addItem(withTitle: "Quit Tapper", action: #selector(quitFromMenu), keyEquivalent: "q")
        quit.target = self
        appItem.submenu = app
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        window.addItem(.separator())
        let open = window.addItem(withTitle: "Tapper", action: #selector(openMain), keyEquivalent: "0")
        open.target = self
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.windowsMenu = window
        return main
    }
}

/// Quits Tapper. AppKit won't quit while a window has a sheet attached (the
/// setup sheet, the update sheet): it gives up without even asking the app
/// delegate. SwiftUI owns those sheets and ignores `endSheet`, so close them
/// through the model and quit once they're gone.
@MainActor func quitTapper(attempt: Int = 0) {
    let hasSheet = NSApp.windows.contains { $0.attachedSheet != nil }
    if hasSheet, attempt < 20 {
        if attempt == 0 { (NSApp.delegate as? AppDelegate)?.model.closeSheets() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { quitTapper(attempt: attempt + 1) }
        return
    }
    NSApp.terminate(nil)
    // terminate only returns when the quit was refused.
    exit(0)
}
