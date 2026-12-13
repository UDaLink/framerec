import XCTest
import FrameRecCore
@testable import FrameRecEngine

// MARK: - Fakes

final class DummyBuffer: FrameBuffer, AudioBufferPayload {}

final class FakeClock: MonotonicClock {
    var current: FrameTimestamp = .zero
    func now() -> FrameTimestamp { current }
    func advance(milliseconds: Int64) { current.nanoseconds += milliseconds * 1_000_000 }
}

final class FakePermissions: PermissionService {
    var statuses: [PermissionKind: PermissionStatus] = [
        .screenRecording: .granted,
        .microphone: .granted,
        .camera: .granted,
        .accessibility: .granted
    ]

    func status(of kind: PermissionKind) -> PermissionStatus { statuses[kind] ?? .notDetermined }
    func request(_ kind: PermissionKind) async -> PermissionStatus { status(of: kind) }
    func openSystemSettings(for kind: PermissionKind) {}
    func requiresRestartToApplyScreenRecording() -> Bool { false }
}

final class FakeCapture: CaptureBackend {
    var isRunning = false
    private(set) var preparedConfiguration: RecordingConfiguration?
    private var videoHandler: ((VideoFrame) -> Void)?
    private var audioHandler: ((AudioFrame) -> Void)?
    var preparation = CapturePreparation(
        sourceDescription: CaptureSourceDescription(kind: .display, displayName: "Fake Display"),
        pixelSize: PixelSize(width: 1920, height: 1080),
        scaleFactor: 2,
        frameRate: .fps60
    )
    var prepareError: Error?

    func prepare(configuration: RecordingConfiguration) async throws -> CapturePreparation {
        if let prepareError { throw prepareError }
        preparedConfiguration = configuration
        return preparation
    }

    func start(video: @escaping (VideoFrame) -> Void, audio: ((AudioFrame) -> Void)?) async throws {
        videoHandler = video
        audioHandler = audio
        isRunning = true
    }

    func update(frameRate: FrameRate) {}

    func stop() async {
        isRunning = false
        videoHandler = nil
        audioHandler = nil
    }

    func emitVideo(at timestamp: FrameTimestamp, sequence: UInt64 = 0) {
        videoHandler?(VideoFrame(timing: timestamp, size: preparation.pixelSize, sequence: sequence, buffer: DummyBuffer()))
    }

    func emitAudio(at timestamp: FrameTimestamp) {
        audioHandler?(AudioFrame(timing: timestamp, track: .system, sampleRate: 48_000, channelCount: 2, buffer: DummyBuffer()))
    }
}

final class FakeMicrophone: AudioFrameSource {
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private var handler: ((AudioFrame) -> Void)?
    private var lastHandler: ((AudioFrame) -> Void)?

    func start(settings: AudioSettings, handler: @escaping (AudioFrame) -> Void) throws {
        startCount += 1
        self.handler = handler
        self.lastHandler = handler
    }

    func stop() {
        stopCount += 1
        handler = nil
    }

    func emit(at timestamp: FrameTimestamp) {
        lastHandler?(AudioFrame(
            timing: timestamp,
            track: .microphone,
            sampleRate: 48_000,
            channelCount: 2,
            buffer: DummyBuffer()
        ))
    }

    var level: Double { 0 }
}

final class FakeSink: MediaSink, FragmentReporting {
    private(set) var videoTimings: [FrameTimestamp] = []
    private(set) var audioTimings: [(AudioTrackKind, FrameTimestamp)] = []
    private(set) var opened = false
    private(set) var finished = false
    private(set) var cancelled = false
    private(set) var videoFormat: VideoSinkFormat?
    private var byteSize: Int64 = 0
    private let layout: RecordingSessionLayout
    var finishError: Error?

    var fragmentRecords: [FragmentRecord] = []

    init(layout: RecordingSessionLayout) {
        self.layout = layout
    }

    func open(configuration: RecordingConfiguration, video: VideoSinkFormat, audioTracks: [AudioSinkFormat]) throws {
        opened = true
        videoFormat = video
    }

    func append(video frame: VideoFrame) throws {
        videoTimings.append(frame.timing)
        byteSize += 40_000
    }

