import Foundation
import ScreenCaptureKit
import CoreMedia
import CoreVideo
import CoreGraphics
import AppKit
import FrameRecCore
import FrameRecRender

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
/// - **420v by default.** ScreenCaptureKit converts once into a bi-planar
///   buffer that VideoToolbox accepts directly, so the encoder never sees BGRA.
/// - **The system pointer is captured in the pixels.** There is no cursor
///   sidecar and no post-production pass; stopping the stream is the last step.
/// - **Enhanced click highlights use BGRA + one small Metal pass**, and only on
///   frames where a ring is actually visible.
/// - **queueDepth 5.** Deep enough to survive a hiccup without a skipped frame,
///   shallow enough that latency stays under ~80 ms.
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

    // Enhanced click highlights. All nil/disabled for the native path.
    private var clickTracker: ClickTracker?
    private var clickRenderer: ClickHighlightRenderer?
    private var clickPool: CVPixelBufferPool?
    private var cursorSettings: CursorSettings = .default
    private var contentOrigin: PixelPoint = .zero
    private var contentScale: Double = 1
    private var enhancedCursor = false
    private var didWarnAboutUnavailableRenderer = false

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
        // A window recording cannot receive a reliable screen-space click
        // overlay once the window moves, so it keeps the native pointer only.
        let wantsEnhanced = configuration.cursor.mode == .enhanced
            && configuration.source.kind != .window
        var renderer: ClickHighlightRenderer?
        if wantsEnhanced {
            do {
                renderer = try ClickHighlightRenderer()
            } catch {
                NSLog("[FrameRec] Click renderer unavailable: %@", error.localizedDescription)
            }
        }
        self.enhancedCursor = renderer != nil
        self.clickRenderer = renderer
        self.cursorSettings = configuration.cursor
        self.contentOrigin = contentOrigin
        self.contentScale = scale

        streamConfig.pixelFormat = enhancedCursor
            ? kCVPixelFormatType_32BGRA
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        streamConfig.colorSpaceName = CGColorSpace.sRGB
        streamConfig.minimumFrameInterval = Self.frameInterval(for: effectiveFrameRate)
        streamConfig.queueDepth = 5
        // The pointer is part of the image. QuickTime and every native recorder
        // do this for a reason: it is one compositor operation, not a second
        // encode pass, and it is always in the right place.
        streamConfig.showsCursor = true
        // System audio is always delivered so the menu can turn it on halfway
        // through a take without restarting the video stream. The engine gates
        // the samples that are actually written.
        streamConfig.capturesAudio = true
        if #available(macOS 15.0, *) {
            // FrameRec owns the microphone as a separate, explicitly gated
            // track. Never let ScreenCaptureKit silently fold it into system
            // audio, where the microphone switch could not control it.
            streamConfig.captureMicrophone = false
        }
        streamConfig.sampleRate = configuration.audio.sampleRate
        streamConfig.channelCount = 2
        streamConfig.excludesCurrentProcessAudio = true
        streamConfig.scalesToFit = false
        streamConfig.preservesAspectRatio = true

        if enhancedCursor {
            self.clickTracker = ClickTracker()
            self.clickPool = Self.makePixelBufferPool(width: pixelSize.width, height: pixelSize.height)
        } else {
            self.clickTracker = nil
            self.clickPool = nil
        }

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

    private static func frameInterval(for rate: FrameRate) -> CMTime {
        // 29.97 is 30000/1001, not 30000 fps. Put the denominator in the
        // value and the numerator in the timescale so broadcast rates survive.
        CMTime(
            value: CMTimeValue(max(1, rate.denominator)),
            timescale: CMTimeScale(max(1, rate.numerator))
        )
    }

    private static func makePixelBufferPool(width: Int, height: Int) -> CVPixelBufferPool? {
        let attributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var pool: CVPixelBufferPool?
        CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &pool)
        return pool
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
        if enhancedCursor {
            clickTracker?.start()
        }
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
        let output = processedSample(sample, at: pts, size: size)
        handler(
            VideoFrame(
                timing: FrameTimestamp(seconds: CMTimeGetSeconds(pts)),
                size: size,
                sequence: sequence,
                buffer: OpaqueSampleBuffer(output),
                isDuplicate: duplicate
            )
        )
    }

    /// Applies the optional click ring in the capture path, before the frame
    /// enters the encoder. With no active ring this returns the original sample
    /// buffer untouched — no copy, no colour conversion, no GPU work.
    private func processedSample(_ sample: CMSampleBuffer, at pts: CMTime, size: PixelSize) -> CMSampleBuffer {
        guard enhancedCursor,
              let tracker = clickTracker,
              let renderer = clickRenderer,
              let pool = clickPool,
              let format = CMSampleBufferGetFormatDescription(sample),
              let imageBuffer = CMSampleBufferGetImageBuffer(sample) else {
            return sample
        }

        let clicks = tracker.snapshot()
        guard !clicks.isEmpty else { return sample }
        let timestamp = FrameTimestamp(seconds: CMTimeGetSeconds(pts))
        let rings = ClickHighlightPlanner.rings(
            at: timestamp,
            clicks: clicks,
            origin: contentOrigin,
            scaleFactor: contentScale,
            settings: cursorSettings,
            outputSize: size
        )
        guard !rings.isEmpty else { return sample }

        var output: CVPixelBuffer?
        let threshold: [String: Any] = [
            kCVPixelBufferPoolAllocationThresholdKey as String: 6
        ]
        let status = CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(
            kCFAllocatorDefault, pool, threshold as CFDictionary, &output
        )
        guard status == kCVReturnSuccess, let output else { return sample }

        guard renderer.render(base: imageBuffer, into: output, rings: rings) else {
            if !didWarnAboutUnavailableRenderer {
                didWarnAboutUnavailableRenderer = true
                NSLog("[FrameRec] Click overlay render failed; continuing with native pointer only")
            }
            return sample
        }

        var timing = CMSampleTimingInfo(
            duration: CMSampleBufferGetDuration(sample),
            presentationTimeStamp: pts,
            decodeTimeStamp: .invalid
        )
        if !timing.duration.isValid || timing.duration <= .zero {
            timing.duration = CMTime(value: 1, timescale: CMTimeScale(max(1, 60)))
        }
        var rendered: CMSampleBuffer?
        let result = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault,
            imageBuffer: output,
            formatDescription: format,
            sampleTiming: &timing,
            sampleBufferOut: &rendered
        )
        guard result == noErr, let rendered else { return sample }
        return rendered
    }

    public func update(frameRate: FrameRate) {
        guard let stream, let current = streamConfiguration else { return }
        // SCStreamConfiguration is a reference type, so this mutates the stored copy.
        current.minimumFrameInterval = Self.frameInterval(for: frameRate)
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
        clickTracker?.stop()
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
