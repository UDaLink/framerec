import Foundation

/// One row of the cursor sidecar track.
///
/// The track is stored as newline-delimited JSON: it can be appended while
/// recording without keeping the whole file in memory, and a crash leaves at
/// most one truncated line, which the reader simply skips.
public struct CursorSample: Codable, Hashable, Sendable {
    /// Milliseconds since the first captured frame.
    public var t: Int64
    /// Position in display-local points, top-left origin.
    public var x: Double
    public var y: Double
    public var visible: Bool
    /// Present only on the frame where a click happened.
    public var button: ClickButton?

    public init(t: Int64, x: Double, y: Double, visible: Bool = true, button: ClickButton? = nil) {
        self.t = t
        self.x = x
        self.y = y
        self.visible = visible
        self.button = button
    }

    public var timestamp: FrameTimestamp { FrameTimestamp(milliseconds: t) }
    public var position: PixelPoint { PixelPoint(x: x, y: y) }
}

/// Read/write helpers for the JSONL cursor track. Pure Foundation so both the
/// recorder and the compositor share one implementation, and tests can cover it
/// without touching the screen.
public enum CursorTrackCodec {
    public static let fileExtension = "cursortrack.jsonl"

    public static func encode(_ samples: [CursorSample]) -> Data {
        var data = Data()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        for sample in samples {
            guard let line = try? encoder.encode(sample) else { continue }
            data.append(line)
            data.append(0x0A)
        }
        return data
    }

    public static func decode(_ data: Data) -> [CursorSample] {
        let decoder = JSONDecoder()
        var samples: [CursorSample] = []
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let bytes = base.assumingMemoryBound(to: UInt8.self)
            var lineStart = 0
            for index in 0..<raw.count where bytes[index] == 0x0A {
                let line = Data(bytes: bytes + lineStart, count: index - lineStart)
                lineStart = index + 1
                if let sample = try? decoder.decode(CursorSample.self, from: line) {
                    samples.append(sample)
                }
            }
        }
        return samples
    }

    /// Index of the last sample at or before `timestamp`. Binary search because
    /// the compositor does this once per output frame.
    public static func index(of timestamp: FrameTimestamp, in samples: [CursorSample]) -> Int? {
        guard !samples.isEmpty else { return nil }
        var low = 0
        var high = samples.count - 1
        var result: Int?
        while low <= high {
            let mid = (low + high) / 2
            if samples[mid].timestamp <= timestamp {
                result = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return result
    }
}

/// A recorded click, resolved against the cursor track for rendering.
public struct ClickHighlight: Hashable, Sendable {
    public var timestamp: FrameTimestamp
    public var position: PixelPoint
    public var button: ClickButton
}