    func append(audio frame: AudioFrame) throws {
        audioTimings.append((frame.track, frame.timing))
        byteSize += 1_000
    }

    func finish() async throws -> RecordingArtifact {
        if let finishError { throw finishError }
        finished = true
        try FileManager.default.createDirectory(at: layout.directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: layout.videoURL.path, contents: Data(count: 1024))
        return RecordingArtifact(
            sessionID: UUID(),
            videoURL: layout.videoURL,
            manifestURL: layout.manifestURL,
            duration: videoTimings.last ?? .zero,
            byteSize: 1024,
            pixelSize: videoFormat?.pixelSize ?? .zero,
            sourceSummary: "Fake Display",
            createdAt: Date()
        )
    }

    func cancel() { cancelled = true }

    var statistics: RecordingStats { .zero }
    var currentByteSize: Int64 { byteSize }
}

// MARK: - Fixtures

final class CoordinatorFixture {
    let root: URL
    let clock = FakeClock()
    let permissions = FakePermissions()
    let capture = FakeCapture()
    let microphone = FakeMicrophone()
    private(set) var sink: FakeSink!

    init(root: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)) {
        self.root = root
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func makeCoordinator() -> RecordingCoordinator {
        let dependencies = RecordingDependencies(
            makeCapture: { self.capture },
            makeSink: { _, layout in
                let sink = FakeSink(layout: layout)
                self.sink = sink
                return sink
            },
            makeMicrophone: { self.microphone },
            permissions: permissions,
            clock: clock,
            recordingsRoot: root
        )
        return RecordingCoordinator(dependencies: dependencies)
    }

    func configuration(countdown: Int = 0) -> RecordingConfiguration {
        var configuration = RecordingConfiguration(
            source: .display(DisplayIdentifier(rawValue: 1)),
            countdownSeconds: countdown
        )
        configuration.cursor.mode = .native
        configuration.audio.capturesMicrophone = false
        return configuration
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
    }
}

// MARK: - Tests

final class RecordingCoordinatorTests: XCTestCase {
    private var fixture: CoordinatorFixture!

    override func setUp() {
        fixture = CoordinatorFixture()
    }

    override func tearDown() {
        fixture.cleanUp()
        fixture = nil
    }

