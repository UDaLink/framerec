import Foundation
import FrameRecCore

/// Everything the orchestrator needs from the outside world.
///
/// The engine owns no platform API. Capture, encoding, audio and permissions are
/// injected so the whole session lifecycle can be tested with fakes.
public struct RecordingDependencies {
    public var makeCapture: () -> CaptureBackend
    public var makeSink: (RecordingConfiguration, RecordingSessionLayout) -> MediaSink
    public var makeMicrophone: () -> AudioFrameSource
    public var permissions: PermissionService
    public var clock: MonotonicClock
    public var recordingsRoot: URL
    public var sessionStore: SessionStore

    public init(
        makeCapture: @escaping () -> CaptureBackend,
        makeSink: @escaping (RecordingConfiguration, RecordingSessionLayout) -> MediaSink,
        makeMicrophone: @escaping () -> AudioFrameSource = { NoopAudioSource() },
        permissions: PermissionService,
        clock: MonotonicClock = SystemMonotonicClock(),
        recordingsRoot: URL,
        sessionStore: SessionStore = SessionStore()
    ) {
        self.makeCapture = makeCapture
        self.makeSink = makeSink
        self.makeMicrophone = makeMicrophone
        self.permissions = permissions
        self.clock = clock
        self.recordingsRoot = recordingsRoot
        self.sessionStore = sessionStore
    }
}

/// A source that never emits audio. Useful for headless tests and for a
/// platform without microphone support.
public final class NoopAudioSource: AudioFrameSource {
    public init() {}
    public func start(settings: AudioSettings, handler: @escaping (AudioFrame) -> Void) throws {}
    public func stop() {}
    public var level: Double { 0 }
}
