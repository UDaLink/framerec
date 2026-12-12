import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import CoreGraphics
import AppKit
import FrameRecCore

/// Enumerates what can be captured, in platform-neutral terms.
public enum ScreenContentCatalog {
    public static func displays() async throws -> [DisplayDescriptor] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mainID = CGMainDisplayID()
        return content.displays.map { display in
            // `SCDisplay.width/height` are points; the menu and the settings
            // summary advertise what lands in the file, so multiply up here.
            let scale = displayScale(for: display.displayID)
            return DisplayDescriptor(
                id: DisplayIdentifier(rawValue: display.displayID),
                frame: PixelRect(
                    x: Double(display.frame.origin.x),
                    y: Double(display.frame.origin.y),
                    width: Int(display.width),
                    height: Int(display.height)
                ),
                scaleFactor: scale,
                pixelSize: PixelSize(
                    width: Int((Double(display.width) * scale).rounded()),
                    height: Int((Double(display.height) * scale).rounded())
                ),
                isMain: display.displayID == mainID,
                localizedName: displayName(for: display.displayID)
            )
        }
        .sorted { $0.isMain && !$1.isMain }
    }

    public static func windows() async throws -> [WindowDescriptor] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        return content.windows.compactMap { window in
            guard let application = window.owningApplication else { return nil }
            let descriptor = WindowDescriptor(
                id: WindowIdentifier(rawValue: window.windowID),
                title: window.title ?? "",
                applicationName: application.applicationName,
                bundleIdentifier: application.bundleIdentifier,
                frame: PixelRect(
                    x: Double(window.frame.origin.x),
                    y: Double(window.frame.origin.y),
                    width: Int(window.frame.width),
                    height: Int(window.frame.height)
                ),
                display: displayContaining(point: window.frame.origin).map { DisplayIdentifier(rawValue: $0) },
                layer: window.windowLayer
            )
            return descriptor.isCapturable ? descriptor : nil
        }
        .sorted { $0.applicationName.localizedCaseInsensitiveCompare($1.applicationName) == .orderedAscending }
    }

    private static func displayContaining(point: CGPoint) -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.first { CGDisplayBounds($0).contains(point) }
    }

    private static func displayScale(for id: CGDirectDisplayID) -> Double {
        guard let mode = CGDisplayCopyDisplayMode(id) else { return 1 }
        let pixelWidth = mode.pixelWidth
        let pointWidth = mode.width
        guard pointWidth > 0 else { return 1 }
        return Double(pixelWidth) / Double(pointWidth)
    }

    private static func displayName(for id: CGDirectDisplayID) -> String {
        if id == CGMainDisplayID() { return "Main Display" }
        if let screen = NSScreen.screens.first(where: {
            ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
        }) {
            return screen.localizedName
        }
        return "Display \(id)"
    }
}

public enum ScreenCaptureError: Error, LocalizedError {
    case displayUnavailable(DisplayIdentifier)
    case windowUnavailable(WindowIdentifier)
    case noContent
    case streamFailed(String)

    public var errorDescription: String? {
        switch self {
        case .displayUnavailable(let id): return "Display \(id.rawValue) is not available"
        case .windowUnavailable(let id): return "Window \(id.rawValue) is not available"
        case .noContent: return "Nothing is available to capture"
        case .streamFailed(let reason): return reason
        }
    }
}

/// ScreenCaptureKit implementation of `CaptureBackend`.
///
/// Choices that matter for performance:
/// - **420v pixel format.** ScreenCaptureKit converts once into a bi-planar
///   buffer that VideoToolbox accepts directly, so the encoder never sees BGRA.
/// - **queueDepth 3.** Enough to absorb a scheduling hiccup, small enough that a
///   slow consumer shows up as back-pressure instead of latency.
/// - **No cursor in pixels by default.** The pointer is recorded as data, which
///   keeps the encoded frames stable and lets the compositor restyle it later.
public final class ScreenCaptureBackend: NSObject, CaptureBackend {
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var streamConfiguration: SCStreamConfiguration?
    private var configuration: RecordingConfiguration?
    private var videoHandler: ((VideoFrame) -> Void)?
    private var audioHandler: ((AudioFrame) -> Void)?
    private var sequence: UInt64 = 0
    private var cadenceTimer: DispatchSourceTimer?
    private var lastSampleBuffer: CMSampleBuffer?
    private var lastRealFrameAt: CFTimeInterval = 0
    private var lastPixelSize: PixelSize = .zero
    private var lastEmitTime: CMTime = .invalid
    private var emitInterval: Double = 1.0 / 60.0

    private let videoQueue = DispatchQueue(label: "app.framerec.capture.video", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "app.framerec.capture.audio", qos: .userInitiated)

    public private(set) var isRunning = false

    public override init() {
        super.init()
    }

    // MARK: - Prepare

    public func prepare(configuration: RecordingConfiguration) async throws -> CapturePreparation {
        self.configuration = configuration
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw FrameRecError.permissionDenied(.screenRecording)
        }
        guard !content.displays.isEmpty else { throw ScreenCaptureError.noContent }

