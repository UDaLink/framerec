import Foundation
import FrameRecCore

/// Owns one recording from intent to artifact.
///
/// Threading contract, stated once and enforced by construction:
/// - Public methods are called on the main thread.
/// - Capture callbacks arrive on a serial queue owned by the capture backend.
/// - The shared mutable pipeline state (pump, sink, gates) is guarded by
///   `pipelineLock`; published statistics by `statsLock`.
/// - State changes are always delivered asynchronously on the main queue.
public final class RecordingCoordinator {
    // MARK: Public surface

    public var onStateChange: ((RecordingState) -> Void)?
    public var onStatistics: ((RecordingStats) -> Void)?
    public var onWarning: ((String) -> Void)?

    public private(set) var state: RecordingState = .idle
    public private(set) var configuration: RecordingConfiguration?
    public private(set) var preparation: CapturePreparation?
    public private(set) var currentArtifact: RecordingArtifact?

    /// Wall-clock duration of the take, excluding paused intervals.
    public var elapsed: FrameTimestamp {
        machine.duration(at: deps.clock.now())
    }

    public var statistics: RecordingStats {
        statsLock.lock()
        defer { statsLock.unlock() }
        return publishedStatistics
    }

    // MARK: Dependencies

    private let deps: RecordingDependencies

    // MARK: Session state (main thread)

    private var machine = RecordingStateMachine()
    private var capture: CaptureBackend?
    private var sink: MediaSink?
    private var cursorRecorder: CursorTrackRecorder?
    private var cameraRecorder: CameraRecorder?
    /// Wall clock when the camera began writing; the difference to `arm()` is
    /// what aligns the bubble with the screen timeline.
    private var cameraStartedAt: FrameTimestamp?
    private var cameraStartOffset: FrameTimestamp = .zero
    private var microphone: AudioFrameSource?
    private var cursorSummary: CursorTrackSummary?
    private var cameraInfo: CameraTrackInfo?
    private var layout: RecordingSessionLayout?
    private var manifest: RecordingManifest?
    private var statsTimer: DispatchSourceTimer?

    // MARK: Pipeline state (capture queue, guarded)

    private let pipelineLock = NSLock()
    private var pump = FramePump()
    private var isArmed = false
    private var isPaused = false
    private var audioGateOpen = true
    private var pendingAudio: [AudioFrame] = []
    private let bitrateMeter = ValueBox(BitrateMeter())

    // MARK: Statistics (guarded separately so the HUD never waits on the codec)

    private let statsLock = NSLock()
    private var publishedStatistics: RecordingStats = .zero

    public init(dependencies: RecordingDependencies) {
        self.deps = dependencies
    }

    // MARK: - Lifecycle

