import Foundation
import FrameRecCore

/// Reads and writes the sidecar manifest.
///
/// Writes are atomic (write to a sibling temp file, then `replaceItem`), because
/// the whole point of this file is to survive a crash. A torn manifest is worse
/// than a missing one: it makes recovery guess.
public struct SessionStore: Sendable {
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    public func write(_ manifest: RecordingManifest, to url: URL) throws {
        let data = try encoder.encode(manifest)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).tmp")
        try data.write(to: temporary, options: .atomic)
        if FileManager.default.fileExists(atPath: url.path) {
            _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
        } else {
            try FileManager.default.moveItem(at: temporary, to: url)
        }
    }

    public func read(from url: URL) throws -> RecordingManifest {
        let data = try Data(contentsOf: url)
        return try decoder.decode(RecordingManifest.self, from: data)
    }

    public func readIfPresent(from url: URL) -> RecordingManifest? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? read(from: url)
    }
}
