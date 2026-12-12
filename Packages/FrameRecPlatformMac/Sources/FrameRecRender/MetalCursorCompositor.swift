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
        // Metadata is loaded with the modern async API here; the frame loop
        // itself stays synchronous so the reader and writer inputs can be kept
        // in lockstep without hopping actors per frame.
        try await Task.detached(priority: .userInitiated) { [renderer] in
            let asset = AVURLAsset(url: request.sourceURL)
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let videoTrack = videoTracks.first else {
                throw FrameRecError.compositionFailed("The recording has no video track")
            }
            let assetDuration = try await asset.load(.duration)
            let naturalSize = try await videoTrack.load(.naturalSize)
            let audioTracks = try await asset.loadTracks(withMediaType: .audio)
            var audioFormats: [CMFormatDescription?] = []
            for track in audioTracks {
                audioFormats.append(try await track.load(.formatDescriptions).first)
            }
            let nominalFrameRate = try await videoTrack.load(.nominalFrameRate)
            var cameraTrack: AVAssetTrack?
            var cameraAsset: AVURLAsset?
            if let cameraURL = request.cameraURL, request.camera.enabled {
                let asset = AVURLAsset(url: cameraURL)
                cameraAsset = asset
                cameraTrack = try await asset.loadTracks(withMediaType: .video).first
            }
            try await Self.perform(
                request: request,
                asset: asset,
                videoTrack: videoTrack,
                audioTracks: audioTracks,
                audioFormats: audioFormats,
                cameraTrack: cameraTrack,
                cameraAsset: cameraAsset,
                duration: assetDuration,
                naturalSize: naturalSize,
                nominalFrameRate: nominalFrameRate,
                renderer: renderer,
                progress: progress
            )
        }.value
    }

    // MARK: - Implementation

    private static func perform(
        request: CompositionRequest,
        asset: AVURLAsset,
        videoTrack: AVAssetTrack,
        audioTracks: [AVAssetTrack],
        audioFormats: [CMFormatDescription?],
        cameraTrack: AVAssetTrack?,
        cameraAsset: AVURLAsset?,
        duration assetDuration: CMTime,
        naturalSize: CGSize,
        nominalFrameRate: Float,
        renderer: MetalSceneRenderer,
        progress: (@Sendable (Double) -> Void)?
    ) async throws {
        _ = audioFormats
        let samples: [CursorSample]
        if let cursorURL = request.cursorTrackURL, let data = try? Data(contentsOf: cursorURL) {
            samples = CursorTrackCodec.decode(data)
        } else {
            samples = []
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

        // The video is written on its own first. A writer that carries audio
        // inputs alongside a 4K video input stops handing out capacity once the
        // video runs more than a second or two ahead of the slowest audio
        // track — a long take stalled around sixty seconds in, with the writer
        // still reporting `.writing` and no error. A single-input writer has no
        // interleaving to throttle, and the untouched audio is muxed back in a
        // passthrough export afterwards (see attachAudio).
        let videoOnlyURL = request.outputURL
            .deletingPathExtension()
            .appendingPathExtension("video.mp4")
        let writer: AVAssetWriter
        do {
            try? FileManager.default.removeItem(at: videoOnlyURL)
            writer = try AVAssetWriter(outputURL: videoOnlyURL, fileType: .mp4)
        } catch {
            throw FrameRecError.compositionFailed(error.localizedDescription)
        }
        // Deliberately not fragmenting the export: fragments are for surviving a
        // crash mid-recording, while this is a rewrite of an already complete
        // file. With a fragment interval set here, finishWriting dropped whatever
        // sat in the last, still-open fragment — the exported video ended one to
        // three seconds early, always on a whole second.

        let sourceSize = PixelSize(
            width: Int(naturalSize.width),
            height: Int(naturalSize.height)
        )
        let nominalRate = Double(nominalFrameRate)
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
        var cameraFrameCount = 0
        if request.cameraURL != nil, request.camera.enabled {
            // A track belongs to the asset instance that produced it; building a
            // second AVURLAsset here made `canAdd` fail and silently dropped the
            // camera bubble from every export.
            if let track = cameraTrack, let cameraAsset,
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
                } else {
                    FrameRecLog.write("camera: reader refused the track")
                }
            } else {
                FrameRecLog.write("camera: no track or no reader (track=\(cameraTrack != nil))")
            }
        }

        let scale = Float(request.preparation.scaleFactor)
        let duration = CMTimeGetSeconds(assetDuration)
        var frameIndex = 0
        var lastPresentationTime = CMTime.zero
        var formatDescription: CMVideoFormatDescription?
        var failed = false

        func waitForCapacity(_ input: AVAssetWriterInput) throws {
            let started = Date()
            while !input.isReadyForMoreMediaData {
                if writer.status != .writing {
                    FrameRecLog.write("compose: writer left writing at frame \(frameIndex) status=\(writer.status.rawValue) error=\(writer.error?.localizedDescription ?? "nil")")
                    throw FrameRecError.compositionFailed(writer.error?.localizedDescription ?? "The writer stopped accepting frames")
                }
                if Date().timeIntervalSince(started) > 20 {
                    FrameRecLog.write("compose: encoder stalled at frame \(frameIndex) status=\(writer.status.rawValue) error=\(writer.error?.localizedDescription ?? "nil")")
                    throw FrameRecError.compositionFailed("The encoder stopped accepting frames")
                }
                Thread.sleep(forTimeInterval: 0.002)
            }
        }

        while let sample = videoOutput.copyNextSampleBuffer() {
            guard !failed else { break }
            try waitForCapacity(videoInput)
            guard let imageBuffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let presentationTime = CMSampleBufferGetPresentationTimeStamp(sample)
            lastPresentationTime = presentationTime
            let timestamp = FrameTimestamp(seconds: CMTimeGetSeconds(presentationTime))

            // Keep the camera bubble roughly in sync.
            if let cameraOutput, let cameraReader {
                // Camera frames are pulled until the one that belongs to this
                // instant: camera time + pre-roll offset == screen time.
                let cameraDeadline = presentationTime - CMTime(seconds: request.cameraStartOffset.seconds, preferredTimescale: 600)
                while cameraReader.status == .reading, currentCameraTime <= cameraDeadline {
                    guard let cameraSample = cameraOutput.copyNextSampleBuffer() else { break }
                    let cameraPTS = CMSampleBufferGetPresentationTimeStamp(cameraSample)
                    if let cameraBuffer = CMSampleBufferGetImageBuffer(cameraSample) {
                        currentCameraFrame = cameraBuffer
                        currentCameraTime = cameraPTS
                        cameraFrameCount += 1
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
                cameraRect: cameraRect,
                cornerRadiusRatio: request.camera.cornerRadiusRatio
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
                if !videoInput.append(composed) {
                    FrameRecLog.write("composed-video append failed at \(CMTimeGetSeconds(presentationTime))s: \(String(describing: writer.error))")
                    failed = true
                    break
                }
            }

            frameIndex += 1
            if frameIndex % 20 == 0, let progress {
                progress(duration > 0 ? min(1, CMTimeGetSeconds(presentationTime) / duration) : 0)
            }
        }

        cameraReader?.cancelReading()
        FrameRecLog.write(String(format: "compose loop ended: frames=%d lastPTS=%.3f readerStatus=%d assetDuration=%.3f failed=%d cameraFrames=%d cameraOffset=%.3f",
                                  frameIndex,
                                  CMTimeGetSeconds(lastPresentationTime),
                                  reader.status.rawValue,
                                  CMTimeGetSeconds(assetDuration),
                                  failed ? 1 : 0,
                                  cameraFrameCount,
                                  request.cameraStartOffset.seconds))
        if reader.status == .failed {
            writer.cancelWriting()
            throw FrameRecError.compositionFailed(reader.error?.localizedDescription ?? "Reading failed")
        }

        videoInput.markAsFinished()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            writer.finishWriting { continuation.resume() }
        }

        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: videoOnlyURL)
            throw FrameRecError.compositionFailed(writer.error?.localizedDescription ?? "Writing failed")
        }

        if audioTracks.isEmpty {
            try? FileManager.default.removeItem(at: request.outputURL)
            try FileManager.default.moveItem(at: videoOnlyURL, to: request.outputURL)
        } else {
            do {
                try await attachAudio(from: asset, audioTracks: audioTracks, to: videoOnlyURL, output: request.outputURL)
            } catch {
                try? FileManager.default.removeItem(at: videoOnlyURL)
                throw error
            }
            try? FileManager.default.removeItem(at: videoOnlyURL)
        }
        progress?(1)
    }

    /// Puts the untouched audio tracks back next to the composed video.
    ///
    /// A passthrough export is a remux, not a re-encode: audio quality is
    /// untouched and a five minute take is ready in a second or two.
    private static func attachAudio(
        from asset: AVURLAsset,
        audioTracks: [AVAssetTrack],
        to videoURL: URL,
        output outputURL: URL
    ) async throws {
        let videoAsset = AVURLAsset(url: videoURL)
        guard let composedVideo = try await videoAsset.loadTracks(withMediaType: .video).first else {
            throw FrameRecError.compositionFailed("The composed video has no video track")
        }
        let videoRange = try await composedVideo.load(.timeRange)

        let composition = AVMutableComposition()
        guard let videoTrack = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw FrameRecError.compositionFailed("Could not build the mux composition")
        }
        try videoTrack.insertTimeRange(videoRange, of: composedVideo, at: .zero)

        for track in audioTracks {
            guard let audioTrack = composition.addMutableTrack(
                withMediaType: .audio,
                preferredTrackID: kCMPersistentTrackID_Invalid
            ) else { continue }
            let range = try await track.load(.timeRange)
            try audioTrack.insertTimeRange(range, of: track, at: .zero)
        }

        try? FileManager.default.removeItem(at: outputURL)
        guard let export = AVAssetExportSession(
            asset: composition,
            presetName: AVAssetExportPresetPassthrough
        ) else {
            throw FrameRecError.compositionFailed("Could not create the audio mux export")
        }
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = false

        if #available(macOS 15.0, *) {
            try await export.export(to: outputURL, as: .mp4)
        } else {
            export.outputURL = outputURL
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                export.exportAsynchronously { continuation.resume() }
            }
            guard export.status == .completed else {
                throw FrameRecError.compositionFailed(export.error?.localizedDescription ?? "Audio mux failed")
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
            let videoTracks = try await asset.loadTracks(withMediaType: .video)
            guard let track = videoTracks.first else {
                throw FrameRecError.compositionFailed("No video track for GIF export")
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
            let seconds = (try? await asset.load(.duration))?.seconds ?? 0
            let time = CMTime(seconds: min(1, max(0, seconds * 0.1)), preferredTimescale: 600)
            return try? generator.copyCGImage(at: time, actualTime: nil)
        }.value
    }
}
