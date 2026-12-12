import Foundation
@preconcurrency import AVFoundation
import VideoToolbox
import FrameRecCore

/// Writes the recording as a fragmented MP4.
///
/// Why fragmented: with `movieFragmentInterval = 1s` every second of video is a
/// self-contained `moof`+`mdat` box. If the process is killed, or the machine
/// loses power, the file still plays up to the last complete fragment. No
/// remux, no repair tool, no lost take.
///
/// Why the encoder settings look like this: no B-frames (frame reordering adds
/// latency and makes pause/resume timestamps harder to reason about), low
/// latency rate control (keeps the buffer short so the file on disk is never
/// more than a moment behind the screen), and a 4:2:0 input so VideoToolbox
/// consumes the capture buffer without a colour conversion pass.
public final class AssetWriterSink: NSObject, MediaSink, FragmentReporting {
    private let outputURL: URL
    private let rawURL: URL

    private var writer: AVAssetWriter?
    private var videoInput: AVAssetWriterInput?
    private var audioInputs: [AudioTrackKind: AVAssetWriterInput] = [:]

    private var fragments: [FragmentRecord] = []
    private var lastFragmentBoundary: FrameTimestamp = .zero
    private var frameCounter = 0
    private var audioCounter = 0
    private var lastFileSizeCheck = Date.distantPast
    private var cachedFileSize: Int64 = 0
    private var started = false
    private var cancelled = false

    private var frameInterval: FrameTimestamp = FrameRate.fps60.frameDuration
    private var encoderDroppedFrames: UInt64 = 0
    private var slowAppends: UInt64 = 0
    private var maxAppendMilliseconds: Double = 0
    /// Audio and video arrive on different queues. AVAssetWriter tolerates
    /// concurrent appends only in theory; in practice interleaved calls can fail
    /// with AVError -11800. One lock keeps the writer single-threaded.
    private let appendLock = NSLock()

    public private(set) var statistics: RecordingStats = .zero

    public init(outputURL: URL) {
        self.outputURL = outputURL
        self.rawURL = outputURL
            .deletingLastPathComponent()
            .appendingPathComponent(
                outputURL.lastPathComponent.replacingOccurrences(of: ".partial.mp4", with: ".mp4")
            )
        super.init()
    }

    public var fragmentRecords: [FragmentRecord] { fragments }

    public var currentByteSize: Int64 {
        let now = Date()
        if now.timeIntervalSince(lastFileSizeCheck) < 0.5 {
            return cachedFileSize
        }
        lastFileSizeCheck = now
        if let attributes = try? FileManager.default.attributesOfItem(atPath: outputURL.path),
           let size = attributes[.size] as? NSNumber {
            cachedFileSize = size.int64Value
        }
        return cachedFileSize
    }

    // MARK: - Open

    public func open(configuration: RecordingConfiguration, video: VideoSinkFormat, audioTracks: [AudioSinkFormat]) throws {
        try? FileManager.default.removeItem(at: outputURL)
        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        writer.shouldOptimizeForNetworkUse = false

        let videoSettings = Self.videoSettings(for: video)
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = true
        videoInput.mediaTimeScale = CMTimeScale(video.frameRate.numerator)
        frameInterval = video.frameRate.frameDuration
        guard writer.canAdd(videoInput) else {
            throw FrameRecError.encoderFailed("The system rejected the video encoder settings")
        }
        writer.add(videoInput)
        self.videoInput = videoInput

        for format in audioTracks {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount,
                AVEncoderBitRateKey: format.bitrate
            ]
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            guard writer.canAdd(input) else {
                throw FrameRecError.encoderFailed("The system rejected the audio encoder settings")
            }
            writer.add(input)
            audioInputs[format.track] = input
        }

        guard writer.startWriting() else {
            throw FrameRecError.writerFailed(writer.error?.localizedDescription ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)
        started = true
        self.writer = writer
    }

    // MARK: - Append

