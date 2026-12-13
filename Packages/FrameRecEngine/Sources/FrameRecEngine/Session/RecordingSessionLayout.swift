import Foundation
import FrameRecCore

/// Where a single recording lives on disk.
///
/// One folder per take. A take owns a video, an optional camera file, a
/// manifest and an optional GIF. Cursor and click work happens in the video
/// pipeline, so there is no sidecar to keep in step.
public struct RecordingSessionLayout: Sendable, Equatable {
    public let directory: URL
    public let stem: String

    public init(directory: URL, stem: String) {
        self.directory = directory
        self.stem = stem
    }

    public static func make(
        root: URL,
        date: Date,
        source: CaptureSourceDescription,
        fileStem: String? = nil
    ) -> RecordingSessionLayout {
        let stem = fileStem.map(FileNaming.sanitize) ?? FileNaming.stem(for: date, source: source)
        return RecordingSessionLayout(directory: root.appendingPathComponent(stem, isDirectory: true), stem: stem)
    }

    public var manifestURL: URL { directory.appendingPathComponent(RecordingManifest.manifestFilename) }
    public var partialVideoURL: URL { directory.appendingPathComponent("\(stem).partial.mp4") }
    public var videoURL: URL { directory.appendingPathComponent(FileNaming.videoName(stem: stem)) }
    public var cameraURL: URL { directory.appendingPathComponent(FileNaming.cameraName(stem: stem)) }
    public var gifURL: URL { directory.appendingPathComponent(FileNaming.gifName(stem: stem)) }

    /// A short identifier used in logs and diagnostics.
    public var identifier: String { stem }
}
