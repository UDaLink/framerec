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
            DisplayDescriptor(
                id: DisplayIdentifier(rawValue: display.displayID),
                frame: PixelRect(
                    x: Double(display.frame.origin.x),
                    y: Double(display.frame.origin.y),
                    width: Int(display.width),
                    height: Int(display.height)
                ),
                scaleFactor: displayScale(for: display.displayID),
                pixelSize: PixelSize(width: display.width, height: display.height),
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
            explicitPixelSize = PixelSize(width: display.width, height: display.height)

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

        let streamConfig = SCStreamConfiguration()
        streamConfig.width = max(2, pixelSize.width)
        streamConfig.height = max(2, pixelSize.height)
        streamConfig.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        streamConfig.colorSpaceName = CGColorSpace.sRGB
        streamConfig.minimumFrameInterval = CMTime(
            value: 1,
            timescale: CMTimeScale(max(1, configuration.video.frameRate.numerator))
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

        return CapturePreparation(
            sourceDescription: description,
            pixelSize: pixelSize,
            scaleFactor: scale,
            frameRate: configuration.video.frameRate,
            frameRateWasClamped: false,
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
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stream.stopCapture { _ in
                continuation.resume()
            }
        }
        self.stream = nil
        videoHandler = nil
        audioHandler = nil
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

        sequence &+= 1
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let size = PixelSize(
            width: CVPixelBufferGetWidth(pixelBuffer),
            height: CVPixelBufferGetHeight(pixelBuffer)
        )
        handler(
            VideoFrame(
                timing: FrameTimestamp(seconds: CMTimeGetSeconds(pts)),
                size: size,
                sequence: sequence,
                buffer: OpaqueSampleBuffer(sampleBuffer)
            )
        )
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