        let filter: SCContentFilter
        let description: CaptureSourceDescription
        var contentOrigin: PixelPoint = .zero
        var explicitPixelSize: PixelSize?

        switch configuration.source {
        case .display(let identifier):
            guard let display = content.displays.first(where: { $0.displayID == identifier.rawValue }) else {
                throw ScreenCaptureError.displayUnavailable(identifier)
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
            description = CaptureSourceDescription(
                kind: .display,
                displayName: display.displayID == CGMainDisplayID() ? "Main Display" : "Display \(display.displayID)"
            )
            contentOrigin = PixelPoint(x: Double(display.frame.origin.x), y: Double(display.frame.origin.y))
            // `SCDisplay.width` is in points. Recording at that number would
            // capture a Retina display at half its linear resolution, so the
            // pixel size is derived after the switch from contentRect × scale.
            explicitPixelSize = nil

        case .window(let identifier):
            guard let window = content.windows.first(where: { $0.windowID == identifier.rawValue }) else {
                throw ScreenCaptureError.windowUnavailable(identifier)
            }
            filter = SCContentFilter(desktopIndependentWindow: window)
            description = CaptureSourceDescription(
                kind: .window,
                displayName: window.owningApplication?.applicationName ?? "Window",
                windowTitle: window.title,
                applicationName: window.owningApplication?.applicationName
            )
            contentOrigin = PixelPoint(x: Double(window.frame.origin.x), y: Double(window.frame.origin.y))

        case .region(let selection):
            guard let display = content.displays.first(where: { $0.displayID == selection.display.rawValue }) else {
                throw ScreenCaptureError.displayUnavailable(selection.display)
            }
            filter = SCContentFilter(display: display, excludingWindows: [])
            description = CaptureSourceDescription(
                kind: .region,
                displayName: display.displayID == CGMainDisplayID() ? "Main Display" : "Display \(display.displayID)",
                regionRect: selection.rect
            )
            contentOrigin = PixelPoint(
                x: Double(display.frame.origin.x) + selection.rect.origin.x,
                y: Double(display.frame.origin.y) + selection.rect.origin.y
            )
        }

        self.filter = filter

        let scale = filter.pointPixelScale > 0 ? Double(filter.pointPixelScale) : 1
        let contentRect = filter.contentRect
        var pixelSize = explicitPixelSize ?? PixelSize(
            width: Int((Double(contentRect.width) * scale).rounded()),
            height: Int((Double(contentRect.height) * scale).rounded())
        )
        pixelSize = pixelSize.evenized

        if case .region(let selection) = configuration.source {
            pixelSize = selection.pixelSize
        }

        // A display cannot deliver more frames than it refreshes. Asking for
        // 120 fps on a 60 Hz panel used to fill the writer with frames it could
        // not encode, ending in an unreadable file; clamp to what the hardware
        // can actually produce and say so.
        let displayID: CGDirectDisplayID? = {
            switch configuration.source {
            case .display(let id): return id.rawValue
            case .region(let selection): return selection.display.rawValue
            case .window: return nil
            }
        }()
        let refreshRate = displayID.flatMap { CGDisplayCopyDisplayMode($0)?.refreshRate } ?? 0
        var effectiveFrameRate = configuration.video.frameRate
        var frameRateWasClamped = false
        if refreshRate > 1, effectiveFrameRate.value > refreshRate + 0.5 {
            effectiveFrameRate = FrameRate(numerator: Int32(refreshRate.rounded()), denominator: 1)
            frameRateWasClamped = true
        }

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = max(2, pixelSize.width)
        streamConfig.height = max(2, pixelSize.height)
        streamConfig.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        streamConfig.colorSpaceName = CGColorSpace.sRGB
        streamConfig.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(max(1, effectiveFrameRate.numerator))
        )
        streamConfig.queueDepth = 3
        streamConfig.showsCursor = configuration.video.burnsCursorIntoPixels
        streamConfig.capturesAudio = configuration.audio.capturesSystemAudio
        streamConfig.sampleRate = configuration.audio.sampleRate
        streamConfig.channelCount = 2
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.scalesToFit = false
        streamConfig.preservesAspectRatio = true

        if case .region(let selection) = configuration.source {
            streamConfig.sourceRect = CGRect(
                x: CGFloat(selection.rect.origin.x),
                y: CGFloat(selection.rect.origin.y),
                width: CGFloat(selection.rect.size.width),
                height: CGFloat(selection.rect.size.height)
            )
        }

        self.streamConfiguration = streamConfig
        self.emitInterval = 1 / max(1, effectiveFrameRate.value)