    func testHappyPathProducesArtifactAndManifest() async throws {
        let coordinator = fixture.makeCoordinator()
        try await coordinator.start(configuration: fixture.configuration())

        XCTAssertEqual(coordinator.state, .recording)
        XCTAssertTrue(fixture.sink.opened)

        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 100), sequence: 0)
        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 100.016), sequence: 1)
        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 100.033), sequence: 2)

        // Timestamps are rebased so the file starts at zero.
        let rebased = fixture.sink.videoTimings.map(\.milliseconds)
        XCTAssertEqual(rebased.count, 3)
        for (actual, expected) in zip(rebased, [0.0, 16.0, 33.0]) {
            XCTAssertEqual(actual, expected, accuracy: 1)
        }

        let artifact = try await coordinator.stop()
        XCTAssertTrue(fixture.sink.finished)
        XCTAssertEqual(artifact.pixelSize, PixelSize(width: 1920, height: 1080))
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.manifestURL.path))
        if case .finished = coordinator.state {} else {
            XCTFail("Expected finished state, got \(coordinator.state)")
        }

        let manifest = try SessionStore().read(from: artifact.manifestURL)
        XCTAssertEqual(manifest.status, .finalized)
        XCTAssertEqual(manifest.videoTrack.codec, .h264)
    }

    func testPauseCompressesTheTimeline() async throws {
        let coordinator = fixture.makeCoordinator()
        try await coordinator.start(configuration: fixture.configuration())

        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0))
        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0.016))

        coordinator.pause()
        XCTAssertEqual(coordinator.state, .paused)

        // Frames arriving while paused must not reach the encoder at all.
        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0.5))

        fixture.clock.advance(milliseconds: 5_000)
        coordinator.resume()

        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 5.016))
        _ = try await coordinator.stop()

        let timings = fixture.sink.videoTimings.map { $0.milliseconds }
        XCTAssertEqual(timings.count, 3)
        XCTAssertEqual(timings[0], 0, accuracy: 0.5)
        XCTAssertEqual(timings[1], 16, accuracy: 1)
        // The five second pause is collapsed away: the third frame continues
        // one frame interval after the second.
        XCTAssertEqual(timings[2], 33, accuracy: 1)
    }

    func testDuplicateTimestampsAreDropped() async throws {
        let coordinator = fixture.makeCoordinator()
        try await coordinator.start(configuration: fixture.configuration())

        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 1))
        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 1))
        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0.5))

        _ = try await coordinator.stop()
        XCTAssertEqual(fixture.sink.videoTimings.count, 1)
        XCTAssertEqual(coordinator.statistics.droppedFrames, 2)
    }

    func testStartThrowsBeforeTouchingDiskWhenPermissionMissing() async {
        fixture.permissions.statuses[.screenRecording] = .denied
        let coordinator = fixture.makeCoordinator()

        do {
            try await coordinator.start(configuration: fixture.configuration())
            XCTFail("Expected a permission error")
        } catch {
            XCTAssertEqual(error as? FrameRecError, .permissionDenied(.screenRecording))
        }

        let contents = (try? FileManager.default.contentsOfDirectory(atPath: fixture.root.path)) ?? []
        XCTAssertTrue(contents.isEmpty, "A denied start must not create a session folder")
    }

    func testStopWithoutRecordingThrows() async {
        let coordinator = fixture.makeCoordinator()
        do {
            _ = try await coordinator.stop()
            XCTFail("Expected an error")
        } catch {
            XCTAssertEqual(error as? FrameRecError, .invalidConfiguration("Nothing is being recorded"))
        }
    }

    func testAudioDisabledAtStartNeverReachesSink() async throws {
        var configuration = fixture.configuration()
        configuration.audio.capturesSystemAudio = false
        configuration.audio.capturesMicrophone = false
        let coordinator = fixture.makeCoordinator()
        try await coordinator.start(configuration: configuration)

        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0))
        fixture.capture.emitAudio(at: FrameTimestamp(seconds: 1))

        _ = try await coordinator.stop()
        XCTAssertTrue(fixture.sink.audioTimings.isEmpty)
        XCTAssertEqual(fixture.microphone.startCount, 0)
        XCTAssertEqual(coordinator.audioRoute.system.isEnabled, false)
        XCTAssertEqual(coordinator.audioRoute.system.framesWritten, 0)
        XCTAssertGreaterThan(coordinator.audioRoute.system.framesDropped, 0)
    }

    func testLiveSystemAudioOffDropsEveryLaterFrame() async throws {
        var configuration = fixture.configuration()
        configuration.audio.capturesSystemAudio = true
        let coordinator = fixture.makeCoordinator()
        try await coordinator.start(configuration: configuration)

        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0))
        fixture.capture.emitAudio(at: FrameTimestamp(seconds: 1))
        XCTAssertEqual(fixture.sink.audioTimings.count, 1)

        coordinator.setSystemAudioEnabled(false)
        fixture.capture.emitAudio(at: FrameTimestamp(seconds: 1.1))
        fixture.capture.emitAudio(at: FrameTimestamp(seconds: 1.2))

        XCTAssertEqual(fixture.sink.audioTimings.count, 1)
        XCTAssertEqual(coordinator.audioRoute.system.framesWritten, 1)
        XCTAssertEqual(coordinator.audioRoute.system.framesDropped, 2)
        XCTAssertEqual(coordinator.audioRoute.events.last?.track, .system)
        XCTAssertEqual(coordinator.audioRoute.events.last?.isEnabled, false)

        let artifact = try await coordinator.stop()
        let manifest = try SessionStore().read(from: artifact.manifestURL)
        XCTAssertEqual(manifest.audioRoute?.system.framesWritten, 1)
        XCTAssertEqual(manifest.audioRoute?.system.framesDropped, 2)
    }

    func testLiveMicrophoneOffStopsSourceBeforeGateDropsFrames() async throws {
        var configuration = fixture.configuration()
        configuration.audio.capturesMicrophone = true
        let coordinator = fixture.makeCoordinator()
        try await coordinator.start(configuration: configuration)
        XCTAssertEqual(fixture.microphone.startCount, 1)

        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0))
        fixture.microphone.emit(at: FrameTimestamp(seconds: 1))
        XCTAssertEqual(fixture.sink.audioTimings.count, 1)

        let handler = fixture.microphone
        try coordinator.setMicrophoneEnabled(false)
        XCTAssertEqual(fixture.microphone.stopCount, 1)
        XCTAssertEqual(coordinator.audioRoute.microphone.isEnabled, false)
        // Even a callback captured just before AVAudioEngine returned must not
        // reach the writer after the gate closed.
        handler.emit(at: FrameTimestamp(seconds: 1.1))
        XCTAssertEqual(fixture.sink.audioTimings.count, 1)
        XCTAssertGreaterThan(coordinator.audioRoute.microphone.framesDropped, 0)
    }

    func testSystemAudioReenableWritesAgain() async throws {
        var configuration = fixture.configuration()
        configuration.audio.capturesSystemAudio = false
        let coordinator = fixture.makeCoordinator()
        try await coordinator.start(configuration: configuration)

        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0))
        fixture.capture.emitAudio(at: FrameTimestamp(seconds: 1))
        XCTAssertTrue(fixture.sink.audioTimings.isEmpty)

        coordinator.setSystemAudioEnabled(true)
        fixture.capture.emitAudio(at: FrameTimestamp(seconds: 2))
        XCTAssertEqual(fixture.sink.audioTimings.count, 1)
        XCTAssertEqual(coordinator.audioRoute.system.framesWritten, 1)

        coordinator.setSystemAudioEnabled(false)
        fixture.capture.emitAudio(at: FrameTimestamp(seconds: 3))
        XCTAssertEqual(fixture.sink.audioTimings.count, 1)
        XCTAssertEqual(coordinator.audioRoute.events.map(\.isEnabled), [true, false])
    }

    func testMicrophoneReenableStartsTrackAgain() async throws {
        var configuration = fixture.configuration()
        configuration.audio.capturesMicrophone = false
        let coordinator = fixture.makeCoordinator()
        try await coordinator.start(configuration: configuration)
        XCTAssertEqual(fixture.microphone.startCount, 0)

        try coordinator.setMicrophoneEnabled(true)
        XCTAssertEqual(fixture.microphone.startCount, 1)
        fixture.capture.emitVideo(at: FrameTimestamp(seconds: 0))
        fixture.microphone.emit(at: FrameTimestamp(seconds: 1))

        try coordinator.setMicrophoneEnabled(false)
        try coordinator.setMicrophoneEnabled(true)
        XCTAssertEqual(fixture.microphone.startCount, 2)
        fixture.microphone.emit(at: FrameTimestamp(seconds: 2))
        XCTAssertEqual(fixture.sink.audioTimings.count, 2)
        XCTAssertEqual(coordinator.audioRoute.microphone.framesWritten, 2)
    }

    func testVideoFormatUsesPolicyBitrate() async throws {
        let coordinator = fixture.makeCoordinator()
        var configuration = fixture.configuration()
        configuration.video.bitratePreset = .standard
        try await coordinator.start(configuration: configuration)
        XCTAssertEqual(fixture.sink.videoFormat?.averageBitrate, 16_000_000)
        // No frames were produced, so stop() treats this as a cancelled take.
        await coordinator.cancel()
    }
}

