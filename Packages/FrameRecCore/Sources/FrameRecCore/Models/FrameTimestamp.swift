import Foundation

/// A point in time expressed in nanoseconds.
///
/// The core module never imports CoreMedia, so every timestamp that crosses a
/// module boundary uses this type. Platform layers convert to and from `CMTime`
/// at the edge, which is a single multiplication.
public struct FrameTimestamp: Hashable, Sendable, Comparable, Codable, CustomStringConvertible {
    public var nanoseconds: Int64

    public init(nanoseconds: Int64) {
        self.nanoseconds = nanoseconds
    }

    public init(seconds: Double) {
        self.nanoseconds = Int64((seconds * 1_000_000_000).rounded())
    }

    public init(milliseconds: Int64) {
        self.nanoseconds = milliseconds * 1_000_000
    }

    public static let zero = FrameTimestamp(nanoseconds: 0)

    public var seconds: Double {
        Double(nanoseconds) / 1_000_000_000
    }

    public var milliseconds: Double {
        seconds * 1_000
    }

    public var microseconds: Int64 {
        nanoseconds / 1_000
    }

    public var description: String {
        String(format: "%.3fs", seconds)
    }

    public static func < (lhs: FrameTimestamp, rhs: FrameTimestamp) -> Bool {
        lhs.nanoseconds < rhs.nanoseconds
    }

    public static func + (lhs: FrameTimestamp, rhs: FrameTimestamp) -> FrameTimestamp {
        FrameTimestamp(nanoseconds: lhs.nanoseconds + rhs.nanoseconds)
    }

    public static func - (lhs: FrameTimestamp, rhs: FrameTimestamp) -> FrameTimestamp {
        FrameTimestamp(nanoseconds: lhs.nanoseconds - rhs.nanoseconds)
    }

    public static func += (lhs: inout FrameTimestamp, rhs: FrameTimestamp) {
        lhs.nanoseconds += rhs.nanoseconds
    }

    public static func -= (lhs: inout FrameTimestamp, rhs: FrameTimestamp) {
        lhs.nanoseconds -= rhs.nanoseconds
    }

    /// Subtracts `other` without ever going negative. Used when collapsing
    /// paused intervals out of the recorded timeline.
    public func clampedSubtracting(_ other: FrameTimestamp) -> FrameTimestamp {
        FrameTimestamp(nanoseconds: max(0, nanoseconds - other.nanoseconds))
    }

    /// Formats as `mm:ss`, or `h:mm:ss` once the duration passes an hour.
    public var clockString: String {
        let total = max(0, Int(seconds.rounded(.down)))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        }
        return String(format: "%02d:%02d", minutes, secs)
    }
}

/// Frame rate expressed as an exact rational so that 29.97 and 59.94 stay exact.
public struct FrameRate: Hashable, Sendable, Codable, CustomStringConvertible {
    public let numerator: Int32
    public let denominator: Int32

    public init(numerator: Int32, denominator: Int32 = 1) {
        precondition(numerator > 0 && denominator > 0, "Frame rate must be positive")
        self.numerator = numerator
        self.denominator = denominator
    }

    public static let fps24 = FrameRate(numerator: 24)
    public static let fps30 = FrameRate(numerator: 30)
    public static let fps60 = FrameRate(numerator: 60)
    public static let fps120 = FrameRate(numerator: 120)

    public var value: Double {
        Double(numerator) / Double(denominator)
    }

    public var frameDurationNanoseconds: Int64 {
        Int64((1_000_000_000 * Double(denominator) / Double(numerator)).rounded())
    }

    public var frameDuration: FrameTimestamp {
        FrameTimestamp(nanoseconds: frameDurationNanoseconds)
    }

    public var description: String {
        denominator == 1 ? "\(numerator)fps" : String(format: "%.2ffps", value)
    }

    /// The frame rate closest to `value` from a small table of broadcast rates.
    public static func closest(to value: Double) -> FrameRate {
        let candidates: [FrameRate] = [
            .fps24,
            FrameRate(numerator: 30_000, denominator: 1_001),
            .fps30,
            FrameRate(numerator: 60_000, denominator: 1_001),
            .fps60,
            .fps120
        ]
        return candidates.min { abs($0.value - value) < abs($1.value - value) } ?? .fps60
    }
}
