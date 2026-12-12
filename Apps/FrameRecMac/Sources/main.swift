import AppKit

// A menu bar utility has no main window, so the app runs as an accessory and the
// delegate owns every window it ever creates. Using a plain `NSApplication` entry
// point (rather than SwiftUI's `App`) is deliberate: the hot path — status item,
// HUD, region overlay — is AppKit, and mixing two lifecycle systems buys nothing.
//
// Top-level code already runs on the main thread; `assumeIsolated` tells the
// compiler what the process entry point guarantees.
MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = AppDelegate()
    application.delegate = delegate
    application.setActivationPolicy(.accessory)
    application.run()
}
