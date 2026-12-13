import Foundation
import AppKit
import FrameRecCore
import FrameRecEngine
import FrameRecCapture
import FrameRecAudio
import FrameRecEncoder
import FrameRecRender
import FrameRecSystem

/// Single owner of the recording pipeline and the settings that feed it.
///
/// The app shell never talks to `ScreenCaptureBackend` or `AssetWriterSink`
/// directly; it asks this object to start a take and listens for state. That is
/// the dependency-inversion seam that would let a Windows shell reuse everything
/// above `FrameRecPlatformMac`.
@MainActor
final class AppEnvironment {
    static let shared = AppEnvironment()

    let settingsStore = SettingsStore()
    let permissions: PermissionService = SystemPermissionService()
    let catalog: DeviceCatalog = SystemDeviceCatalog()
    let library = RecordingLibrary()

    private(set) var coordinator: RecordingCoordinator?

    var onStateChange: ((RecordingState) -> Void)?
    var onStatistics: ((RecordingStats) -> Void)?
    var onAudioStateChange: (() -> Void)?
    var onWarning: ((String) -> Void)?

    var settings: AppSettings { settingsStore.settings }
    var recordingsDirectory: URL { settings.recordingsDirectory }

    var state: RecordingState { coordinator?.state ?? .idle }
    var elapsed: FrameTimestamp { coordinator?.elapsed ?? .zero }
    var statistics: RecordingStats { coordinator?.statistics ?? .zero }

    private init() {}

    // MARK: - Recording

    func start(source: CaptureSource) async throws {
        guard coordinator == nil else { return }
        var configuration = settings.recordingConfiguration(for: source)
        configuration.output.directory = recordingsDirectory
        // The app shell owns the countdown overlay, so the coordinator must not
        // run a second invisible countdown on top of it.
        configuration.countdownSeconds = 0

        let dependencies = RecordingDependencies(
            makeCapture: { ScreenCaptureBackend() },
            makeSink: { _, layout in AssetWriterSink(outputURL: layout.partialVideoURL) },
            makeMicrophone: { MicrophoneSource() },
            permissions: permissions,
            recordingsRoot: recordingsDirectory
        )

        let coordinator = RecordingCoordinator(dependencies: dependencies)
        coordinator.onStateChange = { [weak self] state in
            Task { @MainActor in self?.handleStateChange(state) }
        }
        coordinator.onStatistics = { [weak self] stats in
            Task { @MainActor in self?.onStatistics?(stats) }
        }
        coordinator.onWarning = { [weak self] message in
            FrameRecLog.write("warning: \(message)")
            Task { @MainActor in self?.onWarning?(message) }
        }

        self.coordinator = coordinator
        try await coordinator.start(configuration: configuration)
    }

    func pause() { coordinator?.pause() }
    func resume() { coordinator?.resume() }

    @discardableResult
    func stop() async -> RecordingArtifact? {
        guard let coordinator else { return nil }
        do {
            return try await coordinator.stop()
        } catch FrameRecError.cancelled {
            // A stop before the first frame is a cancelled take, not a failure.
            return nil
        } catch {
            onWarning?(error.localizedDescription)
            return nil
        }
    }

    func cancel() async {
        guard let coordinator else { return }
        await coordinator.cancel()
        self.coordinator = nil
        onStateChange?(.idle)
    }

    private func handleStateChange(_ state: RecordingState) {
        FrameRecLog.write("state -> \(state)")
        onStateChange?(state)
        guard case .finished = state else { return }
        coordinator = nil
    }

    // MARK: - Live audio

    /// What the menu should show. While a take is live this is the pipeline's
    /// gate, not the settings default, because the two can differ.
    var isSystemAudioEnabled: Bool {
        coordinator?.isSystemAudioEnabled ?? settings.audio.capturesSystemAudio
    }

    var isMicrophoneEnabled: Bool {
        coordinator?.isMicrophoneEnabled ?? settings.audio.capturesMicrophone
    }

    func setSystemAudioEnabled(_ enabled: Bool) {
        settingsStore.mutate { $0.audio.capturesSystemAudio = enabled }
        coordinator?.setSystemAudioEnabled(enabled)
        onAudioStateChange?()
    }

    /// Reconciles a settings edit (Settings window, preset, migration) with a
    /// take that is already live. The menu is not the only writer of
    /// `AppSettings.audio`; without this, changing the toggle in Settings would
    /// look applied while the pipeline kept its old gate.
    func reconcileAudioSettings(_ audio: AudioSettings) {
        guard let coordinator else { return }
        if coordinator.isSystemAudioEnabled != audio.capturesSystemAudio {
            coordinator.setSystemAudioEnabled(audio.capturesSystemAudio)
            onAudioStateChange?()
        }
        guard coordinator.isMicrophoneEnabled != audio.capturesMicrophone else { return }
        if !audio.capturesMicrophone {
            disableMicrophoneLocally()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.setMicrophoneEnabled(true)
            } catch {
                self.disableMicrophoneLocally()
                self.onWarning?(error.localizedDescription)
            }
        }
    }

    /// The disable path needs no permission check and must not wait for a
    /// scheduled Task: the gate has to fall before the user's next syllable.
    func disableMicrophoneLocally() {
        if let coordinator {
            do {
                try coordinator.setMicrophoneEnabled(false)
            } catch {
                onWarning?(error.localizedDescription)
            }
        }
        settingsStore.mutate {
            $0.audio.capturesMicrophone = false
            $0.audio.voiceProcessingEnabled = false
        }
        onAudioStateChange?()
    }

    func setMicrophoneEnabled(_ enabled: Bool) async throws {
        if enabled, !permissions.status(of: .microphone).isUsable {
            let status = await permissions.request(.microphone)
            guard status.isUsable else { throw FrameRecError.permissionDenied(.microphone) }
        }

        if let coordinator {
            try coordinator.setMicrophoneEnabled(enabled)
        }
        settingsStore.mutate {
            $0.audio.capturesMicrophone = enabled
            if !enabled { $0.audio.voiceProcessingEnabled = false }
        }
        onAudioStateChange?()
    }

    func exportGIF(artifact: RecordingArtifact) {
        let destination = artifact.shareableURL
            .deletingPathExtension()
            .appendingPathExtension("gif")
        Task { [weak self] in
            do {
                try await FrameRecExport.gif(from: artifact.shareableURL, to: destination)
                await MainActor.run {
                    NSWorkspace.shared.activateFileViewerSelecting([destination])
                }
            } catch {
                await MainActor.run { self?.onWarning?("GIF export failed: \(error.localizedDescription)") }
            }
        }
    }

    // MARK: - Recovery

    /// Runs at launch. A take that was interrupted by a crash or a power cut is
    /// renamed and marked so it shows up in the library instead of disappearing.
    @discardableResult
    func recoverInterruptedSessions() -> Int {
        let scanner = RecoveryScanner()
        scanner.discardEmptySessions(root: recordingsDirectory)
        var recovered = 0
        for session in scanner.scan(root: recordingsDirectory) {
            do {
                _ = try scanner.recover(session)
                recovered += 1
            } catch {
                NSLog("[FrameRec] Recovery failed: %@", error.localizedDescription)
            }
        }
        return recovered
    }
}
