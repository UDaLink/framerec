import AppKit
import FrameRecCore

/// Small, dependency-free alerts. Notifications were considered and rejected:
/// they need a bundle-authorised UNUserNotificationCenter, an extra permission
/// prompt, and they disappear from the screen before a user can read the error.
enum Alerts {
    static func error(_ message: String, title: String = "FrameRec") {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("OK"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    static func info(_ message: String, title: String) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: L("OK"))
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    /// Two-button prompt. Returns true when the user picked the primary action.
    static func confirm(
        _ message: String,
        title: String,
        primary: String,
        secondary: String = "Cancel"
    ) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: primary)
        alert.addButton(withTitle: L(secondary))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}

enum Sound {
    static func start() { play("Tink") }
    static func stop() { play("Bottle") }
    static func warn() { play("Funk") }

    private static func play(_ name: String) {
        NSSound(named: NSSound.Name(name))?.play()
    }
}