    public func append(video frame: VideoFrame) throws {
        appendLock.lock()
        defer { appendLock.unlock() }
        guard !cancelled, let writer, writer.status == .writing, let videoInput else { return }
        guard let opaque = frame.buffer as? OpaqueSampleBuffer else {
            throw FrameRecError.encoderFailed("Unexpected frame buffer type")
        }
        // A frame the encoder cannot take right now used to vanish without a
        // trace. Count it: the number is the difference between "the capture
        // stuttered" and "the writer did".
        guard videoInput.isReadyForMoreMediaData else {
            encoderDroppedFrames += 1
            return
        }
        let sampleBuffer = opaque.storage as! CMSampleBuffer
        guard let retimed = Self.retimed(sampleBuffer, to: frame.timing, fallbackDuration: frameInterval) else {
            return
        }
        let appendStart = CFAbsoluteTimeGetCurrent()
        let appended = videoInput.append(retimed)
        let appendMilliseconds = (CFAbsoluteTimeGetCurrent() - appendStart) * 1000
        maxAppendMilliseconds = max(maxAppendMilliseconds, appendMilliseconds)
        if appendMilliseconds > 16 { slowAppends += 1 }
        if !appended {
            let nsError = writer.error as NSError?
            FrameRecLog.write(
                "video append failed at \(String(format: "%.3f", frame.timing.seconds))s status=\(writer.status.rawValue) err=\(nsError?.domain ?? "-")/\(nsError?.code ?? 0) \(nsError?.localizedDescription ?? "-")"
            )
            throw FrameRecError.encoderFailed(writer.error?.localizedDescription ?? "Video append failed")
        }
        frameCounter += 1
        statistics.encodedFrames = UInt64(frameCounter)
        statistics.duration = frame.timing
        recordFragmentIfNeeded(at: frame.timing)
    }

    public func append(audio frame: AudioFrame) throws {
        appendLock.lock()
        defer { appendLock.unlock() }
        guard !cancelled, let writer, writer.status == .writing else { return }
        guard let input = audioInputs[frame.track] else { return }
        guard input.isReadyForMoreMediaData else { return }
        guard let opaque = frame.buffer as? OpaqueSampleBuffer else { return }
        let sampleBuffer = opaque.storage as! CMSampleBuffer
        guard let retimed = Self.retimed(sampleBuffer, to: frame.timing, fallbackDuration: nil) else {
            return
        }
        if !input.append(retimed) {
            let nsError = writer.error as NSError?
            FrameRecLog.write(
                "audio append failed track=\(frame.track) at \(String(format: "%.3f", frame.timing.seconds))s status=\(writer.status.rawValue) err=\(nsError?.domain ?? "-")/\(nsError?.code ?? 0) \(nsError?.localizedDescription ?? "-")"
            )
            throw FrameRecError.encoderFailed(writer.error?.localizedDescription ?? "Audio append failed")
        }
        audioCounter += 1
    }

    /// Records a fragment boundary once per second so the manifest can describe
    /// where each closed fragment starts. Cheap, and it turns a corrupt header
    /// from a catastrophe into a recoverable file.
    private func recordFragmentIfNeeded(at timing: FrameTimestamp) {
        guard timing - lastFragmentBoundary >= FrameTimestamp(seconds: 1) else { return }
        let record = FragmentRecord(
            index: fragments.count,
            byteOffset: currentByteSize,
            duration: timing - lastFragmentBoundary,
            videoFrames: frameCounter,
            audioFrames: audioCounter
        )
        fragments.append(record)
        lastFragmentBoundary = timing
    }

    // MARK: - Finish

    public func finish() async throws -> RecordingArtifact {
        guard let writer, started, !cancelled else {
            throw FrameRecError.writerFailed("The writer was never started")
        }

        FrameRecLog.write(
            "encoder: writerNotReadyDrops=\(encoderDroppedFrames) slowAppends=\(slowAppends) maxAppend=\(String(format: "%.1f", maxAppendMilliseconds))ms"
        )

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            videoInput?.markAsFinished()
            for input in audioInputs.values { input.markAsFinished() }
            writer.finishWriting {
                continuation.resume()
            }
        }

        guard writer.status == .completed else {
            throw FrameRecError.writerFailed(writer.error?.localizedDescription ?? "finishWriting failed")
        }
        guard frameCounter > 0 else {
            throw FrameRecError.writerFailed("No video frame reached the encoder")
        }