    @discardableResult
    public func start(configuration: RecordingConfiguration) async throws -> CapturePreparation {
        guard !state.isActive else {
            throw FrameRecError.invalidConfiguration("A recording is already in progress")
        }
        machine.reset()

        let config = configuration.normalised()
        try config.validate()
        try requirePermissions(for: config)

        try transition(.prepare, now: deps.clock.now())
        self.configuration = config

        let captureBackend = deps.makeCapture()
        self.capture = captureBackend

        let prepared: CapturePreparation
        do {
            prepared = try await captureBackend.prepare(configuration: config)
        } catch {
            let mapped = (error as? FrameRecError) ?? .captureFailed(error.localizedDescription)
            try? transition(.fail(mapped), now: deps.clock.now())
            throw mapped
        }
        self.preparation = prepared

        let layout = RecordingSessionLayout.make(
            root: config.output.directory ?? deps.recordingsRoot,
            date: Date(),
            source: prepared.sourceDescription,
            fileStem: config.output.fileStem
        )
        self.layout = layout
        try FileManager.default.createDirectory(at: layout.directory, withIntermediateDirectories: true)

        let pixelSize = config.video.resolutionPolicy.constrain(prepared.pixelSize)
        let bitrate = BitratePolicy.bitrate(
            for: pixelSize,
            frameRate: prepared.frameRate,
            preset: config.video.bitratePreset,
            codec: config.video.codec
        )
        let videoFormat = VideoSinkFormat(
            codec: config.video.codec,
            pixelSize: pixelSize,
            frameRate: prepared.frameRate,
            averageBitrate: bitrate,
            keyFrameIntervalSeconds: config.video.keyFrameIntervalSeconds
        )
        let audioFormats = Self.makeAudioFormats(for: config)

        try checkDiskSpace(for: config, videoBitrate: bitrate, audioFormats: audioFormats)

        let mediaSink = deps.makeSink(config, layout)
        self.sink = mediaSink
        if let preparation = preparation, preparation.frameRateWasClamped {
            onWarning?("This display refreshes at \(preparation.frameRate.value) Hz, so the take is recorded at \(preparation.frameRate.value) fps.")
        }
        try mediaSink.open(configuration: config, video: videoFormat, audioTracks: audioFormats)

        var manifest = RecordingManifest(
            status: .preparing,
            configuration: config,
            source: prepared.sourceDescription,
            preparation: prepared,
            videoTrack: VideoTrackRecord(
                codec: config.video.codec,
                pixelSize: videoFormat.pixelSize,
                frameRate: videoFormat.frameRate,
                averageBitrate: videoFormat.averageBitrate
            ),
            audioTracks: audioFormats.map {
                AudioTrackRecord(
                    kind: $0.track,
                    sampleRate: $0.sampleRate,
                    channelCount: $0.channelCount,
                    bitrate: $0.bitrate
                )
            },
            cursorTrackFilename: config.cursor.recordsCursorTrack ? layout.cursorTrackURL.lastPathComponent : nil,
            cameraFilename: config.camera.enabled ? layout.cameraURL.lastPathComponent : nil,
            rawVideoFilename: layout.rawVideoURL.lastPathComponent
        )
        manifest.stats = .zero
        self.manifest = manifest
        try deps.sessionStore.write(manifest, to: layout.manifestURL)

        // Capture spins up before the countdown so its ~300 ms startup hides
        // behind 3-2-1 instead of showing up as a stutter on frame one.
        try await startCaptureStream(captureBackend, config: config)

        // The camera warms up in the same window. Awaiting it here is what keeps
        // the bubble's timeline aligned with the screen: starting it after the
        // countdown used to leave the first two seconds of every take without a
        // camera frame, and a file a couple of seconds shorter than the video.
        if config.camera.enabled {
            let recorder = deps.makeCameraRecorder()
            cameraRecorder = recorder
            let cameraSettings = config.camera
            if let recorder {
                cameraStartedAt = deps.clock.now()
                do {
                    let info = try await recorder.start(settings: cameraSettings, outputURL: layout.cameraURL)
                    cameraInfo = info
                } catch {
                    cameraRecorder = nil
                    onWarning?("Camera failed: \(error.localizedDescription)")
                }
            }
        }

        if config.countdownSeconds > 0 {
            try transition(.beginCountdown(remaining: config.countdownSeconds), now: deps.clock.now())
            for _ in 0..<config.countdownSeconds {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                try transition(.countdownTick, now: deps.clock.now())
            }
        }

        try arm()

        startStatisticsTimer()
        return prepared
    }

    public func pause() {
        guard state == .recording else { return }
        pipelineLock.lock()
        isPaused = true
        audioGateOpen = false
        pipelineLock.unlock()
        try? transition(.pause, now: deps.clock.now())
    }

    public func resume() {
        guard state == .paused else { return }
        pipelineLock.lock()
        isPaused = false
        pump.noteResume()
        pipelineLock.unlock()
        try? transition(.resume, now: deps.clock.now())
    }

