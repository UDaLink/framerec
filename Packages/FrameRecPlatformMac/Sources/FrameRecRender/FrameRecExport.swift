import Foundation
import AVFoundation
import ImageIO
import UniformTypeIdentifiers
import FrameRecCore

/// GIF and thumbnail export. Neither touches the cursor pipeline: the video is
/// already final by the time it is written.
public enum FrameRecExport {
    /// Short, looping GIFs for pull requests and chat messages. Deliberately
    /// small: 12 fps, 720 px wide, one palette per frame.
    public static func gif(
        from videoURL: URL,
        to outputURL: URL,
        maxWidth: Int = 720,
        frameRate: Int = 12
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: videoURL)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = videoTracks.first else {
                throw FrameRecError.exportFailed("No video track for GIF export")
            }

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.01, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.01, preferredTimescale: 600)
            let natural = try await track.load(.naturalSize)
            let scale = min(1, Double(maxWidth) / max(1, Double(natural.width)))
            generator.maximumSize = CGSize(width: natural.width * scale, height: natural.height * scale)

            let duration = try await asset.load(.duration).seconds
            guard duration > 0 else {
                throw FrameRecError.exportFailed("The recording is empty")
            }

            guard let destination = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                UTType.gif.identifier as CFString,
                0,
                nil
            ) else {
                throw FrameRecError.exportFailed("Could not create the GIF")
            }

            let frameCount = max(1, Int(duration * Double(frameRate)))
            let delay = 1.0 / Double(frameRate)
            CGImageDestinationSetProperties(destination, [
                kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFLoopCount: 0
                ]
            ] as CFDictionary)

            for index in 0..<frameCount {
                let seconds = Double(index) * delay
                let time = CMTime(seconds: seconds, preferredTimescale: 600)
                if let image = try? generator.copyCGImage(at: time, actualTime: nil) {
                    CGImageDestinationAddImage(destination, image, [
                        kCGImagePropertyGIFDictionary: [
                            kCGImagePropertyGIFDelayTime: delay,
                            kCGImagePropertyGIFUnclampedDelayTime: delay
                        ]
                    ] as CFDictionary)
                }
            }

            guard CGImageDestinationFinalize(destination) else {
                throw FrameRecError.exportFailed("Could not finish the GIF")
            }
        }.value
    }

    public static func thumbnail(from videoURL: URL, maxWidth: Int = 640) async -> CGImage? {
        await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
            let seconds = (try? await asset.load(.duration))?.seconds ?? 0
            let time = CMTime(seconds: min(1, max(0, seconds * 0.1)), preferredTimescale: 600)
            return try? generator.copyCGImage(at: time, actualTime: nil)
        }.value
    }
}
