import Foundation

/// An opaque, platform-owned buffer. Core never inspects pixels; it only moves
/// references around. On macOS this wraps a `CMSampleBuffer`, which is what
/// lets the encoder accept captured frames without a single pixel copy.
public protocol FrameBuffer: AnyObject {}

/// An opaque, platform-owned audio buffer (on macOS, a `CMSampleBuffer` of PCM).
public protocol AudioBufferPayload: AnyObject {}

/// A frame payload that carries a platform sample buffer without Core knowing
/// what one is. macOS stores a `CMSampleBuffer`; another platform stores
/// whatever it uses. The platform layer unwraps `storage` directly, so the hot
/// path still sees the original buffer with zero copies.
public final class OpaqueSampleBuffer: FrameBuffer, AudioBufferPayload {
    public let storage: AnyObject

    public init(_ storage: AnyObject) {
        self.storage = storage
    }
}

/// One captured video frame plus the metadata the engine needs to make
/// scheduling decisions.
public struct VideoFrame {
    public let timing: FrameTimestamp
    public let size: PixelSize
    public let sequence: UInt64
    public let buffer: FrameBuffer
    /// True when the system repeated the previous frame because nothing moved.
    /// Encoders can skip these without visual loss.
    public let isDuplicate: Bool

    public init(timing: FrameTimestamp, size: PixelSize, sequence: UInt64, buffer: FrameBuffer, isDuplicate: Bool = false) {
        self.timing = timing
        self.size = size
        self.sequence = sequence
        self.buffer = buffer
        self.isDuplicate = isDuplicate
    }
}

public struct AudioFrame {
    public let timing: FrameTimestamp
    public let track: AudioTrackKind
    public let sampleRate: Int
    public let channelCount: Int
    public let buffer: AudioBufferPayload

    public init(timing: FrameTimestamp, track: AudioTrackKind, sampleRate: Int, channelCount: Int, buffer: AudioBufferPayload) {
        self.timing = timing
        self.track = track
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.buffer = buffer
    }
}

// MARK: - Capture

/// A platform's screen capture implementation. macOS uses ScreenCaptureKit;
/// a future Windows backend would implement the same three methods.
public protocol CaptureBackend: AnyObject {
    var isRunning: Bool { get }

    /// Resolves the source and negotiates the real raster size and frame rate.
    /// Must be called before `start`.
    func prepare(configuration: RecordingConfiguration) async throws -> CapturePreparation

    /// Begins delivering frames. `video` and `audio` are invoked on a dedicated
    /// serial queue owned by the backend — never on the main thread, and never
    /// concurrently with each other.
    ///
    /// Async because the stream must be fully live before the engine arms the
    /// pipeline; starting it lazily costs the first ~300 ms of the take.
    func start(video: @escaping (VideoFrame) -> Void, audio: ((AudioFrame) -> Void)?) async throws

    /// Live frame-rate change without tearing down the stream.
    func update(frameRate: FrameRate)

    func stop() async
}

public protocol AudioFrameSource: AnyObject {
    /// Begins delivering microphone audio. The handler runs on the source's own
    /// serial queue.
    func start(settings: AudioSettings, handler: @escaping (AudioFrame) -> Void) throws
    func stop()
    /// 0…1 for the level meter, smoothed.
    var level: Double { get }
}

// MARK: - Sink

public struct VideoSinkFormat: Hashable, Sendable {
    public var codec: VideoCodec
    public var pixelSize: PixelSize
    public var frameRate: FrameRate
    public var averageBitrate: Int
    public var keyFrameIntervalSeconds: Double
    public var colorPrimaries: String

    public init(
        codec: VideoCodec,
        pixelSize: PixelSize,
        frameRate: FrameRate,
        averageBitrate: Int,
        keyFrameIntervalSeconds: Double = 2,
        colorPrimaries: String = "ITU_R_709_2"
    ) {
        self.codec = codec
        self.pixelSize = pixelSize
        self.frameRate = frameRate
        self.averageBitrate = averageBitrate
        self.keyFrameIntervalSeconds = keyFrameIntervalSeconds
        self.colorPrimaries = colorPrimaries
    }
}

public struct AudioSinkFormat: Hashable, Sendable {
    public var track: AudioTrackKind
    public var sampleRate: Int
    public var channelCount: Int
    public var bitrate: Int

    public init(track: AudioTrackKind, sampleRate: Int, channelCount: Int, bitrate: Int) {
        self.track = track
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.bitrate = bitrate
    }
}

