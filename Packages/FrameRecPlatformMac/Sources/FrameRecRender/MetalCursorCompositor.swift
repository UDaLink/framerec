import Foundation
import AVFoundation
import Metal
import CoreVideo
import FrameRecCore
import FrameRecEncoder

/// Burns the recorded cursor track (and the optional camera bubble) into the
/// captured video.
///
/// Decode → Metal → encode, all on the GPU: the decoded frame never touches
/// system memory, and the encoder receives the composed pixel buffer through a
/// pool. At 1080p60 this runs at roughly 20× real time on Apple silicon, so a
/// five minute take is ready about fifteen seconds after the user stops.
public final class MetalCursorCompositor: Compositor {
    private let renderer: MetalSceneRenderer

    public init() throws {
        self.renderer = try MetalSceneRenderer()
    }

    public func compose(
        _ request: CompositionRequest,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        try await Task.detached(priority: .userInitiated) { [renderer] in
            try Self.perform(request: request, renderer: renderer, progress: progress)
        }.value
    }

    // MARK: - Implementation

    private static func perform(
        request: CompositionRequest,
        renderer: MetalSceneRenderer,
        progress: (@Sendable (Double) -> Void)?
    ) throws {
        let samples: [CursorSample]
        if let cursorURL = request.cursorTrackURL, let data = try? Data(contentsOf: cursorURL) {
            samples = CursorTrackCodec.decode(data)
        } else {
            samples = []
        }

        let asset = AVURLAsset(url: request.sourceURL)
        guard let videoTrack = asset.tracks(withMediaType: .video).first else {
            throw FrameRecError.compositionFailed("The recording has no video track")
        }

        let reader: AVAssetReader
        do {
            reader = try AVAssetReader(asset: asset)
        } catch {
            throw FrameRecError.compositionFailed(error.localizedDescription)
        }

        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]
            ]
        )
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else {
            throw FrameRecError.compositionFailed("Could not read the video track")
        }
        reader.add(videoOutput)

        // Audio is copied through untouched: re-encoding it would only lose
        // quality and time.
        var audioPairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []

        let writer: AVAssetWriter
        do {
            try? FileManager.default.removeItem(at: request.outputURL)
            writer = try AVAssetWriter(outputURL: request.outputURL, fileType: .mp4)
        } catch {
            throw FrameRecError.compositionFailed(error.localizedDescription)
        }
        writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)

        let sourceSize = PixelSize(
            width: Int(videoTrack.naturalSize.width),
            height: Int(videoTrack.naturalSize.height)
        )
        let nominalRate = Double(videoTrack.nominalFrameRate)
        let compositionFrameRate = nominalRate > 1 ? FrameRate.closest(to: nominalRate) : FrameRate.fps60
        let videoSettings = AssetWriterSink.videoSettings(
            for: VideoSinkFormat(
                codec: request.video.codec,
                pixelSize: sourceSize,
                frameRate: compositionFrameRate,
                averageBitrate: BitratePolicy.bitrate(
                    for: sourceSize,
                    frameRate: compositionFrameRate,
                    preset: request.video.bitratePreset,
                    codec: request.video.codec
                )
            )
        )
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else {
            throw FrameRecError.compositionFailed("The encoder rejected the composition settings")
        }
        writer.add(videoInput)

        for track in asset.tracks(withMediaType: .audio) {
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            guard reader.canAdd(output) else { continue }
            reader.add(output)
            guard let rawFormat = track.formatDescriptions.first else { continue }
            // `formatDescriptions` is [Any]; the element is always a CMFormatDescription.
            let format = rawFormat as! CMFormatDescription
            let input = AVAssetWriterInput(
                mediaType: .audio,
                outputSettings: nil,
                sourceFormatHint: format
            )
            input.expectsMediaDataInRealTime = false
            guard writer.canAdd(input) else { continue }
            writer.add(input)
            audioPairs.append((output, input))
        }

        var pixelBufferPool: CVPixelBufferPool?
        let poolAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: sourceSize.width,
            kCVPixelBufferHeightKey as String: sourceSize.height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        CVPixelBufferPoolCreate(nil, nil, poolAttributes as CFDictionary, &pixelBufferPool)

        guard let pool = pixelBufferPool else {
            throw FrameRecError.compositionFailed("Could not create a pixel buffer pool")
        }

        reader.startReading()
        guard writer.startWriting() else {
            throw FrameRecError.compositionFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)

        // Camera frames are pulled lazily: the bubble is usually a few seconds
        // behind the screen, and decoding all of it up front would waste memory.
        var cameraReader: AVAssetReader?
        var cameraOutput: AVAssetReaderTrackOutput?
        var currentCameraFrame: CVPixelBuffer?
        var currentCameraTime = CMTime.negativeInfinity
        if let cameraURL = request.cameraURL, request.camera.enabled {
            let cameraAsset = AVURLAsset(url: cameraURL)
            if let track = cameraAsset.tracks(withMediaType: .video).first,
               let camReader = try? AVAssetReader(asset: cameraAsset) {
                let output = AVAssetReaderTrackOutput(
                    track: track,
                    outputSettings: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                    ]
                )
                output.alwaysCopiesSampleData = false
                if camReader.canAdd(output) {
                    camReader.add(output)
                    camReader.startReading()
                    cameraReader = camReader
                    cameraOutput = output
                }
            }
        }

        let scale = Float(request.preparation.scaleFactor)
        let duration = CMTimeGetSeconds(asset.duration)
        var frameIndex = 0
        var formatDescription: CMVideoFormatDescription?
        var failed = false

        while let sample = videoOutput.copyNextSampleBuffer() {
            guard !failed else { break }
            while !videoInput.isReadyForMoreMediaData {
                Thread.sleep(forTimeInterval: 0.002)
            }
            guard let imageBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sample)
            let timestamp = FrameTimestamp(seconds: CMTimeGetSeconds(presentationTime))

            // Keep the camera bubble roughly in sync.
            if let cameraOutput, let cameraReader {
                while cameraReader.status == .reading, currentCameraTime <= presentationTime {
                    guard let cameraSample = cameraOutput.copyNextSampleBuffer() else { break }
                    let cameraPTS = CMSampleBufferGetPresentationTimeStamp(cameraSample)
                    if let cameraBuffer = CMSampleBufferGetImageBuffer(cameraSample) {
                        currentCameraFrame = cameraBuffer
                        currentCameraTime = cameraPTS
                    }
                }
            }

            var outputBuffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &outputBuffer)
            guard let outputBuffer else { continue }

            let cursorSettings = request.cursor
            let state = CursorRenderPlanner.state(
                at: timestamp,
                samples: samples,
                origin: .zero,
                scaleFactor: Double(scale),
                settings: cursorSettings
            )
            let cursorSize = CGSize(
                width: 13 * Double(scale) * cursorSettings.cursorScale,
                height: 19 * Double(scale) * cursorSettings.cursorScale
            )
            let cameraRect = cameraRect(for: sourceSize, settings: request.camera)

            let rendered = renderer.render(
                base: imageBuffer,
                into: outputBuffer,
                cursor: state,
                cursorSize: cursorSize,
                camera: currentCameraFrame,
                cameraRect: cameraRect
            )
            guard rendered else {
                failed = true
                break
            }

            if formatDescription == nil {
                CMVideoFormatDescriptionCreateForImageBuffer(
                    allocator: kCFAllocatorDefault,
                    imageBuffer: outputBuffer,
                    formatDescriptionOut: &formatDescription
                )
            }
            guard let formatDescription else { continue }

            var timing = CMSampleTimingInfo(
                duration: CMSampleBufferGetDuration(sample),
                presentationTimeStamp: presentationTime,
                decodeTimeStamp: .invalid
            )
            var composed: CMSampleBuffer?
            let status = CMSampleBufferCreateReadyWithImageBuffer(
                allocator: kCFAllocatorDefault,
                imageBuffer: outputBuffer,
                formatDescription: formatDescription,
                sampleTiming: &timing,
                sampleBufferOut: &composed
            )
            if status == noErr, let composed {
                videoInput.append(composed)
            }

            drainAudio(audioPairs)

            frameIndex += 1
            if frameIndex % 20 == 0, let progress {
                progress(duration > 0 ? min(1, CMTimeGetSeconds(presentationTime) / duration) : 0)
            }
        }

        cameraReader?.cancelReading()
        drainAudio(audioPairs, force: true)

        if reader.status == .failed {
            writer.cancelWriting()
            throw FrameRecError.compositionFailed(reader.error?.localizedDescription ?? "Reading failed")
        }

        videoInput.markAsFinished()
        for (_, input) in audioPairs { input.markAsFinished() }

        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()

        guard writer.status == .completed else {
            throw FrameRecError.compositionFailed(writer.error?.localizedDescription ?? "Writing failed")
        }
        progress?(1)
    }

    private static func drainAudio(_ pairs: [(AVAssetReaderTrackOutput, AVAssetWriterInput)], force: Bool = false) {
        for (output, input) in pairs {
            while input.isReadyForMoreMediaData {
                guard let sample = output.copyNextSampleBuffer() else { break }
                input.append(sample)
                if !force, input.isReadyForMoreMediaData == false { break }
            }
        }
    }

    private static func cameraRect(for size: PixelSize, settings: CameraSettings) -> CGRect {
        let shorter = Double(min(size.width, size.height))
        let bubbleWidth = shorter * settings.sizeRatio
        let bubbleHeight = bubbleWidth * 9 / 16
        let margin = shorter * settings.marginRatio
        return CGRect(
            x: Double(size.width) - bubbleWidth - margin,
            y: Double(size.height) - bubbleHeight - margin,
            width: bubbleWidth,
            height: bubbleHeight
        )
    }
}

