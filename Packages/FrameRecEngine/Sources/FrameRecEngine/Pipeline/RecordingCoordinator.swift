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

    /// The state the menu should display right now, including live toggles.
    public var isSystemAudioEnabled: Bool {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }
        return audioRuntime[.system]?.isEnabled ?? false
    }

    public var isMicrophoneEnabled: Bool {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }
        return audioRuntime[.microphone]?.isEnabled ?? false
    }

    /// A consistent snapshot for diagnostics and the manifest. Callers never
    /// see one track updated and the other still old.
    public var audioRoute: AudioRouteRecord {
        pipelineLock.lock()
        defer { pipelineLock.unlock() }
        return audioRouteLocked()
    }

    // MARK: Dependencies

    private let deps: RecordingDependencies

    // MARK: Session state (main thread)

    private var machine = RecordingStateMachine()
    private var capture: CaptureBackend?
    private var sink: MediaSink?
    private var microphone: AudioFrameSource?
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
    /// The live route is deliberately separate from `configuration`: the
    /// manifest keeps the take's final intent while the capture queue needs an
    /// immediate answer. Counters live next to the gate so "off" cannot mean
    /// "off except for the last few buffers".
    private var audioRuntime: [AudioTrackKind: AudioTrackRuntime] = [
        .system: AudioTrackRuntime(isEnabled: true),
        .microphone: AudioTrackRuntime(isEnabled: false)
    ]
    private var audioEvents: [AudioTrackEvent] = []
    private let bitrateMeter = ValueBox(BitrateMeter())

    // MARK: Statistics (guarded separately so the HUD never waits on the codec)

    private let statsLock = NSLock()
    private var publishedStatistics: RecordingStats = .zero

    private struct AudioTrackRuntime {
        var isEnabled: Bool
        var framesWritten: UInt64 = 0
        var framesDropped: UInt64 = 0
        var changedAt: FrameTimestamp?

        var record: AudioTrackCaptureState {
            AudioTrackCaptureState(
                isEnabled: isEnabled,
                framesWritten: framesWritten,
                framesDropped: framesDropped,
                changedAt: changedAt
            )
        }
    }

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
            rawVideoFilename: layout.videoURL.lastPathComponent
        )
        manifest.stats = .zero
        self.manifest = manifest
        try deps.sessionStore.write(manifest, to: layout.manifestURL)

        // Capture spins up before the countdown so its ~300 ms startup hides
        // behind 3-2-1 instead of showing up as a stutter on frame one.
        try await startCaptureStream(captureBackend)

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

    /// Stops capture and closes the file. The returned artifact is final:
    /// cursor and click work already happened in the capture pipeline.
    @discardableResult
    public func stop() async throws -> RecordingArtifact {
        guard state == .recording || state == .paused else {
            throw FrameRecError.invalidConfiguration("Nothing is being recorded")
        }

        stopStatisticsTimer()
        try? transition(.stop, now: deps.clock.now())

        await capture?.stop()
        capture = nil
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

        let finalArtifact = artifact

        manifest.status = .finalized
        manifest.finishedAt = Date()
        manifest.audioRoute = audioRoute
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

    // MARK: - Frame handling

    private func startCaptureStream(_ capture: CaptureBackend) async throws {
        do {
            try await capture.start(
                video: { [weak self] frame in self?.handle(video: frame) },
                audio: { [weak self] frame in self?.handle(audio: frame) }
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
                for audio in queued where audioRuntime[audio.track]?.isEnabled == true {
                    appendAudioLocked(audio, to: sink)
                }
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
        guard audioRuntime[frame.track]?.isEnabled == true else {
            noteAudioDroppedLocked(frame.track)
            return
        }
        guard audioGateOpen else {
            // Bounded so a long pause cannot grow memory.
            if pendingAudio.count < 8 { pendingAudio.append(frame) }
            return
        }
        _ = appendAudioLocked(frame, to: sink)
    }

    /// Appends one audio frame while the pipeline lock is already held.
    /// Returns false when the frame did not reach the writer.
    @discardableResult
    private func appendAudioLocked(_ frame: AudioFrame, to sink: MediaSink) -> Bool {
        guard let timing = pump.rebase(audio: frame.timing) else {
            noteAudioDroppedLocked(frame.track)
            return false
        }
        let rebased = AudioFrame(
            timing: timing,
            track: frame.track,
            sampleRate: frame.sampleRate,
            channelCount: frame.channelCount,
            buffer: frame.buffer
        )
        do {
            try sink.append(audio: rebased)
            var runtime = audioRuntime[frame.track] ?? AudioTrackRuntime(isEnabled: true)
            runtime.framesWritten += 1
            audioRuntime[frame.track] = runtime
            return true
        } catch {
            noteAudioDroppedLocked(frame.track)
            onWarning?("Encoder rejected audio: \(error.localizedDescription)")
            return false
        }
    }

    private func noteAudioDroppedLocked(_ track: AudioTrackKind) {
        var runtime = audioRuntime[track] ?? AudioTrackRuntime(isEnabled: false)
        runtime.framesDropped += 1
        audioRuntime[track] = runtime
    }

    private func audioRouteLocked() -> AudioRouteRecord {
        AudioRouteRecord(
            system: (audioRuntime[.system] ?? AudioTrackRuntime(isEnabled: false)).record,
            microphone: (audioRuntime[.microphone] ?? AudioTrackRuntime(isEnabled: false)).record,
            events: audioEvents
        )
    }

    /// Applies a track intent and records the transition. Returns true when the
    /// value actually changed. Must be called on the main thread.
    @discardableResult
    private func applyAudioEnabled(_ enabled: Bool, to track: AudioTrackKind) -> Bool {
        let at = elapsed
        pipelineLock.lock()
        var runtime = audioRuntime[track] ?? AudioTrackRuntime(isEnabled: !enabled)
        guard runtime.isEnabled != enabled else {
            pipelineLock.unlock()
            return false
        }
        runtime.isEnabled = enabled
        runtime.changedAt = at
        audioRuntime[track] = runtime
        audioEvents.append(AudioTrackEvent(track: track, isEnabled: enabled, at: at))
        if !enabled {
            pendingAudio.removeAll { $0.track == track }
        }
        let route = audioRouteLocked()
        pipelineLock.unlock()
        manifest?.audioRoute = route
        FrameRecLog.write("audio: \(track.rawValue) -> \(enabled ? "on" : "off") at \(at)")
        return true
    }

    private func store(_ stats: RecordingStats) {
        statsLock.lock()
        publishedStatistics = stats
        statsLock.unlock()
    }

    // MARK: - Arming

    private func arm() throws {
        let initialSystem = configuration?.audio.capturesSystemAudio ?? true
        let initialMicrophone = configuration?.audio.capturesMicrophone ?? false
        pipelineLock.lock()
        isArmed = true
        isPaused = false
        audioGateOpen = true
        audioRuntime = [
            .system: AudioTrackRuntime(isEnabled: initialSystem),
            .microphone: AudioTrackRuntime(isEnabled: initialMicrophone)
        ]
        audioEvents.removeAll(keepingCapacity: true)
        pendingAudio.removeAll(keepingCapacity: true)
        pump.frameInterval = preparation?.frameRate.frameDuration ?? FrameRate.fps60.frameDuration
        let route = audioRouteLocked()
        pipelineLock.unlock()
        manifest?.audioRoute = route

        try transition(.beginRecording, now: deps.clock.now())

        guard let configuration, initialMicrophone else { return }

        do {
            try startMicrophone(settings: configuration.audio)
        } catch {
            applyAudioEnabled(false, to: .microphone)
            self.configuration?.audio.capturesMicrophone = false
            manifest?.configuration.audio = self.configuration?.audio ?? .default
            persistManifest()
            onWarning?("Microphone unavailable: \(error.localizedDescription)")
        }
    }

    private func startMicrophone(settings: AudioSettings) throws {
        guard microphone == nil else { return }
        let source = deps.makeMicrophone()
        do {
            try source.start(settings: settings) { [weak self] frame in
                self?.handle(audio: frame)
            }
        } catch {
            source.stop()
            throw (error as? FrameRecError) ?? .microphoneUnavailable(error.localizedDescription)
        }
        microphone = source
        FrameRecLog.write("mic source: started")
    }

    private func stopMicrophone() {
        guard let microphone else { return }
        microphone.stop()
        self.microphone = nil
        FrameRecLog.write("mic source: stopped and released")
    }

    // MARK: - Live audio toggles

    /// Turns system-audio samples into the recording without touching the
    /// ScreenCaptureKit stream. The gate flips before any bookkeeping so a
    /// callback racing this method can never append a post-toggle sample.
    public func setSystemAudioEnabled(_ enabled: Bool) {
        let changed = applyAudioEnabled(enabled, to: .system)
        guard changed else { return }
        configuration?.audio.capturesSystemAudio = enabled
        manifest?.configuration.audio.capturesSystemAudio = enabled
        persistManifest()
    }

    /// Starts or stops the microphone immediately. Starting is allowed to throw
    /// so the app can explain a denied permission or a disconnected device.
    public func setMicrophoneEnabled(_ enabled: Bool) throws {
        FrameRecLog.write("mic: setMicrophoneEnabled(\(enabled)) state=\(state) source=\(microphone == nil ? "nil" : "live")")
        guard state.isActive else {
            applyAudioEnabled(enabled, to: .microphone)
            configuration?.audio.capturesMicrophone = enabled
            manifest?.configuration.audio = configuration?.audio ?? .default
            manifest?.audioRoute = audioRoute
            persistManifest()
            return
        }

        if enabled {
            guard !isMicrophoneEnabled else { return }
            guard let configuration else { return }
            // Start the device before declaring the track live. If the device
            // fails, the manifest must not claim that the mic was recording.
            try startMicrophone(settings: configuration.audio)
            applyAudioEnabled(true, to: .microphone)
        } else {
            // Gate first: an in-flight buffer must see "off" even while
            // AVAudioEngine is still unwinding its render thread.
            applyAudioEnabled(false, to: .microphone)
            stopMicrophone()
        }

        configuration?.audio.capturesMicrophone = enabled
        manifest?.configuration.audio = configuration?.audio ?? .default
        manifest?.audioRoute = audioRoute
        persistManifest()
    }

    private func persistManifest() {
        guard let manifest, let layout else { return }
        try? deps.sessionStore.write(manifest, to: layout.manifestURL)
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
    }

    static func makeAudioFormats(for configuration: RecordingConfiguration) -> [AudioSinkFormat] {
        // Both tracks are declared up front because either can be enabled
        // halfway through a take. A track that never receives samples is simply
        // absent from the finished file.
        [
            AudioSinkFormat(track: .system, sampleRate: configuration.audio.sampleRate, channelCount: 2, bitrate: 192_000),
            AudioSinkFormat(
                track: .microphone,
                sampleRate: configuration.audio.sampleRate,
                channelCount: configuration.audio.voiceProcessingEnabled ? 1 : 2,
                bitrate: configuration.audio.voiceProcessingEnabled ? 128_000 : 192_000
            )
        ]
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