/// Writes the container. On macOS this is `AVAssetWriter` in fragmented-MP4
/// mode; the protocol exists so the engine's back-pressure and drop accounting
/// can be tested against a fake that fails on command.
public protocol MediaSink: AnyObject {
    func open(configuration: RecordingConfiguration, video: VideoSinkFormat, audioTracks: [AudioSinkFormat]) throws
    func append(video frame: VideoFrame) throws
    func append(audio frame: AudioFrame) throws
    /// Durably closes the file and returns what was produced.
    func finish() async throws -> RecordingArtifact
    func cancel()
    var statistics: RecordingStats { get }
    /// Byte size on disk right now, for the live HUD.
    var currentByteSize: Int64 { get }
}

/// Optional capability: a sink that can report where each MP4 fragment starts.
/// macOS implements it so the manifest can carry forensic byte offsets; a
/// platform that cannot is free to ignore it.
public protocol FragmentReporting: AnyObject {
    var fragmentRecords: [FragmentRecord] { get }
}

// MARK: - Composition

public struct CompositionRequest: Sendable {
    public var sourceURL: URL
    public var cursorTrackURL: URL?
    public var cameraURL: URL?
    /// How far into its own timeline the camera already was when the screen
    /// recording started. The bubble is shifted by this much so both tracks
    /// describe the same instant.
    public var cameraStartOffset: FrameTimestamp
    public var outputURL: URL
    public var cursor: CursorSettings
    public var camera: CameraSettings
    public var video: VideoSettings
    public var preparation: CapturePreparation

    public init(
        sourceURL: URL,
        cursorTrackURL: URL?,
        cameraURL: URL?,
        cameraStartOffset: FrameTimestamp = .zero,
        outputURL: URL,
        cursor: CursorSettings,
        camera: CameraSettings,
        video: VideoSettings,
        preparation: CapturePreparation
    ) {
        self.sourceURL = sourceURL
        self.cursorTrackURL = cursorTrackURL
        self.cameraURL = cameraURL
        self.cameraStartOffset = cameraStartOffset
        self.outputURL = outputURL
        self.cursor = cursor
        self.camera = camera
        self.video = video
        self.preparation = preparation
    }
}

/// Renders the cursor track (and optionally the camera) onto the captured
/// video. Kept behind a protocol because the Metal implementation is macOS
/// specific while the orchestration around it is not.
public protocol Compositor: AnyObject {
    func compose(_ request: CompositionRequest, progress: (@Sendable (Double) -> Void)?) async throws
}

// MARK: - Cursor recording

public struct CursorTrackSummary: Hashable, Sendable {
    public var url: URL
    public var sampleCount: Int
    public var clickCount: Int
    public var duration: FrameTimestamp

    public init(url: URL, sampleCount: Int, clickCount: Int, duration: FrameTimestamp) {
        self.url = url
        self.sampleCount = sampleCount
        self.clickCount = clickCount
        self.duration = duration
    }
}

public protocol CursorTrackRecorder: AnyObject {
    /// `origin` is the display-local point that maps to the recorded frame's
    /// top-left corner, so region recordings store display coordinates and the
    /// compositor can offset them back.
    func start(
        settings: CursorSettings,
        display: DisplayIdentifier,
        scaleFactor: Double,
        origin: PixelPoint,
        outputURL: URL
    ) throws

    func stop() -> CursorTrackSummary?
}

// MARK: - Camera

public struct CameraTrackInfo: Hashable, Sendable {
    public var url: URL
    public var pixelSize: PixelSize
    public var duration: FrameTimestamp
    public var startOffset: FrameTimestamp

    public init(url: URL, pixelSize: PixelSize, duration: FrameTimestamp, startOffset: FrameTimestamp) {
        self.url = url
        self.pixelSize = pixelSize
        self.duration = duration
        self.startOffset = startOffset
    }
}

public protocol CameraRecorder: AnyObject {
    func start(settings: CameraSettings, outputURL: URL) async throws -> CameraTrackInfo
    func stop() async -> CameraTrackInfo?
}

// MARK: - Environment

/// Time source. Injected so tests can drive a recording without sleeping.
public protocol MonotonicClock: AnyObject {
    func now() -> FrameTimestamp
}

public final class SystemMonotonicClock: MonotonicClock, @unchecked Sendable {
    public init() {}

    public func now() -> FrameTimestamp {
        FrameTimestamp(seconds: ProcessInfo.processInfo.systemUptime)
    }
}

public protocol PermissionService: AnyObject {
    func status(of kind: PermissionKind) -> PermissionStatus
    func request(_ kind: PermissionKind) async -> PermissionStatus
    func openSystemSettings(for kind: PermissionKind)
    /// Whether the system recently reset the screen-recording grant because the
    /// binary changed. Surfaced as a one-time prompt rather than a silent black
    /// frame, which is the classic screen-recorder support ticket.
    func requiresRestartToApplyScreenRecording() -> Bool
    /// True while a system consent prompt from the last screen-recording request
    /// is still on screen. Callers use it to stay quiet instead of stacking their
    /// own explanation on top of the system one.
    var screenRecordingPromptIsShowing: Bool { get }
    /// Re-derives the screen-recording answer from the component that actually
    /// captures (ScreenCaptureKit), without showing any UI. `status` can then
    /// report the verified value for the rest of the process lifetime.
    @discardableResult
    func verifyScreenRecordingAccess() async -> Bool
}

