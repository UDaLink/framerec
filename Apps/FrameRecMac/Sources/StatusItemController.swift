import AppKit
import FrameRecCore
import FrameRecCapture
import FrameRecSystem

/// What the menu needs to know about the camera, without owning any of it.
struct CameraMenuContext {
    var isAvailable: Bool = false
    var isSupported: Bool = true
    var isOn: Bool = false
    var layout: CameraLayoutMode = .circle
    var settings: CameraSettings = .default
}

/// The menu bar item is the app's front door, so it is hand-written AppKit.
/// Rebuilding the menu on every open keeps "which windows exist right now"
/// honest without polling ScreenCaptureKit on a timer.
///
/// There are deliberately no key equivalents in this menu. The app menu has
/// only the two macOS conventions: ⌘, and ⌘Q.
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let environment = AppEnvironment.shared
    private let statusItem: NSStatusItem
    private let menu = NSMenu()
    private var clockTimer: Timer?
    private var displays: [DisplayDescriptor] = []
    private var windows: [WindowDescriptor] = []
    private var isEnumerating = false
    private var camera = CameraMenuContext()
    private weak var systemAudioItem: NSMenuItem?
    private weak var microphoneAudioItem: NSMenuItem?

    /// Called before the menu is rebuilt, so the owner can refresh state that
    /// changes lazily (camera discovery is the reason this exists).
    var onMenuWillOpen: (() -> Void)?
    var onRecord: ((CaptureSource) -> Void)?
    var onRecordCamera: ((CameraLayoutMode) -> Void)?
    var onToggleCamera: (() -> Void)?
    var onCameraLayoutChange: ((CameraLayoutChange) -> Void)?
    var onToggleSystemAudio: (() -> Void)?
    var onToggleMicrophone: (() -> Void)?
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

    func updateCamera(_ context: CameraMenuContext) {
        camera = context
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
        onMenuWillOpen?()
        rebuild()
        enumerateSources()
    }

    private func rebuild() {
        menu.removeAllItems()
        systemAudioItem = nil
        microphoneAudioItem = nil
        let state = environment.state

        let header = NSMenuItem(title: headerTitle(for: state), action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())

        if state.isActive {
            if state == .recording {
                menu.addItem(item(L("Pause Recording"), #selector(pause)))
            } else if state == .paused {
                menu.addItem(item(L("Resume Recording"), #selector(resume)))
            }
            menu.addItem(item(L("Stop Recording"), #selector(stop)))
            menu.addItem(item(L("Cancel Recording"), #selector(cancel)))
            menu.addItem(.separator())
            menu.addItem(cameraToggleItem(for: state))
            menu.addItem(cameraLayoutMenu())
            addAudioItems()
        } else {
            // Recording is the product; camera layouts are secondary. Put the
            // primary recording actions first so the first click lands on them.
            menu.addItem(recordMenu())
            menu.addItem(item(L("Record Region"), #selector(recordRegion)))
            menu.addItem(.separator())
            menu.addItem(recordCameraMenu())
            menu.addItem(cameraLayoutMenu())
            addAudioItems()
        }

        menu.addItem(.separator())
        menu.addItem(item(L("Recordings Folder"), #selector(openFolder)))
        menu.addItem(item(L("History"), #selector(showHistory)))
        menu.addItem(item(L("Settings"), #selector(showSettings)))
        menu.addItem(.separator())
        menu.addItem(item(L("Quit FrameRec"), #selector(quit)))
    }

    private func headerTitle(for state: RecordingState) -> String {
        switch state {
        case .idle:
            return L("Ready")
        case .preparing:
            return L("Preparing")
        case .countingDown(let remaining):
            return String(format: L("Starting in %d"), remaining)
        case .recording:
            return L("Recording") + " " + environment.elapsed.clockString
        case .paused:
            return L("Paused at") + " " + environment.elapsed.clockString
        case .stopping, .finalizing:
            return L("Writing file")
        case .finished:
            return L("Saved")
        case .failed(let error):
            return L("Failed:") + " " + error.shortDescription
        }
    }

    // MARK: - Audio menu

    /// System audio and microphone live directly below the camera block, in the
    /// same place whether or not a take is running. The titles are actions, so
    /// the next click is always the one the user expects.
    private func addAudioItems() {
        let system = item("", #selector(toggleSystemAudio))
        system.toolTip = L("Toggles system audio in the current recording, or the default for the next one.")
        systemAudioItem = system
        menu.addItem(system)

        let microphone = item("", #selector(toggleMicrophone))
        microphone.toolTip = L("Toggles the microphone in the current recording, or the default for the next one.")
        microphoneAudioItem = microphone
        menu.addItem(microphone)

        refreshAudioItems()
    }

    /// Updates the two audio rows without rebuilding the menu. The checkmark is
    /// the authoritative on/off signal; the title stays an action, so a click
    /// never leaves the user guessing what the next click will do.
    func refreshAudioItems() {
        let systemEnabled = environment.isSystemAudioEnabled
        systemAudioItem?.title = systemEnabled ? L("Close System Audio") : L("Open System Audio")
        systemAudioItem?.state = systemEnabled ? .on : .off

        let microphoneEnabled = environment.isMicrophoneEnabled
        microphoneAudioItem?.title = microphoneEnabled ? L("Close Microphone") : L("Open Microphone")
        microphoneAudioItem?.state = microphoneEnabled ? .on : .off
    }

    // MARK: - Camera menu

    private func recordCameraMenu() -> NSMenuItem {
        let root = NSMenuItem(title: L("Record Camera"), action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: L("Record Camera"))

        for mode in [CameraLayoutMode.fullScreen, .circle, .rectangle] {
            let entry = item(cameraTitle(for: mode), #selector(recordCamera(_:)))
            entry.representedObject = mode.rawValue
            submenu.addItem(entry)
        }
        if !camera.isAvailable {
            submenu.addItem(.separator())
            let note = NSMenuItem(title: L("No camera detected — clicking will ask for permission"), action: nil, keyEquivalent: "")
            note.isEnabled = false
            submenu.addItem(note)
        }
        root.submenu = submenu
        return root
    }

    private func cameraToggleItem(for state: RecordingState) -> NSMenuItem {
        let title: String
        if !camera.isSupported {
            title = L("Open Camera")
        } else {
            title = camera.isOn ? L("Close Camera") : L("Open Camera")
        }
        let entry = item(title, #selector(toggleCamera))
        let canToggle: Bool
        switch state {
        case .preparing, .countingDown, .recording, .paused: canToggle = true
        default: canToggle = false
        }
        entry.isEnabled = canToggle && camera.isSupported
        if !camera.isSupported {
            entry.toolTip = L("Window recordings cannot include the camera overlay.")
        } else if !camera.isAvailable {
            entry.toolTip = L("No camera detected.")
        }
        return entry
    }

    private func cameraLayoutMenu() -> NSMenuItem {
        let root = NSMenuItem(title: L("Camera Layout"), action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: L("Camera Layout"))

        let layoutHeader = NSMenuItem(title: L("Layout"), action: nil, keyEquivalent: "")
        layoutHeader.isEnabled = false
        submenu.addItem(layoutHeader)
        for mode in CameraLayoutMode.allCases {
            let entry = item(cameraTitle(for: mode), #selector(selectCameraLayout(_:)))
            entry.representedObject = mode.rawValue
            entry.state = camera.layout == mode ? .on : .off
            submenu.addItem(entry)
        }

        submenu.addItem(.separator())
        let sizeHeader = NSMenuItem(title: L("Size"), action: nil, keyEquivalent: "")
        sizeHeader.isEnabled = false
        submenu.addItem(sizeHeader)

        let sizeEnabled = camera.layout != .fullScreen
        for preset in [CameraSizePreset.small, .medium, .large] {
            let entry = item(sizeTitle(for: preset), #selector(selectCameraSize(_:)))
            entry.representedObject = preset.rawValue
            entry.isEnabled = sizeEnabled
            entry.state = camera.settings.matches(preset, layout: camera.layout) ? .on : .off
            submenu.addItem(entry)
        }
        let custom = item(customSizeTitle(), #selector(selectCameraSize(_:)))
        custom.representedObject = CameraSizePreset.custom.rawValue
        custom.isEnabled = sizeEnabled
        if sizeEnabled, let ratio = camera.settings.sizeRatio(for: camera.layout) {
            let matchesPreset = [CameraSizePreset.small, .medium, .large]
                .contains { camera.settings.matches($0, layout: camera.layout) }
            custom.state = matchesPreset ? .off : .on
            custom.toolTip = String(format: L("Current: %d%%"), Int((ratio * 100).rounded()))
        }
        submenu.addItem(custom)

        submenu.addItem(.separator())
        let aspectHeader = NSMenuItem(title: L("Rectangle Aspect"), action: nil, keyEquivalent: "")
        aspectHeader.isEnabled = false
        submenu.addItem(aspectHeader)
        for aspect in CameraAspectRatio.allCases {
            let entry = item(L(aspect.displayName), #selector(selectCameraAspect(_:)))
            entry.representedObject = aspect.rawValue
            entry.state = camera.settings.rectangleAspect == aspect ? .on : .off
            entry.isEnabled = camera.layout == .rectangle
            submenu.addItem(entry)
        }

        root.submenu = submenu
        return root
    }

    private func cameraTitle(for mode: CameraLayoutMode) -> String {
        switch mode {
        case .fullScreen: return L("Full Screen Camera")
        case .circle: return L("Corner Circle")
        case .rectangle: return L("Rectangle Window")
        }
    }

    private func sizeTitle(for preset: CameraSizePreset) -> String {
        switch preset {
        case .small: return L("Small")
        case .medium: return L("Medium")
        case .large: return L("Large")
        case .custom: return L("Custom Size")
        }
    }

    private func customSizeTitle() -> String {
        guard let ratio = camera.settings.sizeRatio(for: camera.layout) else { return L("Custom Size") }
        return String(format: L("Custom Size (%d%%)"), Int((ratio * 100).rounded()))
    }

    // MARK: - Record menu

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

    /// Every menu item in FrameRec is text-only. The `keyEquivalent` parameter
    /// is intentionally absent so a shortcut cannot creep back in.
    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let entry = NSMenuItem(title: title, action: action, keyEquivalent: "")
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
    @objc private func toggleCamera() { onToggleCamera?() }
    @objc private func toggleSystemAudio() { onToggleSystemAudio?() }
    @objc private func toggleMicrophone() { onToggleMicrophone?() }

    @objc private func recordDisplay(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? NSNumber else { return }
        onRecord?(.display(DisplayIdentifier(rawValue: raw.uint32Value)))
    }

    @objc private func recordWindow(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? NSNumber else { return }
        onRecord?(.window(WindowIdentifier(rawValue: raw.uint32Value)))
    }

    @objc private func recordCamera(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = CameraLayoutMode(rawValue: raw) else { return }
        onRecordCamera?(mode)
    }

    @objc private func selectCameraLayout(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = CameraLayoutMode(rawValue: raw) else { return }
        onCameraLayoutChange?(.layout(mode))
    }

    @objc private func selectCameraSize(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let preset = CameraSizePreset(rawValue: raw) else { return }
        if preset == .custom {
            promptCustomSize()
        } else {
            onCameraLayoutChange?(.size(preset))
        }
    }

    @objc private func selectCameraAspect(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let aspect = CameraAspectRatio(rawValue: raw) else { return }
        onCameraLayoutChange?(.aspect(aspect))
    }

    private func promptCustomSize() {
        guard camera.layout != .fullScreen else { return }
        let isCircle = camera.layout == .circle
        let alert = NSAlert()
        alert.messageText = isCircle ? L("Circle size") : L("Rectangle width")
        alert.informativeText = isCircle
            ? L("Enter a percentage of the screen height.")
            : L("Enter a percentage of the screen width.")
        alert.addButton(withTitle: L("Apply"))
        alert.addButton(withTitle: L("Cancel"))
        let current = camera.settings.sizeRatio(for: camera.layout) ?? 0.18
        let field = NSTextField(string: "\(Int((current * 100).rounded()))")
        field.frame = NSRect(x: 0, y: 0, width: 120, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let value = (Double(field.stringValue) ?? (current * 100)) / 100
        let clamped = min(0.60, max(0.06, value))
        onCameraLayoutChange?(.customSize(clamped))
    }
}
