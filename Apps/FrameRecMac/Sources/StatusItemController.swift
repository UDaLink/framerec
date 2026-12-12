import AppKit
import FrameRecCore
import FrameRecCapture
import FrameRecSystem

/// The menu bar item is the app's front door, so it is hand-written AppKit.
/// Rebuilding the menu on every open keeps "which windows exist right now"
/// honest without polling ScreenCaptureKit on a timer.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let environment = AppEnvironment.shared
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var clockTimer: Timer?
    private var displays: [DisplayDescriptor] = []
    private var windows: [WindowDescriptor] = []
    private var isEnumerating = false

    var onRecord: ((CaptureSource) -> Void)?
    var onPause: (() -> Void)?
    var onResume: (() -> Void)?
    var onStop: (() -> Void)?
    var onCancel: (() -> Void)?
    var onRegion: (() -> Void)?
    var onOpenFolder: (() -> Void)?
    var onHistory: (() -> Void)?
    var onSettings: (() -> Void)?
    var onQuit: (() -> Void)?

    override init() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "FrameRec")
            button.image?.isTemplate = true
            button.imagePosition = .imageLeading
        }
        menu.delegate = self
        statusItem.menu = menu
        refreshIdleTitle()
        // Windows and displays rarely change; warming the list means the very
        // first click on the menu already lists something.
        enumerateSources()
    }

    // MARK: - Title

    /// Called on every state change and by the 0.5 s clock while a take is live.
    func update(for state: RecordingState) {
        switch state {
        case .idle, .finished, .failed:
            stopClock()
            refreshIdleTitle()
        case .recording:
            startClock()
        case .paused:
            startClock()
            statusItem.button?.title = " " + environment.elapsed.clockString + " ⏸"
        case .preparing, .countingDown, .stopping, .finalizing:
            startClock()
        }
    }

    private func refreshIdleTitle() {
        statusItem.button?.title = ""
        statusItem.button?.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "FrameRec")
        statusItem.button?.image?.isTemplate = true
        statusItem.button?.appearsDisabled = false
    }

    private func startClock() {
        guard clockTimer == nil else { return }
        statusItem.button?.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")
        statusItem.button?.image?.isTemplate = true
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.statusItem.button?.title = " " + self.environment.elapsed.clockString
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    private func stopClock() {
        clockTimer?.invalidate()
        clockTimer = nil
    }

    // MARK: - Menu

    func menuWillOpen(_ menu: NSMenu) {
        rebuild()
        enumerateSources()
    }

    private func rebuild() {
        menu.removeAllItems()
        let state = environment.state

        let header = NSMenuItem(title: headerTitle(for: state), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        if state.isActive {
            if state == .recording {
                menu.addItem(item(L("Pause Recording"), #selector(pause), key: "p"))
            } else if state == .paused {
                menu.addItem(item(L("Resume Recording"), #selector(resume), key: "p"))
            }
            menu.addItem(item(L("Stop Recording"), #selector(stop), key: "s"))
            menu.addItem(item(L("Cancel Recording"), #selector(cancel), key: ""))
        } else {
            menu.addItem(recordMenu())
            menu.addItem(item(L("Record Region…"), #selector(recordRegion), key: "r"))
        }

        menu.addItem(.separator())
        menu.addItem(item(L("Recordings Folder"), #selector(openFolder), key: ""))
        menu.addItem(item(L("History…"), #selector(showHistory), key: "y"))
        menu.addItem(item(L("Settings…"), #selector(showSettings), key: ","))
        menu.addItem(.separator())
        menu.addItem(item(L("Quit FrameRec"), #selector(quit), key: "q"))
    }

    private func headerTitle(for state: RecordingState) -> String {
        switch state {
        case .idle:
            return L("Ready")
        case .preparing:
            return L("Preparing…")
        case .countingDown(let remaining):
            return String(format: L("Starting in %d…"), remaining)
        case .recording:
            return L("Recording") + " " + environment.elapsed.clockString
        case .paused:
            return L("Paused at") + " " + environment.elapsed.clockString
        case .stopping, .finalizing:
            return L("Writing file…")
        case .finished:
            return L("Saved")
        case .failed(let error):
            return L("Failed:") + " " + error.shortDescription
        }
    }

    private func recordMenu() -> NSMenuItem {
        let root = NSMenuItem(title: L("Record"), action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: L("Record"))

        let displayHeader = NSMenuItem(title: L("Displays"), action: nil, keyEquivalent: "")
        displayHeader.isEnabled = false
        submenu.addItem(displayHeader)
        if displays.isEmpty {
            let empty = NSMenuItem(title: L("No displays available"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        }
        for display in displays {
            let title = display.isMain ? "\(display.localizedName) " + L("(Main)") : display.localizedName
            let entry = NSMenuItem(title: "\(title) — \(display.pixelSize)", action: #selector(recordDisplay(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = display.id.rawValue as NSNumber
            submenu.addItem(entry)
        }

        submenu.addItem(.separator())
        let windowHeader = NSMenuItem(title: L("Windows"), action: nil, keyEquivalent: "")
        windowHeader.isEnabled = false
        submenu.addItem(windowHeader)
        if windows.isEmpty {
            let empty = NSMenuItem(title: L("No windows available"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        }
        for window in windows.prefix(20) {
            let label = window.title.isEmpty ? window.applicationName : "\(window.applicationName) — \(window.title)"
            let entry = NSMenuItem(title: label, action: #selector(recordWindow(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = window.id.rawValue as NSNumber
            entry.toolTip = window.applicationName
            submenu.addItem(entry)
        }

        root.submenu = submenu
        return root
    }

    private func item(_ title: String, _ action: Selector, key: String) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
        entry.target = self
        return entry
    }

    /// Refreshes in the background; the rebuilt menu shows the result on the
    /// next open. Blocking the main thread here would make the menu feel dead.
    private func enumerateSources() {
        guard !isEnumerating else { return }
        isEnumerating = true
        Task {
            var newDisplays: [DisplayDescriptor] = []
            var newWindows: [WindowDescriptor] = []
            do {
                newDisplays = try await ScreenContentCatalog.displays()
                newWindows = try await ScreenContentCatalog.windows()
            } catch {
                // Usually a missing screen-recording grant; the onboarding flow
                // owns that explanation, the menu just stays empty.
            }
            await MainActor.run {
                self.displays = newDisplays
                self.windows = newWindows.filter { $0.applicationName != "FrameRec" }
                self.isEnumerating = false
            }
        }
    }

    // MARK: - Actions

    @objc private func pause() { onPause?() }
    @objc private func resume() { onResume?() }
    @objc private func stop() { onStop?() }
    @objc private func cancel() { onCancel?() }
    @objc private func recordRegion() { onRegion?() }
    @objc private func openFolder() { onOpenFolder?() }
    @objc private func showHistory() { onHistory?() }
    @objc private func showSettings() { onSettings?() }
    @objc private func quit() { onQuit?() }

    @objc private func recordDisplay(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? NSNumber else { return }
        onRecord?(.display(DisplayIdentifier(rawValue: raw.uint32Value)))
    }

    @objc private func recordWindow(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? NSNumber else { return }
        onRecord?(.window(WindowIdentifier(rawValue: raw.uint32Value)))
    }
}