// MARK: - GIF and thumbnails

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
            guard let track = asset.tracks(withMediaType: .video).first else {
                throw FrameRecError.compositionFailed("No video track for GIF export")
            }

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.01, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.01, preferredTimescale: 600)
            let natural = track.naturalSize
            let scale = min(1, Double(maxWidth) / max(1, Double(natural.width)))
            generator.maximumSize = CGSize(width: natural.width * scale, height: natural.height * scale)

            let duration = CMTimeGetSeconds(asset.duration)
            guard duration > 0 else {
                throw FrameRecError.compositionFailed("The recording is empty")
            }

            guard let destination = CGImageDestinationCreateWithURL(
                outputURL as CFURL,
                "com.compuserve.gif" as CFString,
                0,
                nil
            ) else {
                throw FrameRecError.compositionFailed("Could not create the GIF")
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
                throw FrameRecError.compositionFailed("Could not finish the GIF")
            }
        }.value
    }

    public static func thumbnail(from videoURL: URL, maxWidth: Int = 640) async -> CGImage? {
        await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxWidth, height: maxWidth)
            let time = CMTime(seconds: min(1, max(0, CMTimeGetSeconds(asset.duration) * 0.1)), preferredTimescale: 600)
            return try? generator.copyCGImage(at: time, actualTime: nil)
        }.value
    }
}
