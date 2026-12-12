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
    /// Finished coordinators kept alive only while their cursor pass runs, so a
    /// new take can start immediately after Stop.
    private var composers: [UUID: RecordingCoordinator] = [:]
    /// Composition is deliberately serial and waits for an idle pipeline: a
    /// cursor pass must never compete with a live take for encoder/GPU time.
    private var pendingCompositions: [(RecordingArtifact, RecordingCoordinator)] = []
    private var compositionWorker: Task<Void, Never>?

    var onStateChange: ((RecordingState) -> Void)?
    var onStatistics: ((RecordingStats) -> Void)?
    var onCompositionProgress: ((UUID, Double) -> Void)?
    var onCompositionFinished: ((RecordingArtifact) -> Void)?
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
            makeCursorRecorder: { CursorTracker() },
            makeMicrophone: { MicrophoneSource() },
            compositor: try? MetalCursorCompositor(),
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
        switch state {
        case .preparing, .countingDown, .recording, .paused, .stopping, .finalizing:
            BackgroundWorkGate.shared.setRecordingActive(true)
        case .idle, .finished, .failed:
            BackgroundWorkGate.shared.setRecordingActive(false)
        }
        onStateChange?(state)
        guard case .finished(let artifact) = state else { return }
        // Hand the finished coordinator to the compositor before dropping it:
        // composing needs the coordinator that owns this take's session.
        let finished = coordinator
        coordinator = nil
        if settings.output.autoComposesCursorTrack,
           artifact.cursorTrackURL != nil,
           let finished {
            composeInBackground(artifact: artifact, coordinator: finished)
        }
    }

    /// Composition runs after the file is safely closed, so the user can start
    /// another take while it works.
    func composeInBackground(artifact: RecordingArtifact, coordinator: RecordingCoordinator) {
        pendingCompositions.append((artifact, coordinator))
        guard compositionWorker == nil else { return }
        compositionWorker = Task { [weak self] in
            await self?.drainCompositions()
        }
    }

    private func drainCompositions() async {
        while !pendingCompositions.isEmpty {
            // Wait until no take is live. Starting a compose pass is the one
            // thing that must never steal encoder headroom from a recording.
            while coordinator != nil {
                try? await Task.sleep(nanoseconds: 500_000_000)
            }
            let (artifact, coordinator) = pendingCompositions.removeFirst()
            let sessionID = artifact.sessionID
            composers[sessionID] = coordinator
            do {
                let composed = try await coordinator.compose(artifact: artifact) { [weak self] progress in
                    Task { @MainActor in self?.onCompositionProgress?(sessionID, progress) }
                }
                composers[sessionID] = nil
                onCompositionFinished?(composed)
            } catch {
                FrameRecLog.write("composition failed: \(String(describing: error))")
                composers[sessionID] = nil
                onWarning?("Cursor pass failed: \(error.localizedDescription)")
            }
        }
        compositionWorker = nil
    }

    /// Re-runs composition for an old take from the history window.
    func recompose(artifact: RecordingArtifact) {
        guard coordinator == nil else { return }
        let dependencies = RecordingDependencies(
            makeCapture: { ScreenCaptureBackend() },
            makeSink: { _, layout in AssetWriterSink(outputURL: layout.partialVideoURL) },
            compositor: try? MetalCursorCompositor(),
            permissions: permissions,
            recordingsRoot: recordingsDirectory
        )
        let coordinator = RecordingCoordinator(dependencies: dependencies)
        do {
            try coordinator.reopen(artifact: artifact)
        } catch {
            onWarning?("Could not reopen session: \(error.localizedDescription)")
            return
        }
        self.coordinator = coordinator
        Task { [weak self] in
            do {
                let composed = try await coordinator.compose(artifact: artifact) { progress in
                    Task { @MainActor in self?.onCompositionProgress?(artifact.sessionID, progress) }
                }
                await MainActor.run {
                    self?.coordinator = nil
                    self?.onCompositionFinished?(composed)
                }
            } catch {
                await MainActor.run {
                    self?.coordinator = nil
                    self?.onWarning?("Cursor pass failed: \(error.localizedDescription)")
                }
            }
        }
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