        return CapturePreparation(
            sourceDescription: description,
            pixelSize: pixelSize,
            scaleFactor: scale,
            frameRate: effectiveFrameRate,
            frameRateWasClamped: frameRateWasClamped,
            recordedContentOrigin: contentOrigin
        )
    }

    // MARK: - Start / stop

    public func start(video: @escaping (VideoFrame) -> Void, audio: ((AudioFrame) -> Void)?) async throws {
        guard let filter, let streamConfiguration else {
            throw ScreenCaptureError.streamFailed("prepare(configuration:) must run first")
        }
        videoHandler = video
        audioHandler = audio

        let stream = SCStream(filter: filter, configuration: streamConfiguration, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: videoQueue)
            if audio != nil {
                try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audioQueue)
            }
        } catch {
            throw ScreenCaptureError.streamFailed(error.localizedDescription)
        }
        self.stream = stream

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            stream.startCapture { error in
                if let error {
                    continuation.resume(throwing: ScreenCaptureError.streamFailed(error.localizedDescription))
                } else {
                    continuation.resume()
                }
            }
        }
        isRunning = true
        startCadenceTimer()
    }

    /// ScreenCaptureKit only delivers frames when pixels change; a static
    /// desktop arrives as ~1 Hz "idle" notifications. Written straight through,
    /// that produces a 1 fps file that is painful to seek and useless in an
    /// editor. Re-emitting the last frame on a timer keeps the stream constant
    /// rate, which is what every downstream stage assumes.
    private func startCadenceTimer() {
        cadenceTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: videoQueue)
        timer.schedule(
            deadline: .now() + emitInterval,
            repeating: emitInterval,
            leeway: .milliseconds(2)
        )
        timer.setEventHandler { [weak self] in self?.emitHeartbeat() }
        timer.resume()
        cadenceTimer = timer
    }

    private func emitHeartbeat() {
        guard isRunning, let handler = videoHandler, let sample = lastSampleBuffer else { return }
        // Only fill a gap: a live frame already arrived this interval. Emitting
        // a duplicate on top of real frames pushed the track past real time —
        // a 103 s take carried 114 s of video, drifting out of sync with audio.
        let sinceRealFrame = CACurrentMediaTime() - lastRealFrameAt
        guard sinceRealFrame >= emitInterval * 1.2 else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if lastEmitTime.isValid, CMTimeSubtract(now, lastEmitTime).seconds < emitInterval * 0.9 {
            return
        }
        emit(sample, size: lastPixelSize, at: now, duplicate: true, handler: handler)
    }

    private func emit(
        _ sample: CMSampleBuffer,
        size: PixelSize,
        at pts: CMTime,
        duplicate: Bool,
        handler: (VideoFrame) -> Void
    ) {
        sequence &+= 1
        lastEmitTime = pts
        handler(
            VideoFrame(
                timing: FrameTimestamp(seconds: CMTimeGetSeconds(pts)),
                size: size,
                sequence: sequence,
                buffer: OpaqueSampleBuffer(sample),
                isDuplicate: duplicate
            )
        )
    }

    public func update(frameRate: FrameRate) {
        guard let stream, let current = streamConfiguration else { return }
        // SCStreamConfiguration is a reference type, so this mutates the stored copy.
        current.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(max(1, frameRate.numerator))
        )
        streamConfiguration = current
        stream.updateConfiguration(current) { _ in }
    }

    public func stop() async {
        guard let stream else {
            isRunning = false
            return
        }
        isRunning = false
        cadenceTimer?.cancel()
        cadenceTimer = nil
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stream.stopCapture { _ in
                continuation.resume()
            }
        }
        self.stream = nil
        videoHandler = nil
        audioHandler = nil
        lastSampleBuffer = nil
        lastRealFrameAt = 0
        lastEmitTime = .invalid
    }

    // MARK: - Output

    private func handleVideo(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid, let handler = videoHandler else { return }
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else {
            return
        }
        // `.complete` is the only status carrying a fresh frame. Idle frames say
        // "nothing changed", which the encoder already infers from timestamps.
        guard status == .complete else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let size = PixelSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        lastSampleBuffer = sampleBuffer
        lastPixelSize = size
        lastRealFrameAt = CACurrentMediaTime()
        emit(sampleBuffer, size: size, at: pts, duplicate: false, handler: handler)
    }

    private func handleAudio(_ sampleBuffer: CMSampleBuffer) {
        guard sampleBuffer.isValid, let handler = audioHandler else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        handler(
            AudioFrame(
                timing: FrameTimestamp(seconds: CMTimeGetSeconds(pts)),
                track: .system,
                sampleRate: 48_000,
                channelCount: 2,
                buffer: OpaqueSampleBuffer(sampleBuffer)
            )
        )
    }
}

extension ScreenCaptureBackend: SCStreamOutput {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        switch type {
        case .screen: handleVideo(sampleBuffer)
        case .audio: handleAudio(sampleBuffer)
        case .microphone: break
        @unknown default: break
        }
    }
}

extension ScreenCaptureBackend: SCStreamDelegate {
    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        isRunning = false
        NSLog("[FrameRec] ScreenCaptureKit stopped: %@", error.localizedDescription)
    }
}
