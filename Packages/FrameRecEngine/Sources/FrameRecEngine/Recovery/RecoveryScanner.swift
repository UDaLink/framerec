import Foundation
import FrameRecCore

/// A take whose process died before it could close itself.
public struct InterruptedSession: Sendable {
    public var sessionDirectory: URL
    public var manifest: RecordingManifest
    public var partialVideoURL: URL
    public var bytesOnDisk: Int64

    public var lastKnownDuration: FrameTimestamp {
        let fromFragments = manifest.fragments.reduce(FrameTimestamp.zero) { $0 + $1.duration }
        return max(fromFragments, manifest.stats.duration)
    }
}

/// Finds and finishes takes that never got to say goodbye.
///
/// The work is small because the capture format does the hard part: a
/// fragmented MP4 is playable up to its last closed fragment, so recovery is a
/// rename and a manifest update rather than a remux. That is the whole reason
/// the format was chosen.
public struct RecoveryScanner: Sendable {
    private let store: SessionStore

    public init(store: SessionStore = SessionStore()) {
        self.store = store
    }

    /// Byte count for a file, or nil when nothing is there.
    static func fileSize(_ url: URL) -> Int64? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attributes[.size] as? NSNumber
        else { return nil }
        return number.int64Value
    }

    public func scan(root: URL) -> [InterruptedSession] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var sessions: [InterruptedSession] = []
        for entry in entries {
            let values = try? entry.resourceValues(forKeys: [.isDirectoryKey])
            guard values?.isDirectory == true else { continue }
            let manifestURL = entry.appendingPathComponent(RecordingManifest.manifestFilename)
            guard let manifest = store.readIfPresent(from: manifestURL) else { continue }
            // Only sessions that never closed themselves are recovery candidates.
            // `.interrupted` means we already processed it and the library owns it.
            guard manifest.status == .recording || manifest.status == .preparing else { continue }

            let partial = entry.appendingPathComponent("\(stem(for: manifest, in: entry)).partial.mp4")
            let fallback = entry.appendingPathComponent("\(stem(for: manifest, in: entry)).mp4")
            let candidate = fileManager.fileExists(atPath: partial.path) ? partial : fallback
            guard fileManager.fileExists(atPath: candidate.path) else { continue }

            let size = (try? fileManager.attributesOfItem(atPath: candidate.path)[.size] as? NSNumber)?.int64Value ?? 0
            sessions.append(
                InterruptedSession(
                    sessionDirectory: entry,
                    manifest: manifest,
                    partialVideoURL: candidate,
                    bytesOnDisk: size
                )
            )
        }
        return sessions.sorted { $0.manifest.createdAt > $1.manifest.createdAt }
    }

    /// Renames the partial file and marks the manifest. Idempotent: running it
    /// twice yields the same result.
    public func recover(_ session: InterruptedSession) throws -> RecordingArtifact {
        let fileManager = FileManager.default
        let base = stem(for: session.manifest, in: session.sessionDirectory)
        let destination = session.sessionDirectory.appendingPathComponent(FileNaming.rawVideoName(stem: base))

        if session.partialVideoURL != destination,
           fileManager.fileExists(atPath: session.partialVideoURL.path) {
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: session.partialVideoURL, to: destination)
        }

        var manifest = session.manifest
        manifest.status = .interrupted
        manifest.finishedAt = Date()
        manifest.stats.duration = session.lastKnownDuration
        manifest.stats.bytesWritten = session.bytesOnDisk
        try store.write(manifest, to: session.sessionDirectory.appendingPathComponent(RecordingManifest.manifestFilename))

        return artifact(from: manifest, in: session.sessionDirectory)
    }

    /// Best-effort cleanup for sessions that never encoded a frame.
    public func discardEmptySessions(root: URL) {
        for session in scan(root: root) where session.manifest.stats.encodedFrames == 0 && session.bytesOnDisk < 4096 {
            try? FileManager.default.removeItem(at: session.sessionDirectory)
        }
    }

    func stem(for manifest: RecordingManifest, in directory: URL) -> String {
        let raw = manifest.rawVideoFilename
        if raw.hasSuffix(".mp4") {
            return String(raw.dropLast(4))
        }
        return directory.lastPathComponent
    }

    func artifact(from manifest: RecordingManifest, in directory: URL) -> RecordingArtifact {
        let base = stem(for: manifest, in: directory)
        let raw = directory.appendingPathComponent(FileNaming.rawVideoName(stem: base))
        let composed = manifest.composedVideoFilename.map { directory.appendingPathComponent($0) }
        let cursor = manifest.cursorTrackFilename.map { directory.appendingPathComponent($0) }
        let camera = manifest.cameraFilename.map { directory.appendingPathComponent($0) }
        // The take can live in three places: the clean file at the session root,
        // the composed render, or the archived raw copy under raw/ once the pass
        // has finished. Report the first one that exists so history never shows
        // a finished 30-second take as "0 KB".
        let layout = RecordingSessionLayout(directory: directory, stem: base)
        let size = Self.fileSize(raw)
            ?? Self.fileSize(layout.archivedRawVideoURL())
            ?? composed.flatMap(Self.fileSize)
            ?? 0

        return RecordingArtifact(
            sessionID: manifest.sessionID,
            rawVideoURL: raw,
            composedVideoURL: composed.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
            cursorTrackURL: cursor.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
            cameraURL: camera.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil },
            manifestURL: directory.appendingPathComponent(RecordingManifest.manifestFilename),
            duration: manifest.stats.duration,
            byteSize: size,
            pixelSize: manifest.videoTrack.pixelSize,
            sourceSummary: manifest.source.summary,
            createdAt: manifest.createdAt
        )
    }
}

/// Read-only view over the recordings folder for the history window.
public struct RecordingLibrary: Sendable {
    private let scanner: RecoveryScanner
    private let store: SessionStore

    public init(store: SessionStore = SessionStore()) {
        self.scanner = RecoveryScanner(store: store)
        self.store = store
    }

    public func artifacts(in root: URL) -> [RecordingArtifact] {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var results: [RecordingArtifact] = []
        for entry in entries {
            let manifestURL = entry.appendingPathComponent(RecordingManifest.manifestFilename)
            guard let manifest = store.readIfPresent(from: manifestURL) else { continue }
            guard manifest.status == .finalized || manifest.status == .interrupted else { continue }
            results.append(scanner.artifact(from: manifest, in: entry))
        }
        return results.sorted { $0.createdAt > $1.createdAt }
    }

    public func totalBytes(in root: URL) -> Int64 {
        artifacts(in: root).reduce(0) { $0 + $1.byteSize }
    }

    public func delete(_ artifact: RecordingArtifact) throws {
        let directory = artifact.manifestURL.deletingLastPathComponent()
        try FileManager.default.removeItem(at: directory)
    }
}