extension PermissionService {
    public var screenRecordingPromptIsShowing: Bool { false }

    @discardableResult
    public func verifyScreenRecordingAccess() async -> Bool {
        status(of: .screenRecording).isUsable
    }
}

/// Live device enumeration, so the settings UI never hard-codes hardware names.
public protocol DeviceCatalog: AnyObject {
    func microphones() -> [AudioDevice]
    func cameras() -> [VideoDevice]
}

public struct AudioDevice: Hashable, Sendable, Identifiable, Codable {
    public var id: String
    public var name: String
    public var isDefault: Bool

    public init(id: String, name: String, isDefault: Bool) {
        self.id = id
        self.name = name
        self.isDefault = isDefault
    }
}

public struct VideoDevice: Hashable, Sendable, Identifiable, Codable {
    public var id: String
    public var name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

// MARK: - Composition plan

/// A resolved, testable description of the cursor overlay for one output frame.
/// The renderer turns this into draw calls; the maths lives here so it can be
/// unit tested without a GPU.
public struct CursorRenderState: Equatable, Sendable {
    public var position: PixelPoint
    public var isVisible: Bool
    public var activeHighlights: [ClickHighlight]
    /// 0…1, fades the oldest highlight out over its last 25 %.
    public var highlightOpacity: Double

    public init(position: PixelPoint, isVisible: Bool, activeHighlights: [ClickHighlight], highlightOpacity: Double) {
        self.position = position
        self.isVisible = isVisible
        self.activeHighlights = activeHighlights
        self.highlightOpacity = highlightOpacity
    }

    public static let hidden = CursorRenderState(
        position: .zero,
        isVisible: false,
        activeHighlights: [],
        highlightOpacity: 0
    )
}

public enum CursorRenderPlanner {
    /// Resolves the cursor state for an output frame at `timestamp`.
    ///
    /// - Parameters:
    ///   - samples: the recorded track, sorted by time.
    ///   - origin: display-local point that maps to the frame's top-left corner.
    ///   - scaleFactor: display backing scale, converts points to output pixels.
    public static func state(
        at timestamp: FrameTimestamp,
        samples: [CursorSample],
        origin: PixelPoint,
        scaleFactor: Double,
        settings: CursorSettings
    ) -> CursorRenderState {
        guard let index = CursorTrackCodec.index(of: timestamp, in: samples) else {
            return .hidden
        }
        let sample = samples[index]
        // `scaleFactor` maps points to output pixels. `cursorScale` is a size
        // preference only: multiplying the coordinates by it moved the pointer
        // away from the real click point (1.15x put a 4K cursor 300 px off).
        let position = PixelPoint(
            x: (sample.x - origin.x) * scaleFactor,
            y: (sample.y - origin.y) * scaleFactor
        )

        guard settings.highlightsClicks else {
            return CursorRenderState(position: position, isVisible: sample.visible, activeHighlights: [], highlightOpacity: 1)
        }

        var highlights: [ClickHighlight] = []
        var cursor = index
        while cursor >= 0 {
            let candidate = samples[cursor]
            if candidate.button != nil {
                let age = timestamp - candidate.timestamp
                if age < settings.clickHighlightDuration {
                    highlights.append(
                        ClickHighlight(
                            timestamp: candidate.timestamp,
                            position: PixelPoint(
                                x: (candidate.x - origin.x) * scaleFactor,
                                y: (candidate.y - origin.y) * scaleFactor
                            ),
                            button: candidate.button ?? .left
                        )
                    )
                } else if age >= settings.clickHighlightDuration {
                    break
                }
            }
            // Only walk back as far as the highlight window allows.
            if timestamp - candidate.timestamp >= settings.clickHighlightDuration { break }
            cursor -= 1
        }

        let newest = highlights.first
        let opacity: Double
        if let newest {
            let age = (timestamp - newest.timestamp).seconds
            let total = max(settings.clickHighlightDuration.seconds, 0.001)
            let progress = min(1, age / total)
            opacity = progress > 0.75 ? max(0, 1 - (progress - 0.75) / 0.25) : 1
        } else {
            opacity = 0
        }

        return CursorRenderState(
            position: position,
            isVisible: sample.visible,
            activeHighlights: highlights,
            highlightOpacity: opacity
        )
    }
}
