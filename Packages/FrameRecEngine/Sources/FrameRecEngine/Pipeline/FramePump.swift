import Foundation
import FrameRecCore

/// Normalises captured timestamps before they reach the encoder.
///
/// Three jobs, all of which have caused real bugs in shipping recorders:
///
/// 1. **Rebase to zero.** ScreenCaptureKit timestamps come from the host clock
///    and can start anywhere; encoders want a stream that begins at zero.
/// 2. **Collapse paused intervals.** Without this, pausing for a minute leaves
///    a minute-long gap of frozen video. The offset is derived from the frame
///    timestamps themselves rather than the wall clock, so it stays exact even
///    if the capture clock and `systemUptime` drift apart.
/// 3. **Reject non-monotonic frames.** Duplicate or backwards timestamps make
///    AVAssetWriter drop the rest of the file, silently.
public struct FramePump: Sendable {
    public private(set) var capturedFrames: UInt64 = 0
    public private(set) var emittedFrames: UInt64 = 0
    public private(set) var droppedFrames: UInt64 = 0
    public private(set) var firstCaptureTimestamp: FrameTimestamp?

    public var frameInterval: FrameTimestamp = FrameRate.fps60.frameDuration

    private var offset: FrameTimestamp = .zero
    private var lastEmitted: FrameTimestamp?
    private var pendingResume = false

    public init() {}

    /// Total time removed from the timeline because the user paused.
    public var accumulatedOffset: FrameTimestamp { offset }

    /// Call when recording resumes from a pause. The next ingested frame
    /// recomputes the offset so the output timeline continues seamlessly.
    public mutating func noteResume() {
        pendingResume = true
    }

    /// Returns the frame to encode, or nil when it must be dropped.
    public mutating func ingest(_ frame: VideoFrame) -> VideoFrame? {
        capturedFrames += 1
        if firstCaptureTimestamp == nil {
            firstCaptureTimestamp = frame.timing
        }
        guard let origin = firstCaptureTimestamp else { return nil }

        if pendingResume, let lastEmitted {
            let target = lastEmitted + frameInterval
            let rawPosition = frame.timing - origin
            let candidate = rawPosition - target
            if candidate > offset {
                offset = candidate
            }
            pendingResume = false
        }

        let adjusted = (frame.timing - origin).clampedSubtracting(offset)

        if let lastEmitted, adjusted <= lastEmitted {
            droppedFrames += 1
            return nil
        }

        lastEmitted = adjusted
        emittedFrames += 1
        return VideoFrame(
            timing: adjusted,
            size: frame.size,
            sequence: frame.sequence,
            buffer: frame.buffer,
            isDuplicate: frame.isDuplicate
        )
    }

    /// Rebases an audio timestamp the same way video is rebased.
    public func rebase(audio timestamp: FrameTimestamp) -> FrameTimestamp? {
        guard let origin = firstCaptureTimestamp else { return nil }
        return (timestamp - origin).clampedSubtracting(offset)
    }

    public var statistics: RecordingStats {
        RecordingStats(
            capturedFrames: capturedFrames,
            encodedFrames: emittedFrames,
            droppedFrames: droppedFrames,
            bytesWritten: 0,
            duration: lastEmitted ?? .zero,
            peakBitrate: 0
        )
    }
}

/// A cheap, allocation-free rate estimator for the HUD. A one-pole filter keeps
/// the displayed bitrate from flickering while still reacting within ~2 s.
public struct BitrateMeter: Sendable {
    private var lastBytes: Int64 = 0
    private var lastSampleTime: FrameTimestamp?
    private var smoothed: Double = 0
    private let smoothing: Double

    public init(smoothing: Double = 0.15) {
        self.smoothing = smoothing
    }

    public mutating func update(totalBytes: Int64, at now: FrameTimestamp) -> Double {
        guard let lastSampleTime else {
            self.lastSampleTime = now
            lastBytes = totalBytes
            return 0
        }
        let elapsed = (now - lastSampleTime).seconds
        guard elapsed >= 0.2 else { return smoothed }
        let delta = Double(totalBytes - lastBytes)
        let instant = delta * 8 / elapsed
        smoothed = smoothed == 0 ? instant : smoothed + (instant - smoothed) * smoothing
        self.lastSampleTime = now
        lastBytes = totalBytes
        return max(0, smoothed)
    }

    public var value: Double { smoothed }
}

/// A tiny reference box so value types can be mutated from `let` storage while
/// staying out of the public API.
final class ValueBox<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}
