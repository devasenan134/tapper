import AppKit

// Tapper: tap the palm rests beside the trackpad to run shortcuts.
// Opens its window on launch; closing the window keeps it in the menu bar.

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
