import AppKit
import SwiftUI
import FrameRecCore
import FrameRecEngine
import FrameRecRender
import FrameRecSystem
import FrameRecDesignSystem
import FrameRecFeatures

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let environment = AppEnvironment.shared
    private let statusItem = StatusItemController()
    private let hud = RecordingHUD()
    private let countdown = CountdownOverlay()
    private let regionOverlay = RegionSelectionOverlay()

    private var settingsWindow: NSWindow?
    private var historyWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var isStarting = false

    // MARK: - Lifecycle

    func applicationDidFinishLaunching(_ notification: Notification) {
        wireStatusItem()
        wireEnvironment()
        registerHotKeys()

        environment.settingsStore.onChange = { [weak self] settings in
            Task { @MainActor in self?.applySettings(settings) }
        }

        let recovered = environment.recoverInterruptedSessions()
        if recovered > 0 {
            NSLog("[FrameRec] Recovered %d interrupted recording(s)", recovered)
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
        statusItem.onRegion = { [weak self] in self?.selectRegion() }
        statusItem.onPause = { [weak self] in
            self?.environment.pause()
            self?.hud.update(state: .paused, statistics: .zero, elapsed: self?.environment.elapsed ?? .zero)
        }
        statusItem.onResume = { [weak self] in
            guard let self else { return }
            self.environment.resume()
            self.hud.update(state: .recording, statistics: self.environment.statistics, elapsed: self.environment.elapsed)
        }
        statusItem.onStop = { [weak self] in self?.stopRecording() }
        statusItem.onCancel = { [weak self] in
            guard let self else { return }
            Task {
                await self.environment.cancel()
                self.hud.hide()
            }
        }
        statusItem.onOpenFolder = { [weak self] in
            guard let self else { return }
            try? FileManager.default.createDirectory(at: self.environment.recordingsDirectory, withIntermediateDirectories: true)
            NSWorkspace.shared.open(self.environment.recordingsDirectory)
        }
        statusItem.onHistory = { [weak self] in self?.showHistory() }
        statusItem.onSettings = { [weak self] in self?.showSettings() }
        statusItem.onQuit = { NSApp.terminate(nil) }
    }

    private func wireEnvironment() {
        environment.onStateChange = { [weak self] state in
            guard let self else { return }
            self.statusItem.update(for: state)
            self.hud.update(state: state, statistics: self.environment.statistics, elapsed: self.environment.elapsed)
            switch state {
            case .finished(let artifact):
                if self.environment.settings.playsFeedbackSounds { Sound.stop() }
                if self.environment.settings.showsHUD {
                    self.hud.showSaved(url: artifact.shareableURL)
                }
            case .failed(let error):
                if self.environment.settings.playsFeedbackSounds { Sound.warn() }
                self.hud.showError(error.shortDescription)
                if !error.isPermissionIssue {
                    Alerts.error(error.localizedDescription, title: L("Recording failed"))
                }
            case .recording:
                if self.environment.settings.showsHUD { self.hud.show() }
            default:
                break
            }
        }

        environment.onStatistics = { [weak self] stats in
            guard let self else { return }
            self.hud.update(state: self.environment.state, statistics: stats, elapsed: self.environment.elapsed)
        }

        environment.onCompositionProgress = { [weak self] _, progress in
            self?.hud.showComposing(progress: progress)
        }

        environment.onCompositionFinished = { [weak self] artifact in
            guard let self else { return }
            if self.environment.settings.playsFeedbackSounds { Sound.stop() }
            self.hud.showSaved(url: artifact.composedVideoURL ?? artifact.shareableURL)
        }

        environment.onWarning = { [weak self] message in
            guard let self else { return }
            self.hud.showError(message)
        }
    }

    private func applySettings(_ settings: AppSettings) {
        registerHotKeys()
        if !settings.launchAtLogin, LaunchAtLogin.isEnabled {
            LaunchAtLogin.setEnabled(false)
        }
    }

    // MARK: - Hot keys

    private func registerHotKeys() {
        let center = HotKeyCenter.shared
        center.unregisterAll()
        let bindings = environment.settings.hotKeys
        guard bindings.enabled else { return }

        center.register(bindings.recordToggle) { [weak self] in
            Task { @MainActor in self?.toggleRecording() }
        }
        center.register(bindings.pauseResume) { [weak self] in
            Task { @MainActor in self?.togglePause() }
        }
        center.register(bindings.cancelRecording) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                await self.environment.cancel()
                self.hud.hide()
            }
        }
        center.register(bindings.regionCapture) { [weak self] in
            Task { @MainActor in self?.selectRegion() }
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

    private func startRecording(source: CaptureSource) {
        guard !isStarting, !environment.state.isActive else { return }
        isStarting = true

        Task {
            defer { isStarting = false }

            if environment.permissions.status(of: .screenRecording) != .granted {
                let result = await environment.permissions.request(.screenRecording)
                guard result == .granted else {
                    presentScreenRecordingHelp()
                    return
                }
            }

            let seconds = environment.settings.countdownSeconds
            if seconds > 0 {
                await countdown.run(seconds: seconds)
            }

            do {
                try await environment.start(source: source)
                if environment.settings.playsFeedbackSounds { Sound.start() }
            } catch {
                let message = (error as? FrameRecError)?.localizedDescription ?? error.localizedDescription
                if let recError = error as? FrameRecError, recError.isPermissionIssue {
                    presentScreenRecordingHelp()
                } else {
                    Alerts.error(message, title: L("Could not start recording"))
                }
            }
        }
    }

    private func stopRecording() {
        // The .finished state handler owns the HUD and the sound; stop() only has
        // to close the file.
        Task { _ = await environment.stop() }
    }

    private func presentScreenRecordingHelp() {
        environment.permissions.openSystemSettings(for: .screenRecording)
        Alerts.info(
            L("Enable FrameRec under Privacy & Security → Screen Recording, then quit and reopen FrameRec. macOS applies the change only to a fresh launch of the app."),
            title: L("Screen Recording permission needed")
        )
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
                onExportGIF: { [weak self] artifact in self?.environment.exportGIF(artifact: artifact) },
                onCompose: { [weak self] artifact in self?.environment.recompose(artifact: artifact) }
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
                self.registerHotKeys()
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
        window.center()
        return window
    }

    private func present(_ window: NSWindow?) {
        guard let window else { return }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
