import Foundation
import FrameRecCore

/// Where a single recording lives on disk.
///
/// One folder per take. That is the only layout that survives contact with real
/// use: a take owns a video, a cursor track, a camera file, a manifest and later
/// a composed result, and users move, rename and share those folders as units.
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
    public var rawVideoURL: URL { directory.appendingPathComponent(FileNaming.rawVideoName(stem: stem)) }
    public var composedVideoURL: URL { directory.appendingPathComponent(FileNaming.composedVideoName(stem: stem)) }
    public var cursorTrackURL: URL { directory.appendingPathComponent(FileNaming.cursorTrackName(stem: stem)) }
    public var cameraURL: URL { directory.appendingPathComponent(FileNaming.cameraName(stem: stem)) }
    public var gifURL: URL { directory.appendingPathComponent(FileNaming.gifName(stem: stem)) }
    public var rawArchiveDirectory: URL { directory.appendingPathComponent(FileNaming.rawSubdirectory, isDirectory: true) }

    public func archivedRawVideoURL() -> URL {
        rawArchiveDirectory.appendingPathComponent(FileNaming.rawVideoName(stem: stem))
    }

    /// A short identifier used in logs and diagnostics.
    public var identifier: String { stem }
}