    /// Stops capture and closes the file. Returns the cursor-free original;
    /// call `compose(artifact:)` afterwards for the share-ready version.
    @discardableResult
    public func stop() async throws -> RecordingArtifact {
        guard state == .recording || state == .paused else {
            throw FrameRecError.invalidConfiguration("Nothing is being recorded")
        }

        stopStatisticsTimer()
        try? transition(.stop, now: deps.clock.now())

        await capture?.stop()
        capture = nil
        if let recorder = cursorRecorder { cursorSummary = recorder.stop() }
        cursorRecorder = nil
        if let recorder = cameraRecorder { cameraInfo = await recorder.stop() }
        cameraRecorder = nil
        microphone?.stop()
        microphone = nil

        // A stop that lands before a single frame reached the encoder — a
        // double tap of the stop shortcut, or a stray start — is not a failed
        // take. Failing here would leave a zero-length partial on disk.
        if statistics.encodedFrames == 0 {
            sink?.cancel()
            sink = nil
            if let layout {
                try? FileManager.default.removeItem(at: layout.directory)
            }
            machine.reset()
            publish(.idle)
            currentArtifact = nil
            throw FrameRecError.cancelled
        }

        guard let sink, let layout, var manifest else {
            try? transition(.fail(.writerFailed("Session state was lost")), now: deps.clock.now())
            throw FrameRecError.writerFailed("Session state was lost")
        }

        let artifact: RecordingArtifact
        do {
            try transition(.beginFinalizing, now: deps.clock.now())
            artifact = try await sink.finish()
        } catch {
            let mapped = (error as? FrameRecError) ?? .writerFailed(error.localizedDescription)
            try? transition(.fail(mapped), now: deps.clock.now())
            throw mapped
        }

        var finalArtifact = artifact
        finalArtifact.cursorTrackURL = cursorSummary?.url
        finalArtifact.cameraURL = cameraInfo?.url

        manifest.status = .finalized
        manifest.finishedAt = Date()
        manifest.stats.duration = finalArtifact.duration
        manifest.stats.bytesWritten = finalArtifact.byteSize
        manifest.stats.capturedFrames = statistics.capturedFrames
        manifest.stats.encodedFrames = statistics.encodedFrames
        manifest.stats.droppedFrames = statistics.droppedFrames
        if let reporting = sink as? FragmentReporting {
            manifest.fragments = reporting.fragmentRecords
        }
        try? deps.sessionStore.write(manifest, to: layout.manifestURL)

        self.manifest = manifest
        self.currentArtifact = finalArtifact
        self.sink = nil
        try? transition(.complete(finalArtifact), now: deps.clock.now())
        return finalArtifact
    }

    /// Abandons the take. Removes the partial file, and the whole folder when
    /// not a single frame was encoded.
    public func cancel() async {
        stopStatisticsTimer()
        await capture?.stop()
        capture = nil
        _ = cursorRecorder?.stop()
        cursorRecorder = nil
        if let recorder = cameraRecorder { _ = await recorder.stop() }
        cameraRecorder = nil
        microphone?.stop()
        microphone = nil
        sink?.cancel()
        sink = nil

        if let layout {
            if statistics.encodedFrames == 0 {
                try? FileManager.default.removeItem(at: layout.directory)
            } else {
                try? FileManager.default.removeItem(at: layout.partialVideoURL)
                try? FileManager.default.removeItem(at: layout.directory)
            }
        }

        machine.reset()
        publish(.idle)
        currentArtifact = nil
        self.sink = nil
        self.capture = nil
        self.layout = nil
        self.manifest = nil
    }

    /// Rehydrates a finished session from disk so its cursor pass can be re-run
    /// later, e.g. from the history window. No capture resources are touched.
    public func reopen(artifact: RecordingArtifact) throws {
        let manifest = try deps.sessionStore.read(from: artifact.manifestURL)
        let directory = artifact.manifestURL.deletingLastPathComponent()
        self.manifest = manifest
        self.layout = RecordingSessionLayout(directory: directory, stem: directory.lastPathComponent)
        self.configuration = manifest.configuration
        self.preparation = manifest.preparation
        self.currentArtifact = artifact
    }