final class FramePumpTests: XCTestCase {
    private func frame(_ seconds: Double) -> VideoFrame {
        VideoFrame(
            timing: FrameTimestamp(seconds: seconds),
            size: PixelSize(width: 10, height: 10),
            sequence: 0,
            buffer: DummyBuffer()
        )
    }

    func testRebasesToZero() {
        var pump = FramePump()
        let output = pump.ingest(frame(1_000))
        XCTAssertEqual(output?.timing, .zero)
    }

    func testResumeOffsetIsDerivedFromTimestamps() {
        var pump = FramePump()
        pump.frameInterval = FrameTimestamp(milliseconds: 16)

        _ = pump.ingest(frame(0))
        _ = pump.ingest(frame(0.016))
        pump.noteResume()
        let resumed = pump.ingest(frame(60.016))

        XCTAssertEqual(resumed?.timing, FrameTimestamp(milliseconds: 32))
        XCTAssertEqual(pump.accumulatedOffset, FrameTimestamp(seconds: 60).clampedSubtracting(FrameTimestamp(milliseconds: 16)))
    }

    func testAudioRebaseSharesTheVideoOffset() {
        var pump = FramePump()
        pump.frameInterval = FrameTimestamp(milliseconds: 16)
        _ = pump.ingest(frame(10))
        pump.noteResume()
        _ = pump.ingest(frame(70.016))

        let audio = pump.rebase(audio: FrameTimestamp(seconds: 70.032))
        XCTAssertEqual(audio, FrameTimestamp(milliseconds: 32))
    }
}

