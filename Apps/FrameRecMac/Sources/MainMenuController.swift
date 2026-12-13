import AppKit

/// The application menu bar shown while a FrameRec window is frontmost.
///
/// FrameRec is a menu-bar utility, but Settings, History and onboarding are
/// real windows. Without a main menu macOS shows only the application name at
/// the top of the screen — no Edit, Window or Help menu — which reads as a
/// half-drawn menu bar. The only key equivalents are the two macOS
/// conventions in the application menu: ⌘, for Settings and ⌘Q for Quit.
/// Every other item, including system-injected Edit entries, is kept
/// shortcut-free.
@MainActor
final class MainMenuController: NSObject, NSMenuDelegate {
    private weak var editMenu: NSMenu?
    private var onSettings: (() -> Void)?
    private var onRecordRegion: (() -> Void)?
    private var onOpenFolder: (() -> Void)?
    private var onHistory: (() -> Void)?

    func install(
        onSettings: @escaping () -> Void,
        onRecordRegion: @escaping () -> Void,
        onOpenFolder: @escaping () -> Void,
        onHistory: @escaping () -> Void
    ) {
        self.onSettings = onSettings
        self.onRecordRegion = onRecordRegion
        self.onOpenFolder = onOpenFolder
        self.onHistory = onHistory

        let main = NSMenu(title: "FrameRec")
        main.addItem(applicationMenuItem())
        main.addItem(fileMenuItem())
        main.addItem(editMenuItem())
        main.addItem(windowMenuItem())
        main.addItem(helpMenuItem())
        NSApp.mainMenu = main
    }

    // MARK: - Menus

    private func applicationMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: "FrameRec")
        item.submenu = menu

        let about = NSMenuItem(
            title: L("About FrameRec"),
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        about.target = NSApp
        menu.addItem(about)

        menu.addItem(.separator())

        // The only two shortcuts in the entire app are the two macOS
        // conventions: ⌘, for Settings and ⌘Q for Quit.
        let settings = NSMenuItem(
            title: L("Settings"),
            action: #selector(showSettings),
            keyEquivalent: ","
        )
        settings.target = self
        menu.addItem(settings)

        menu.addItem(.separator())

        for (title, action) in [
            (L("Hide FrameRec"), #selector(NSApplication.hide(_:))),
            (L("Hide Others"), #selector(NSApplication.hideOtherApplications(_:))),
            (L("Show All"), #selector(NSApplication.unhideAllApplications(_:)))
        ] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = NSApp
            menu.addItem(entry)
        }

        menu.addItem(.separator())

        let quit = NSMenuItem(
            title: L("Quit FrameRec"),
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        quit.target = NSApp
        menu.addItem(quit)
        return item
    }

    private func fileMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: L("File"))
        item.submenu = menu

        let region = NSMenuItem(
            title: L("Record Region"),
            action: #selector(recordRegion),
            keyEquivalent: ""
        )
        region.target = self
        menu.addItem(region)

        menu.addItem(.separator())

        let folder = NSMenuItem(
            title: L("Recordings Folder"),
            action: #selector(openFolder),
            keyEquivalent: ""
        )
        folder.target = self
        menu.addItem(folder)

        let history = NSMenuItem(
            title: L("History"),
            action: #selector(showHistory),
            keyEquivalent: ""
        )
        history.target = self
        menu.addItem(history)
        return item
    }

    private func editMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: L("Edit"))
        item.submenu = menu
        editMenu = menu
        menu.delegate = self

        for (title, action) in [
            (L("Undo"), Selector(("undo:"))),
            (L("Redo"), Selector(("redo:"))),
            (L("Cut"), #selector(NSText.cut(_:))),
            (L("Copy"), #selector(NSText.copy(_:))),
            (L("Paste"), #selector(NSText.paste(_:))),
            (L("Select All"), #selector(NSText.selectAll(_:)))
        ] {
            let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
            entry.target = nil
            menu.addItem(entry)
        }
        menu.insertItem(.separator(), at: 2)
        menu.insertItem(.separator(), at: 6)
        return item
    }

    private func windowMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: L("Window"))
        item.submenu = menu

        let minimize = NSMenuItem(
            title: L("Minimize"),
            action: #selector(minimizeWindow),
            keyEquivalent: ""
        )
        minimize.target = self
        menu.addItem(minimize)

        let zoom = NSMenuItem(
            title: L("Zoom"),
            action: #selector(zoomWindow),
            keyEquivalent: ""
        )
        zoom.target = self
        menu.addItem(zoom)

        menu.addItem(.separator())

        let front = NSMenuItem(
            title: L("Bring All to Front"),
            action: #selector(NSApplication.arrangeInFront(_:)),
            keyEquivalent: ""
        )
        front.target = NSApp
        menu.addItem(front)

        return item
    }

    private func helpMenuItem() -> NSMenuItem {
        let item = NSMenuItem()
        let menu = NSMenu(title: L("Help"))
        item.submenu = menu

        let help = NSMenuItem(
            title: L("FrameRec Help"),
            action: #selector(openHelp),
            keyEquivalent: ""
        )
        help.target = self
        menu.addItem(help)
        NSApp.helpMenu = menu
        return item
    }

    // MARK: - NSMenuDelegate

    /// macOS appends dictation and emoji items with system shortcuts to every
    /// Edit menu. FrameRec promises no key equivalents anywhere, so hide any
    /// item that still carries one (our own items all have an empty string).
    func menuNeedsUpdate(_ menu: NSMenu) {
        hideShortcutItems(in: menu)
    }

    func menuWillOpen(_ menu: NSMenu) {
        hideShortcutItems(in: menu)
    }

    private func hideShortcutItems(in menu: NSMenu) {
        guard menu === editMenu else { return }
        for item in menu.items {
            // macOS injects Dictation and Emoji with a key equivalent that may
            // not be exposed through `keyEquivalent` (AX still reports the
            // microphone glyph). Match the selectors as well so the Edit menu
            // never advertises a shortcut FrameRec did not define.
            let systemInjected = item.action == Selector(("startDictation:"))
                || item.action == Selector(("stopDictation:"))
                || item.action == Selector(("orderFrontCharacterPalette:"))
            if !item.keyEquivalent.isEmpty || systemInjected {
                item.isHidden = true
            }
        }
    }

    // MARK: - Actions

    @objc private func minimizeWindow() {
        NSApp.keyWindow?.performMiniaturize(nil)
    }

    @objc private func zoomWindow() {
        NSApp.keyWindow?.performZoom(nil)
    }

    @objc private func showSettings() {
        onSettings?()
    }

    @objc private func recordRegion() {
        onRecordRegion?()
    }

    @objc private func openFolder() {
        onOpenFolder?()
    }

    @objc private func showHistory() {
        onHistory?()
    }

    @objc private func openHelp() {
        guard let url = URL(string: "https://github.com/UDaLink/framerec#readme") else { return }
        NSWorkspace.shared.open(url)
    }
}
