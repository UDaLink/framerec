import Foundation

/// The sidecar written next to every recording. It exists for three reasons:
/// to make a crash recoverable in milliseconds, to let the library explain what
/// a file is without decoding it, and to give the compositor the parameters it
/// needs without guessing.
public struct RecordingManifest: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public enum Status: String, Codable, Sendable {
        case preparing
        case recording
        case finalized
        /// The process died or the machine lost power mid-recording.
        case interrupted
    }

    public var version: Int
    public var sessionID: UUID
    public var createdAt: Date
    public var finishedAt: Date?
    public var status: Status
    public var configuration: RecordingConfiguration
    public var source: CaptureSourceDescription
    public var preparation: CapturePreparation
    public var videoTrack: VideoTrackRecord
    public var audioTracks: [AudioTrackRecord]
    public var fragments: [FragmentRecord]
    public var stats: RecordingStats
    public var cursorTrackFilename: String?
    public var cameraFilename: String?
    public var rawVideoFilename: String
    public var composedVideoFilename: String?

    public init(
        sessionID: UUID = UUID(),
        createdAt: Date = Date(),
        status: Status = .preparing,
        configuration: RecordingConfiguration,
        source: CaptureSourceDescription,
        preparation: CapturePreparation,
        videoTrack: VideoTrackRecord,
        audioTracks: [AudioTrackRecord] = [],
        fragments: [FragmentRecord] = [],
        stats: RecordingStats = .zero,
        cursorTrackFilename: String? = nil,
        cameraFilename: String? = nil,
        rawVideoFilename: String,
        composedVideoFilename: String? = nil
    ) {
        self.version = Self.currentVersion
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.finishedAt = nil
        self.status = status
        self.configuration = configuration
        self.source = source
        self.preparation = preparation
        self.videoTrack = videoTrack
        self.audioTracks = audioTracks
        self.fragments = fragments
        self.stats = stats
        self.cursorTrackFilename = cursorTrackFilename
        self.cameraFilename = cameraFilename
        self.rawVideoFilename = rawVideoFilename
        self.composedVideoFilename = composedVideoFilename
    }

    public static let manifestFilename = "recording.json"

    public var duration: FrameTimestamp { stats.duration }
}

public struct VideoTrackRecord: Codable, Sendable, Equatable {
    public var codec: VideoCodec
    public var pixelSize: PixelSize
    public var frameRate: FrameRate
    public var averageBitrate: Int

    public init(codec: VideoCodec, pixelSize: PixelSize, frameRate: FrameRate, averageBitrate: Int) {
        self.codec = codec
        self.pixelSize = pixelSize
        self.frameRate = frameRate
        self.averageBitrate = averageBitrate
    }
}

public struct AudioTrackRecord: Codable, Sendable, Equatable {
    public var kind: AudioTrackKind
    public var sampleRate: Int
    public var channelCount: Int
    public var bitrate: Int

    public init(kind: AudioTrackKind, sampleRate: Int, channelCount: Int, bitrate: Int) {
        self.kind = kind
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.bitrate = bitrate
    }
}

/// One MP4 fragment. `byteOffset` is where the `moof` box starts, which is what
/// makes a forensic recovery possible even if the file header is damaged.
public struct FragmentRecord: Codable, Sendable, Equatable {
    public var index: Int
    public var byteOffset: Int64
    public var duration: FrameTimestamp
    public var videoFrames: Int
    public var audioFrames: Int

    public init(index: Int, byteOffset: Int64, duration: FrameTimestamp, videoFrames: Int, audioFrames: Int) {
        self.index = index
        self.byteOffset = byteOffset
        self.duration = duration
        self.videoFrames = videoFrames
        self.audioFrames = audioFrames
    }
}

public struct RecordingStats: Codable, Sendable, Equatable {
    public var capturedFrames: UInt64
    public var encodedFrames: UInt64
    public var droppedFrames: UInt64
    public var bytesWritten: Int64
    public var duration: FrameTimestamp
    public var peakBitrate: Double

    public init(
        capturedFrames: UInt64 = 0,
        encodedFrames: UInt64 = 0,
        droppedFrames: UInt64 = 0,
        bytesWritten: Int64 = 0,
        duration: FrameTimestamp = .zero,
        peakBitrate: Double = 0
    ) {
        self.capturedFrames = capturedFrames
        self.encodedFrames = encodedFrames
        self.droppedFrames = droppedFrames
        self.bytesWritten = bytesWritten
        self.duration = duration
        self.peakBitrate = peakBitrate
    }

    public static let zero = RecordingStats()

    public var averageBitrate: Double {
        duration.seconds > 0 ? Double(bytesWritten) * 8 / duration.seconds : 0
    }

    public var dropRate: Double {
        capturedFrames == 0 ? 0 : Double(droppedFrames) / Double(capturedFrames)
    }
}

/// What a finished session produced, in the order the UI should present it.
public struct RecordingArtifact: Codable, Sendable, Equatable, Hashable {
    public var sessionID: UUID
    /// The cursor-free original. Always present.
    public var rawVideoURL: URL
    /// The share-ready file with the cursor composited in. Optional.
    public var composedVideoURL: URL?
    public var cursorTrackURL: URL?
    public var cameraURL: URL?
    public var manifestURL: URL
    public var duration: FrameTimestamp
    public var byteSize: Int64
    public var pixelSize: PixelSize
    public var sourceSummary: String
    public var createdAt: Date

    public init(
        sessionID: UUID,
        rawVideoURL: URL,
        composedVideoURL: URL? = nil,
        cursorTrackURL: URL? = nil,
        cameraURL: URL? = nil,
        manifestURL: URL,
        duration: FrameTimestamp,
        byteSize: Int64,
        pixelSize: PixelSize,
        sourceSummary: String,
        createdAt: Date
    ) {
        self.sessionID = sessionID
        self.rawVideoURL = rawVideoURL
        self.composedVideoURL = composedVideoURL
        self.cursorTrackURL = cursorTrackURL
        self.cameraURL = cameraURL
        self.manifestURL = manifestURL
        self.duration = duration
        self.byteSize = byteSize
        self.pixelSize = pixelSize
        self.sourceSummary = sourceSummary
        self.createdAt = createdAt
    }

    /// The file a user would drag into a chat window.
    public var shareableURL: URL { composedVideoURL ?? rawVideoURL }
}
