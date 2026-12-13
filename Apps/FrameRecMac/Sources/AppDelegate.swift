import AppKit
import SwiftUI
import FrameRecCore
import FrameRecEngine
import FrameRecRender
import FrameRecCamera
import FrameRecSystem
import FrameRecDesignSystem
import FrameRecFeatures

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let environment = AppEnvironment.shared
    private let statusItem = StatusItemController()
    private let hud = RecordingHUD()
    private let countdown = CountdownOverlay()
    private let regionOverlay = RegionSelectionOverlay()
    private let camera = CameraWindowController()
    private let mainMenu = MainMenuController()

    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var isStarting = false
    private var activeSource: CaptureSource?
    private var cameraLayout: CameraLayoutMode = .circle
    private var cameraClock: Timer?

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        mainMenu.install(
            onSettings: { [weak self] in self?.showSettings() },
            onRecordRegion: { [weak self] in self?.selectRegion() },
            onOpenFolder: { [weak self] in self?.openRecordingsFolder() },
            onHistory: { [weak self] in self?.showHistory() }
        )
        cameraLayout = environment.settings.camera.defaultLayout
        wireStatusItem()
        wireEnvironment()
        wireCamera()

        environment.settingsStore.onChange = { [weak self] settings in
            Task { @MainActor in self?.applySettings(settings) }
        }

        let recovered = environment.recoverInterruptedSessions()
        if recovered > 0 {
            NSLog("[FrameRec] Recovered %d interrupted recording(s)", recovered)
        }

        // ScreenCaptureKit is the authority on whether capture will work; the
        // CoreGraphics preflight disagrees on recent macOS versions. Probing once
        // at launch keeps the source menu and the start guard honest.
        Task { [weak self] in
            _ = await self?.environment.permissions.verifyScreenRecordingAccess()
        }

        if !environment.settings.hasCompletedOnboarding {
            showOnboarding()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard environment.state.isActive else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = L("A recording is still running.")
        alert.informativeText = L("Stop the recording before quitting so the file is written correctly.")
        alert.addButton(withTitle: L("Stop and Quit"))
        alert.addButton(withTitle: L("Keep Recording"))
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }

        Task {
            _ = await environment.stop()
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    // MARK: - Wiring

    private func wireStatusItem() {
        statusItem.onRecord = { [weak self] source in self?.startRecording(source: source) }
        statusItem.onRecordCamera = { [weak self] layout in self?.startCameraRecording(layout: layout) }
        statusItem.onToggleCamera = { [weak self] in self?.toggleCamera() }
        statusItem.onCameraLayoutChange = { [weak self] change in self?.applyCameraLayout(change) }
        statusItem.onToggleSystemAudio = { [weak self] in self?.toggleSystemAudio() }
        statusItem.onToggleMicrophone = { [weak self] in self?.toggleMicrophone() }
        statusItem.onRegion = { [weak self] in self?.selectRegion() }
        statusItem.onPause = { [weak self] in
            self?.environment.pause()
            self?.hud.update(state: .paused, statistics: .zero, elapsed: self?.environment.elapsed ?? .zero)
            self?.refreshCameraControls()
        }
        statusItem.onResume = { [weak self] in
            guard let self else { return }
            self.environment.resume()
            self.hud.update(state: .recording, statistics: self.environment.statistics, elapsed: self.environment.elapsed)
            self.refreshCameraControls()
        }
        statusItem.onStop = { [weak self] in self?.stopRecording() }
        statusItem.onCancel = { [weak self] in
            guard let self else { return }
            Task {
                await self.environment.cancel()
                self.hud.hide()
            }
        }
        statusItem.onOpenFolder = { [weak self] in self?.openRecordingsFolder() }
        statusItem.onHistory = { [weak self] in self?.showHistory() }
        statusItem.onSettings = { [weak self] in self?.showSettings() }
        statusItem.onQuit = { NSApp.terminate(nil) }
        statusItem.onMenuWillOpen = { [weak self] in self?.refreshCameraMenu() }
    }

    private func wireCamera() {
        camera.onStopRecording = { [weak self] in self?.stopRecording() }
        camera.onTogglePause = { [weak self] in
            self?.togglePause()
            self?.refreshCameraControls()
        }
        camera.onCloseCamera = { [weak self] in self?.closeCamera() }
        camera.onLayoutChanged = { [weak self] mode, ratio in
            guard let self else { return }
            self.environment.settingsStore.mutate { settings in
                if mode == .circle {
                    settings.camera.circleDiameterRatio = ratio
                } else if mode == .rectangle {
                    settings.camera.rectangleWidthRatio = ratio
                }
            }
            self.cameraLayout = mode
            self.refreshCameraMenu()
        }
        camera.onError = { [weak self] message in
            self?.environment.onWarning?(message)
        }
    }

    private func wireEnvironment() {
        environment.onStateChange = { [weak self] state in
            guard let self else { return }
            self.statusItem.update(for: state)
            self.hud.update(state: state, statistics: self.environment.statistics, elapsed: self.environment.elapsed)
            switch state {
            case .finished(let artifact):
                self.finishCameraForTake()
                if self.environment.settings.playsFeedbackSounds { Sound.stop() }
                if self.environment.settings.showsHUD {
                    self.hud.showSaved(url: artifact.shareableURL)
                }
            case .failed(let error):
                self.finishCameraForTake()
                if self.environment.settings.playsFeedbackSounds { Sound.warn() }
                self.hud.showError(error.shortDescription)
                if !error.isPermissionIssue {
                    Alerts.error(error.localizedDescription, title: L("Recording failed"))
                }
            case .idle:
                self.finishCameraForTake()
            case .recording:
                if self.environment.settings.showsHUD { self.hud.show() }
                self.refreshCameraControls()
            case .paused, .stopping, .finalizing:
                self.refreshCameraControls()
            default:
                break
            }
            self.refreshCameraMenu()
            self.startCameraClockIfNeeded()
        }

        environment.onStatistics = { [weak self] stats in
            guard let self else { return }
            self.hud.update(state: self.environment.state, statistics: stats, elapsed: self.environment.elapsed)
        }

        environment.onAudioStateChange = { [weak self] in
            guard let self else { return }
            self.statusItem.refreshAudioItems()
            self.statusItem.update(for: self.environment.state)
        }

        environment.onWarning = { [weak self] message in
            guard let self else { return }
            self.hud.showError(message)
        }
    }

    private func applySettings(_ settings: AppSettings) {
        if !settings.launchAtLogin, LaunchAtLogin.isEnabled {
            LaunchAtLogin.setEnabled(false)
        }
        if !environment.state.isActive {
            cameraLayout = settings.camera.defaultLayout
        }
        if camera.isVisible {
            camera.apply(settings: settings.camera)
        }
        environment.reconcileAudioSettings(settings.audio)
        refreshCameraMenu()
    }

    private func toggleSystemAudio() {
        environment.setSystemAudioEnabled(!environment.isSystemAudioEnabled)
    }

    private func toggleMicrophone() {
        // Turning off is a local, synchronous operation. Turning on may need a
        // permission prompt, so only that path is asynchronous.
        if environment.isMicrophoneEnabled {
            environment.disableMicrophoneLocally()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.environment.setMicrophoneEnabled(true)
            } catch {
                Alerts.error(error.localizedDescription, title: L("Microphone unavailable"))
            }
        }
    }

    // MARK: - Camera

    private func startCameraRecording(layout: CameraLayoutMode) {
        guard !isStarting, !environment.state.isActive else { return }
        cameraLayout = layout

        Task {
            guard await ensureCameraReady() else { return }
            guard let target = cameraTarget(for: .display(DisplayIdentifier(rawValue: CGMainDisplayID()))) else { return }
            do {
                try await camera.show(
                    layout: layout,
                    in: target.area,
                    on: target.screen,
                    settings: environment.settings.effectiveCameraSettings,
                    isRecording: false,
                    isPaused: false,
                    elapsed: .zero
                )
            } catch {
                presentCameraError(error)
                return
            }
            startCameraClockIfNeeded()
            refreshCameraMenu()
            startRecording(source: .display(DisplayIdentifier(rawValue: CGMainDisplayID())), cameraAlreadyVisible: true)
        }
    }

    private func ensureCameraReady() async -> Bool {
        let status = environment.permissions.status(of: .camera)
        if status != .granted {
            let result = await environment.permissions.request(.camera)
            guard result == .granted else {
                presentPermissionHelp(for: .camera)
                return false
            }
        }
        guard !environment.catalog.cameras().isEmpty else {
            Alerts.error(
                L("No camera was found. Connect a camera and try again."),
                title: L("Camera unavailable")
            )
            return false
        }
        return true
    }

    private func toggleCamera() {
        guard environment.state.isActive else { return }
        if camera.isVisible {
            closeCamera()
            return
        }
        guard let source = activeSource, let target = cameraTarget(for: source) else {
            Alerts.error(
                L("Window recordings cannot include the camera overlay. Record a display or a region instead."),
                title: L("Camera unavailable for this recording")
            )
            return
        }

        Task {
            guard await ensureCameraReady() else { return }
            do {
                try await camera.show(
                    layout: cameraLayout,
                    in: target.area,
                    on: target.screen,
                    settings: environment.settings.effectiveCameraSettings,
                    isRecording: environment.state == .recording || environment.state == .paused,
                    isPaused: environment.state == .paused,
                    elapsed: environment.elapsed
                )
            } catch {
                presentCameraError(error)
                return
            }
            startCameraClockIfNeeded()
            refreshCameraMenu()
        }
    }

    private func closeCamera() {
        guard camera.isVisible else { return }
        camera.hide()
        stopCameraClock()
        refreshCameraMenu()
    }

    private func finishCameraForTake() {
        if camera.isVisible { camera.hide() }
        stopCameraClock()
        activeSource = nil
        refreshCameraMenu()
    }

    private func presentCameraError(_ error: Error) {
        if case .permissionDenied(let kind) = (error as? FrameRecError ?? .cameraUnavailable(error.localizedDescription)) {
            presentPermissionHelp(for: kind)
        } else {
            Alerts.error(error.localizedDescription, title: L("Could not start camera"))
        }
    }

    private func applyCameraLayout(_ change: CameraLayoutChange) {
        var settings = environment.settings.camera
        let layout = camera.isVisible ? camera.layout : cameraLayout

        switch change {
        case .layout(let mode):
            cameraLayout = mode
            settings.defaultLayout = mode
        case .size(let preset):
            settings.apply(preset, layout: layout)
        case .customSize(let ratio):
            if layout == .circle {
                settings.circleDiameterRatio = min(0.60, max(0.06, ratio))
            } else if layout == .rectangle {
                settings.rectangleWidthRatio = min(0.90, max(0.08, ratio))
            }
        case .aspect(let aspect):
            settings.rectangleAspect = aspect
        }

        environment.settingsStore.mutate { $0.camera = settings }

        if camera.isVisible, let target = cameraTarget(for: activeSource) {
            if case .layout(let mode) = change {
                camera.update(layout: mode, in: target.area, on: target.screen, settings: settings)
            } else {
                camera.apply(settings: settings)
                if case .size = change {
                    camera.resizeToCurrentSettings()
                } else if case .customSize = change {
                    camera.resizeToCurrentSettings()
                } else if case .aspect = change, camera.layout == .rectangle {
                    camera.resizeToCurrentSettings()
                }
            }
        }
        refreshCameraMenu()
    }

    private func refreshCameraMenu() {
        let supported: Bool
        if let source = activeSource, case .window = source {
            supported = false
        } else {
            supported = true
        }
        statusItem.updateCamera(CameraMenuContext(
            isAvailable: !environment.catalog.cameras().isEmpty,
            isSupported: supported,
            isOn: camera.isVisible,
            layout: camera.isVisible ? camera.layout : cameraLayout,
            settings: environment.settings.camera
        ))
    }

    private func refreshCameraControls() {
        guard camera.isVisible else { return }
        let state = environment.state
        camera.updateRecording(
            isRecording: state == .recording || state == .paused,
            isPaused: state == .paused,
            elapsed: environment.elapsed
        )
    }

    private func startCameraClockIfNeeded() {
        guard camera.isVisible else {
            stopCameraClock()
            return
        }
        guard cameraClock == nil else { return }
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshCameraControls() }
        }
        RunLoop.main.add(timer, forMode: .common)
        cameraClock = timer
    }

    private func stopCameraClock() {
        cameraClock?.invalidate()
        cameraClock = nil
    }

    /// The screen and the rectangle inside it that the camera must stay within.
    /// A window recording has no rectangle because the camera cannot be part of
    /// a window-only capture.
    private func cameraTarget(for source: CaptureSource?) -> (screen: NSScreen, area: PixelRect)? {
        guard let source else { return nil }
        switch source {
        case .display(let identifier):
            guard let screen = screen(for: identifier) else { return nil }
            return (
                screen,
                PixelRect(
                    x: Double(screen.frame.minX),
                    y: Double(screen.frame.minY),
                    width: Int(screen.frame.width.rounded()),
                    height: Int(screen.frame.height.rounded())
                )
            )
        case .region(let selection):
            guard let screen = screen(for: selection.display) else { return nil }
            let frame = screen.frame
            let rect = selection.rect
            let appKitY = frame.minY + frame.height - CGFloat(rect.origin.y) - CGFloat(rect.size.height)
            return (
                screen,
                PixelRect(
                    x: Double(frame.minX) + rect.origin.x,
                    y: Double(appKitY),
                    width: rect.size.width,
                    height: rect.size.height
                )
            )
        case .window:
            return nil
        }
    }

    private func screen(for identifier: DisplayIdentifier) -> NSScreen? {
        NSScreen.screens.first {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == identifier.rawValue
        }
    }

    // MARK: - Recording flow

    private func toggleRecording() {
        if environment.state.isActive {
            stopRecording()
        } else {
            startRecording(source: defaultSource())
        }
    }

    private func togglePause() {
        switch environment.state {
        case .recording: environment.pause()
        case .paused: environment.resume()
        default: break
        }
    }

    /// "Record" with no explicit target means the display under the pointer,
    /// which is what people expect when they invoke the shortcut from another app.
    private func defaultSource() -> CaptureSource {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let id = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
        return .display(DisplayIdentifier(rawValue: id))
    }

    private func startRecording(source: CaptureSource, cameraAlreadyVisible: Bool = false) {
        guard !isStarting, !environment.state.isActive else { return }
        isStarting = true
        activeSource = source

        Task {
            defer { isStarting = false }

            if environment.permissions.status(of: .screenRecording) != .granted {
                _ = await environment.permissions.request(.screenRecording)
                // macOS shows its own consent prompt; the user needs a moment to
                // answer it. Poll briefly instead of slapping a second dialog on
                // top of the system one.
                if !(await waitForScreenRecordingGrant(within: 6)) {
                    // If macOS is showing its own consent dialog, stay quiet: two
                    // stacked explanations is worse than one native one.
                    if environment.permissions.screenRecordingPromptIsShowing {
                        if cameraAlreadyVisible { closeCamera() }
                        activeSource = nil
                        return
                    }
                    presentScreenRecordingHelp()
                    if cameraAlreadyVisible { closeCamera() }
                    activeSource = nil
                    return
                }
            }

            // Audio consent is per-device on macOS and is the only way to break
            // the "notDetermined" deadlock: the engine refuses to start without
            // it, and nothing else would ever ask.
            let settings = environment.settings
            if settings.audio.capturesMicrophone,
               environment.permissions.status(of: .microphone) == .notDetermined {
                _ = await environment.permissions.request(.microphone)
            }

            var cameraForThisTake = cameraAlreadyVisible
            if !cameraAlreadyVisible,
               settings.camera.autoOpenDuringRecording,
               let target = cameraTarget(for: source) {
                if await cameraReadyForAutoOpen() {
                    do {
                        try await camera.show(
                            layout: cameraLayout,
                            in: target.area,
                            on: target.screen,
                            settings: settings.effectiveCameraSettings,
                            isRecording: false,
                            isPaused: false,
                            elapsed: .zero
                        )
                        cameraForThisTake = true
                        startCameraClockIfNeeded()
                        refreshCameraMenu()
                    } catch {
                        environment.onWarning?(
                            String(format: L("Camera unavailable, recording without it: %@"), error.localizedDescription)
                        )
                    }
                } else {
                    environment.onWarning?(L("Camera unavailable, recording without it."))
                }
            }

            let seconds = environment.settings.countdownSeconds
            if seconds > 0 {
                await countdown.run(seconds: seconds)
            }

            do {
                try await environment.start(source: source)
                if environment.settings.playsFeedbackSounds { Sound.start() }
                startCameraClockIfNeeded()
                refreshCameraMenu()
                refreshCameraControls()
                returnFocusToPreviousApp()
            } catch {
                if cameraForThisTake, camera.isVisible {
                    closeCamera()
                }
                activeSource = nil
                let message = (error as? FrameRecError)?.localizedDescription ?? error.localizedDescription
                if case .permissionDenied(let kind) = (error as? FrameRecError ?? .captureFailed(error.localizedDescription)) {
                    presentPermissionHelp(for: kind)
                } else {
                    Alerts.error(message, title: L("Could not start recording"))
                }
            }
        }
    }

    private func cameraReadyForAutoOpen() async -> Bool {
        var status = environment.permissions.status(of: .camera)
        if status == .notDetermined {
            status = await environment.permissions.request(.camera)
        }
        return status == .granted && !environment.catalog.cameras().isEmpty
    }

    private func stopRecording() {
        // The .finished state handler owns the HUD and the sound; stop() only has
        // to close the file.
        Task {
            _ = await environment.stop()
            returnFocusToPreviousApp()
        }
    }

    /// Clicking the menu bar item makes FrameRec the active application. Handing
    /// focus back after a menu-driven start or stop is what the user wants
    /// anyway: they are about to work in another app.
    private func returnFocusToPreviousApp() {
        let hasVisibleWindow = [settingsWindow, historyWindow, onboardingWindow]
            .compactMap { $0 }
            .contains { $0.isVisible }
        guard !hasVisibleWindow else { return }
        // Deactivate rather than hide: hiding leaves the menu bar item as the
        // only way back, and a hidden app looks like it quit.
        NSApp.deactivate()
    }

    /// One explanation per permission: pointing someone at Screen Recording
    /// when the microphone was refused sends them on a pointless hunt.
    private func presentPermissionHelp(for kind: PermissionKind) {
        switch kind {
        case .screenRecording:
            presentScreenRecordingHelp()
        case .microphone, .camera, .accessibility:
            let name: String
            switch kind {
            case .microphone: name = L("Microphone")
            case .camera: name = L("Camera")
            default: name = L("Accessibility")
            }
            let wantsSettings = Alerts.confirm(
                String(format: L("Turn on %@ for FrameRec in System Settings → Privacy & Security, then try again."), name),
                title: String(format: L("%@ permission needed"), name),
                primary: L("Open System Settings"),
                secondary: "Later"
            )
            if wantsSettings { environment.permissions.openSystemSettings(for: kind) }
        }
    }

    private func presentScreenRecordingHelp() {
        // Offer the shortcut instead of yanking the user into System Settings
        // unprompted — and never stack this on top of the system's own prompt.
        let wantsSettings = Alerts.confirm(
            L("Turn on FrameRec in System Settings → Privacy & Security → Screen & System Audio Recording, then quit and reopen FrameRec. macOS only applies the change to a fresh launch of the app."),
            title: L("Screen Recording permission needed"),
            primary: L("Open System Settings"),
            secondary: "Later"
        )
        if wantsSettings {
            environment.permissions.openSystemSettings(for: .screenRecording)
        }
    }

    /// macOS delivers the grant asynchronously once the user answers its prompt,
    /// so give it a short window before declaring the attempt failed.
    private func waitForScreenRecordingGrant(within seconds: TimeInterval) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if environment.permissions.status(of: .screenRecording) == .granted { return true }
            try? await Task.sleep(nanoseconds: 300_000_000)
        }
        return environment.permissions.status(of: .screenRecording) == .granted
    }

    private func selectRegion() {
        guard !environment.state.isActive else { return }
        hud.hide()
        regionOverlay.present { [weak self] selection in
            guard let self, let selection else { return }
            self.startRecording(source: .region(selection))
        }
    }

    // MARK: - Windows

    private func showSettings() {
        if settingsWindow == nil {
            let model = SettingsModel(
                store: environment.settingsStore,
                catalog: environment.catalog,
                library: environment.library
            )
            let root = SettingsView(model: model, permissions: environment.permissions)
            let window = makeWindow(title: L("FrameRec Settings"), rootView: root, size: NSSize(width: 620, height: 640))
            settingsWindow = window
        }
        present(settingsWindow)
    }

    private func openRecordingsFolder() {
        try? FileManager.default.createDirectory(at: environment.recordingsDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(environment.recordingsDirectory)
    }

    private func showHistory() {
        if historyWindow == nil {
            let model = HistoryModel(
                root: environment.recordingsDirectory,
                library: environment.library,
                thumbnailLoader: { url in
                    await FrameRecExport.thumbnail(from: url)
                }
            )
            let root = HistoryView(
                model: model,
                onExportGIF: { [weak self] artifact in self?.environment.exportGIF(artifact: artifact) }
            )
            let window = makeWindow(title: L("FrameRec History"), rootView: root, size: NSSize(width: 720, height: 520))
            historyWindow = window
        }
        present(historyWindow)
    }

    private func showOnboarding() {
        if onboardingWindow == nil {
            let root = OnboardingView(permissions: environment.permissions) { [weak self] in
                guard let self else { return }
                self.environment.settingsStore.mutate { $0.hasCompletedOnboarding = true }
                self.onboardingWindow?.close()
                self.onboardingWindow = nil
            }
            let window = makeWindow(title: L("Welcome to FrameRec"), rootView: root, size: NSSize(width: 520, height: 440))
            window.styleMask = [.titled, .closable]
            onboardingWindow = window
        }
        present(onboardingWindow)
    }

    private func makeWindow<Content: View>(title: String, rootView: Content, size: NSSize) -> NSWindow {
        let controller = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: controller)
        window.title = title
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        if !window.isVisible { window.center() }
        // A status-menu action runs while the menu is still tracking. macOS
        // discards an activation request made inside that nested event loop, so
        // an accessory app can show a window that never becomes key and never
        // gets its own menu bar. Becoming a regular app for the lifetime of the
        // window fixes both; closing the last window returns to accessory.
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak window] in
            guard let window, window.isVisible else { return }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKey()
        }
    }

    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.updateActivationPolicy()
        }
    }

    private func updateActivationPolicy() {
        let hasVisibleWindow = [settingsWindow, historyWindow, onboardingWindow]
            .compactMap { $0 }
            .contains { $0.isVisible }
        NSApp.setActivationPolicy(hasVisibleWindow ? .regular : .accessory)
    }
}
