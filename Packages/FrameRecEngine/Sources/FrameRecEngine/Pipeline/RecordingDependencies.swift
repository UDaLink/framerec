import Foundation
import FrameRecCore

/// Everything the coordinator needs from the outside world, injected.
///
/// Backends are factories rather than instances because a capture backend is
/// configured for one specific display/window/region and is thrown away after
/// the take. Keeping them behind closures also means tests can substitute
/// fakes without a screen attached.
public struct RecordingDependencies {
    public var makeCapture: () -> CaptureBackend
    public var makeSink: (RecordingConfiguration, RecordingSessionLayout) -> MediaSink
    public var makeCursorRecorder: () -> CursorTrackRecorder?
    public var makeCameraRecorder: () -> CameraRecorder?
    public var makeMicrophone: () -> AudioFrameSource?
    public var compositor: Compositor?
    public var permissions: PermissionService
    public var clock: MonotonicClock
    public var recordingsRoot: URL
    public var sessionStore: SessionStore

    public init(
        makeCapture: @escaping () -> CaptureBackend,
        makeSink: @escaping (RecordingConfiguration, RecordingSessionLayout) -> MediaSink,
        makeCursorRecorder: @escaping () -> CursorTrackRecorder? = { nil },
        makeCameraRecorder: @escaping () -> CameraRecorder? = { nil },
        makeMicrophone: @escaping () -> AudioFrameSource? = { nil },
        compositor: Compositor? = nil,
        permissions: PermissionService,
        clock: MonotonicClock = SystemMonotonicClock(),
        recordingsRoot: URL = AppPaths.defaultRecordingsDirectory,
        sessionStore: SessionStore = SessionStore()
    ) {
        self.makeCapture = makeCapture
        self.makeSink = makeSink
        self.makeCursorRecorder = makeCursorRecorder
        self.makeCameraRecorder = makeCameraRecorder
        self.makeMicrophone = makeMicrophone
        self.compositor = compositor
        self.permissions = permissions
        self.clock = clock
        self.recordingsRoot = recordingsRoot
        self.sessionStore = sessionStore
    }
}