final class RecoveryScannerTests: XCTestCase {
    func testFindsAndRecoversInterruptedSession() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let layout = RecordingSessionLayout.make(
            root: root,
            date: Date(timeIntervalSince1970: 1_800_000_000),
            source: CaptureSourceDescription(kind: .display, displayName: "Display")
        )
        try FileManager.default.createDirectory(at: layout.directory, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: layout.partialVideoURL.path, contents: Data(count: 4096))

        let manifest = RecordingManifest(
            status: .recording,
            configuration: RecordingConfiguration(source: .display(DisplayIdentifier(rawValue: 1))),
            source: CaptureSourceDescription(kind: .display, displayName: "Display"),
            preparation: CapturePreparation(
                sourceDescription: CaptureSourceDescription(kind: .display, displayName: "Display"),
                pixelSize: PixelSize(width: 1920, height: 1080),
                scaleFactor: 2,
                frameRate: .fps60
            ),
            videoTrack: VideoTrackRecord(codec: .h264, pixelSize: PixelSize(width: 1920, height: 1080), frameRate: .fps60, averageBitrate: 16_000_000),
            fragments: [FragmentRecord(index: 0, byteOffset: 0, duration: FrameTimestamp(seconds: 3), videoFrames: 180, audioFrames: 0)],
            stats: RecordingStats(encodedFrames: 180, duration: FrameTimestamp(seconds: 3)),
            rawVideoFilename: layout.videoURL.lastPathComponent
        )
        try SessionStore().write(manifest, to: layout.manifestURL)

        let scanner = RecoveryScanner()
        let found = scanner.scan(root: root)
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.lastKnownDuration, FrameTimestamp(seconds: 3))

        let artifact = try scanner.recover(found[0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: artifact.videoURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.partialVideoURL.path))

        let recovered = try SessionStore().read(from: artifact.manifestURL)
        XCTAssertEqual(recovered.status, .interrupted)
        XCTAssertEqual(scanner.scan(root: root).count, 0, "A recovered session must not be reported again")
    }

    func testIgnoresFinalizedSessions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let layout = RecordingSessionLayout.make(
            root: root,
            date: Date(),
            source: CaptureSourceDescription(kind: .display, displayName: "Display")
        )
        try FileManager.default.createDirectory(at: layout.directory, withIntermediateDirectories: true)
        let manifest = RecordingManifest(
            status: .finalized,
            configuration: RecordingConfiguration(source: .display(DisplayIdentifier(rawValue: 1))),
            source: CaptureSourceDescription(kind: .display, displayName: "Display"),
            preparation: CapturePreparation(
                sourceDescription: CaptureSourceDescription(kind: .display, displayName: "Display"),
                pixelSize: PixelSize(width: 1920, height: 1080),
                scaleFactor: 2,
                frameRate: .fps60
            ),
            videoTrack: VideoTrackRecord(codec: .h264, pixelSize: PixelSize(width: 1920, height: 1080), frameRate: .fps60, averageBitrate: 16_000_000),
            rawVideoFilename: layout.videoURL.lastPathComponent
        )
        try SessionStore().write(manifest, to: layout.manifestURL)

        XCTAssertTrue(RecoveryScanner().scan(root: root).isEmpty)
    }
}