    /// Composites the cursor track onto the raw capture. Long-running: five
    /// minutes of 1080p60 takes roughly fifteen seconds, so it is deliberately
    /// separate from `stop()`.
    @discardableResult
    public func compose(
        artifact: RecordingArtifact,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> RecordingArtifact {
        guard let compositor = deps.compositor else {
            throw FrameRecError.compositionFailed("No compositor available on this platform")
        }
        guard let layout, let configuration, let preparation else {
            throw FrameRecError.compositionFailed("Session state was lost")
        }

        let request = CompositionRequest(
            sourceURL: artifact.rawVideoURL,
            cursorTrackURL: artifact.cursorTrackURL,
            cameraURL: artifact.cameraURL,
            cameraStartOffset: cameraStartOffset,
            outputURL: layout.composedVideoURL,
            cursor: configuration.cursor,
            camera: configuration.camera,
            video: configuration.video,
            preparation: preparation
        )

        do {
            try await compositor.compose(request, progress: progress)
        } catch {
            throw (error as? FrameRecError) ?? .compositionFailed(error.localizedDescription)
        }

        var updated = artifact
        updated.composedVideoURL = layout.composedVideoURL
        if let attributes = try? FileManager.default.attributesOfItem(atPath: layout.composedVideoURL.path),
           let size = attributes[.size] as? NSNumber {
            updated.byteSize = size.int64Value
        }

        if configuration.output.keepsRawCopy {
            try archiveRawCopy(rawURL: artifact.rawVideoURL, layout: layout)
        } else {
            try? FileManager.default.removeItem(at: artifact.rawVideoURL)
        }

        if var manifest {
            manifest.composedVideoFilename = layout.composedVideoURL.lastPathComponent
            try? deps.sessionStore.write(manifest, to: layout.manifestURL)
            self.manifest = manifest
        }

        currentArtifact = updated
        return updated
    }

    // MARK: - Frame handling

    private func startCaptureStream(_ capture: CaptureBackend, config: RecordingConfiguration) async throws {
        do {
            try await capture.start(
                video: { [weak self] frame in self?.handle(video: frame) },
                audio: config.audio.capturesSystemAudio ? { [weak self] frame in self?.handle(audio: frame) } : nil
            )
        } catch {
            let mapped = (error as? FrameRecError) ?? .captureFailed(error.localizedDescription)
            try? transition(.fail(mapped), now: deps.clock.now())
            throw mapped
        }
    }

    private func handle(video frame: VideoFrame) {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }

        guard isArmed, !isPaused, let sink else { return }
        let normalised = pump.ingest(frame)

        if let normalised {
            // A resume changes the timeline; audio captured before the new offset is
            // settled is held back and flushed here, in the correct time base.
            if !audioGateOpen {
                audioGateOpen = true
                let queued = pendingAudio
                pendingAudio.removeAll(keepingCapacity: true)
                for audio in queued { appendAudio(audio, to: sink) }
            }

            do {
                try sink.append(video: normalised)
            } catch {
                onWarning?("Encoder rejected a frame: \(error.localizedDescription)")
            }
        }

        let totalBytes = sink.currentByteSize
        let bitrate = bitrateMeter.value.update(totalBytes: totalBytes, at: deps.clock.now())

        var stats = pump.statistics
        stats.bytesWritten = totalBytes
        if let normalised { stats.duration = normalised.timing }
        stats.peakBitrate = max(stats.peakBitrate, bitrate)
        store(stats)
    }

    private func handle(audio frame: AudioFrame) {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }

        guard isArmed, !isPaused, let sink else { return }
        guard audioGateOpen else {
            // Bounded so a long pause cannot grow memory.
            if pendingAudio.count < 8 { pendingAudio.append(frame) }
            return
        }
        appendAudio(frame, to: sink)
    }

    private func appendAudio(_ frame: AudioFrame, to sink: MediaSink) {
        guard let timing = pump.rebase(audio: frame.timing) else { return }
        let rebased = AudioFrame(
            timing: timing,
            track: frame.track,
            sampleRate: frame.sampleRate,
            channelCount: frame.channelCount,
            buffer: frame.buffer
        )
        do {
            try sink.append(audio: rebased)
        } catch {
            onWarning?("Encoder rejected audio: \(error.localizedDescription)")
        }
    }

    private func store(_ stats: RecordingStats) {
        statsLock.lock()
        publishedStatistics = stats
        statsLock.unlock()
    }

    // MARK: - Arming

    private func arm() throws {
        pipelineLock.lock()
        isArmed = true
        isPaused = false
        audioGateOpen = true
        pump.frameInterval = preparation?.frameRate.frameDuration ?? FrameRate.fps60.frameDuration
        pipelineLock.unlock()

        if let cameraStartedAt {
            let elapsed = deps.clock.now() - cameraStartedAt
            cameraStartOffset = elapsed < .zero ? .zero : elapsed
        }
        try transition(.beginRecording, now: deps.clock.now())

        guard let configuration else { return }

        if configuration.cursor.recordsCursorTrack, let layout {
            let recorder = deps.makeCursorRecorder()
            cursorRecorder = recorder
            do {
                try recorder?.start(
                    settings: configuration.cursor,
                    display: configuration.source.displayIdentifier ?? DisplayIdentifier(rawValue: 0),
                    scaleFactor: preparation?.scaleFactor ?? 1,
                    origin: preparation?.recordedContentOrigin ?? .zero,
                    outputURL: layout.cursorTrackURL
                )
            } catch {
                onWarning?("Cursor tracking unavailable: \(error.localizedDescription)")
            }
        }

        if configuration.audio.capturesMicrophone {
            let source = deps.makeMicrophone()
            microphone = source
            let audioSettings = configuration.audio
            do {
                try source?.start(settings: audioSettings) { [weak self] frame in
                    self?.handle(audio: frame)
                }
            } catch {
                onWarning?("Microphone unavailable: \(error.localizedDescription)")
            }
        }

    }

    // MARK: - Preconditions

    private func requirePermissions(for configuration: RecordingConfiguration) throws {
        guard deps.permissions.status(of: .screenRecording).isUsable else {
            throw FrameRecError.permissionDenied(.screenRecording)
        }
        if configuration.audio.capturesMicrophone,
           !deps.permissions.status(of: .microphone).isUsable {
            throw FrameRecError.permissionDenied(.microphone)
        }
        if configuration.camera.enabled,
           !deps.permissions.status(of: .camera).isUsable {
            throw FrameRecError.permissionDenied(.camera)
        }
    }

    static func makeAudioFormats(for configuration: RecordingConfiguration) -> [AudioSinkFormat] {
        var formats: [AudioSinkFormat] = []
        if configuration.audio.capturesSystemAudio {
            formats.append(
                AudioSinkFormat(track: .system, sampleRate: configuration.audio.sampleRate, channelCount: 2, bitrate: 192_000)
            )
        }
        if configuration.audio.capturesMicrophone {
            formats.append(
                AudioSinkFormat(
                    track: .microphone,
                    sampleRate: configuration.audio.sampleRate,
                    channelCount: configuration.audio.voiceProcessingEnabled ? 1 : 2,
                    bitrate: configuration.audio.voiceProcessingEnabled ? 128_000 : 192_000
                )
            )
        }
        return formats
    }

    private func checkDiskSpace(
        for configuration: RecordingConfiguration,
        videoBitrate: Int,
        audioFormats: [AudioSinkFormat]
    ) throws {
        let root = configuration.output.directory ?? deps.recordingsRoot
        let estimate = DiskBudget.estimatedBytes(
            videoBitrate: videoBitrate,
            audioBitrates: audioFormats.map(\.bitrate),
            duration: FrameTimestamp(seconds: 600)
        )
        let required = DiskBudget.requiredFreeBytes(forEstimated: estimate)
        guard DiskSpace.hasRoom(for: required, at: root) else {
            throw FrameRecError.diskFull(requiredBytes: required)
        }
    }

    private func archiveRawCopy(rawURL: URL, layout: RecordingSessionLayout) throws {
        try FileManager.default.createDirectory(at: layout.rawArchiveDirectory, withIntermediateDirectories: true)
        let destination = layout.archivedRawVideoURL()
        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.moveItem(at: rawURL, to: destination)
    }

    // MARK: - Manifest heartbeat

    private func startStatisticsTimer() {
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 2, repeating: 2)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.onStatistics?(self.statistics)
            self.flushManifest()
        }
        timer.resume()
        statsTimer = timer
    }

    private func stopStatisticsTimer() {
        statsTimer?.cancel()
        statsTimer = nil
    }

    /// Written every two seconds. This is the breadcrumb that makes a hard kill
    /// recoverable: the offset of every closed fragment is already on disk.
    private func flushManifest() {
        guard var manifest, let layout else { return }
        manifest.stats = statistics
        manifest.status = .recording
        if let reporting = sink as? FragmentReporting {
            manifest.fragments = reporting.fragmentRecords
        }
        do {
            try deps.sessionStore.write(manifest, to: layout.manifestURL)
            self.manifest = manifest
        } catch {
            onWarning?("Could not update the manifest: \(error.localizedDescription)")
        }
    }

    // MARK: - State

    private func transition(_ event: RecordingEvent, now: FrameTimestamp) throws {
        try machine.apply(event, now: now)
        publish(machine.state)
    }

    private func publish(_ newState: RecordingState) {
        state = newState
        DispatchQueue.main.async { [weak self] in
            self?.onStateChange?(newState)
        }
    }
}