        // A writer can report success and still close an unreadable file (that is
        // how a 120 fps request once produced a 14 KB "finalized" MP4). Read the
        // result back before calling the take good.
        let probe = AVURLAsset(url: outputURL)
        let duration = (try? await probe.load(.duration)) ?? .invalid
        let videoTracks = (try? await probe.loadTracks(withMediaType: .video)) ?? []
        guard duration.isValid, duration > .zero, !videoTracks.isEmpty else {
            throw FrameRecError.writerFailed("The encoder closed the file without readable video")
        }

        try? FileManager.default.removeItem(at: rawURL)
        try FileManager.default.moveItem(at: outputURL, to: rawURL)

        let size = (try? FileManager.default.attributesOfItem(atPath: rawURL.path)[.size] as? NSNumber)?.int64Value ?? 0
        let pixelSize = videoInput?.outputSettings.flatMap { settings -> PixelSize? in
            guard let width = settings[AVVideoWidthKey] as? Int,
                  let height = settings[AVVideoHeightKey] as? Int else { return nil }
            return PixelSize(width: width, height: height)
        } ?? .zero

        return RecordingArtifact(
            sessionID: UUID(),
            rawVideoURL: rawURL,
            manifestURL: rawURL.deletingLastPathComponent().appendingPathComponent(RecordingManifest.manifestFilename),
            duration: statistics.duration,
            byteSize: size,
            pixelSize: pixelSize,
            sourceSummary: "",
            createdAt: Date()
        )
    }

    public func cancel() {
        cancelled = true
        writer?.cancelWriting()
        try? FileManager.default.removeItem(at: outputURL)
    }

    // MARK: - Settings

    public static func videoSettings(for format: VideoSinkFormat) -> [String: Any] {
        let compression: [String: Any] = [
            AVVideoAverageBitRateKey: format.averageBitrate,
            AVVideoExpectedSourceFrameRateKey: Int(format.frameRate.value.rounded()),
            AVVideoMaxKeyFrameIntervalKey: max(1, Int((format.frameRate.value * format.keyFrameIntervalSeconds).rounded())),
            AVVideoAllowFrameReorderingKey: false,
            AVVideoProfileLevelKey: format.codec == .h264
                ? AVVideoProfileLevelH264HighAutoLevel
                : (kVTProfileLevel_HEVC_Main_AutoLevel as String)
        ]

        var settings: [String: Any] = [
            AVVideoCodecKey: format.codec == .h264 ? AVVideoCodecType.h264 : AVVideoCodecType.hevc,
            AVVideoWidthKey: format.pixelSize.width,
            AVVideoHeightKey: format.pixelSize.height,
            AVVideoCompressionPropertiesKey: compression,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ]
        ]

        // The media engine's low-latency mode. Keeps the encoder buffer short so
        // the on-disk file never lags far behind the screen.
        settings[AVVideoEncoderSpecificationKey] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
        ]
        return settings
    }

    /// Rewrites a sample buffer's presentation time without copying pixels.
    /// This is how pause/resume is collapsed: the header is rebuilt, the
    /// underlying IOSurface is untouched.
    static func retimed(
        _ sampleBuffer: CMSampleBuffer,
        to timestamp: FrameTimestamp,
        fallbackDuration: FrameTimestamp?
    ) -> CMSampleBuffer? {
        var duration = CMSampleBufferGetDuration(sampleBuffer)
        if !duration.isValid || duration.isIndefinite {
            if let fallbackDuration {
                duration = CMTime(value: fallbackDuration.nanoseconds, timescale: 1_000_000_000)
            } else {
                duration = .invalid
            }
        }
        var timing = CMSampleTimingInfo(
            duration: duration,
            presentationTimeStamp: CMTime(value: timestamp.nanoseconds, timescale: 1_000_000_000),
            decodeTimeStamp: .invalid
        )
        var output: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault,
            sampleBuffer: sampleBuffer,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleBufferOut: &output
        )
        return status == noErr ? output : nil
    }
}
