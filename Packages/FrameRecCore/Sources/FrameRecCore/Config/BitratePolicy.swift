import Foundation

/// Turns a resolution + frame rate + quality preset into a bitrate.
///
/// One formula, one place. The old "just use 8 Mbps" approach wastes 4× the
/// disk on a 1280×720 capture and starves a 6K one.
public enum BitratePolicy {
    public static let minimumBitrate = 2_000_000
    public static let maximumBitrate = 160_000_000

    public static func bitrate(
        for size: PixelSize,
        frameRate: FrameRate,
        preset: BitratePreset,
        codec: VideoCodec
    ) -> Int {
        let megapixels = Double(size.pixelCount) / 1_000_000
        let pixelsPerSecond = megapixels * frameRate.value
        var bits = pixelsPerSecond * preset.bitsPerMegapixelPerSecond
        if codec == .hevc {
            bits *= 0.65
        }
        let clamped = min(Double(maximumBitrate), max(Double(minimumBitrate), bits))
        // Round to the nearest 100 kbps so the HUD shows a clean number.
        return Int((clamped / 100_000).rounded()) * 100_000
    }

    /// Bitrate for a fixed number of channels; AAC is transparent well below
    /// this, and the caps keep a stereo music track from being starved.
    public static func audioBitrate(channelCount: Int) -> Int {
        channelCount >= 2 ? 192_000 : 128_000
    }
}

/// Decides how many bytes a recording of a given length will need, so the app
/// can refuse to start with 200 MB free instead of failing ten minutes in.
public enum DiskBudget {
    public static func estimatedBytes(
        videoBitrate: Int,
        audioBitrates: [Int],
        duration: FrameTimestamp
    ) -> Int64 {
        let totalBits = Double(videoBitrate + audioBitrates.reduce(0, +)) * max(duration.seconds, 1)
        return Int64(totalBits / 8)
    }

    public static func requiredFreeBytes(forEstimated bytes: Int64) -> Int64 {
        // 1.5× headroom plus 512 MB for the composed pass and manifests.
        Int64(Double(bytes) * 1.5) + 512 * 1024 * 1024
    }
}
