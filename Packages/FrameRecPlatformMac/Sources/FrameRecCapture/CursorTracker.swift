import Foundation
import CoreGraphics
import FrameRecCore

/// Records the pointer as data, not as pixels.
///
/// Polling is deliberate. A global event tap would need the Accessibility
/// permission, which is a heavy ask for a recorder that otherwise needs nothing
/// but screen and microphone access. `CGEvent(source: nil)?.location` and
/// `CGEventSource.buttonState` are available without any permission.
///
/// The output is newline-delimited JSON, appended as it goes, so a crash costs
/// at most one truncated line.
public final class CursorTracker: CursorTrackRecorder {
    private let queue = DispatchQueue(label: "app.framerec.cursor", qos: .userInitiated)
    private var timer: DispatchSourceTimer?
    private var handle: FileHandle?

    private var contentOrigin: PixelPoint = .zero
    private var startUptime: TimeInterval = 0
    private var lastWrittenPosition = PixelPoint(x: -1_000, y: -1_000)
    private var lastWriteTime: TimeInterval = 0
    private var lastButtonState = false
    private var sampleCount = 0
    private var clickCount = 0
    private var outputURL: URL?
    private var lastTimestampMilliseconds: Int64 = 0

    private let sampleInterval: TimeInterval = 1.0 / 120.0
    private let minimumWriteInterval: TimeInterval = 1.0 / 120.0
    private let movementThreshold: Double = 0.5
    private let heartbeatInterval: TimeInterval = 0.2

    public init() {}

    public func start(
        settings: CursorSettings,
        display: DisplayIdentifier,
        scaleFactor: Double,
        origin: PixelPoint,
        outputURL: URL
    ) throws {
        _ = stop()
        contentOrigin = origin
        startUptime = ProcessInfo.processInfo.systemUptime
        lastWrittenPosition = PixelPoint(x: -1_000, y: -1_000)
        lastWriteTime = 0
        lastButtonState = false
        sampleCount = 0
        clickCount = 0
        lastTimestampMilliseconds = 0
        self.outputURL = outputURL

        try FileManager.default.createDirectory(
            at: outputURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        handle = try FileHandle(forWritingTo: outputURL)

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: sampleInterval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    public func stop() -> CursorTrackSummary? {
        timer?.cancel()
        timer = nil
        try? handle?.synchronize()
        try? handle?.close()
        handle = nil

        guard let outputURL else { return nil }
        let duration = FrameTimestamp(nanoseconds: lastTimestampMilliseconds * 1_000_000)
        return CursorTrackSummary(
            url: outputURL,
            sampleCount: sampleCount,
            clickCount: clickCount,
            duration: duration
        )
    }

    // MARK: - Sampling

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        guard let event = CGEvent(source: nil) else { return }
        let location = event.location

        let point = PixelPoint(
            x: location.x - contentOrigin.x,
            y: location.y - contentOrigin.y
        )

        let buttons = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let rightButtons = CGEventSource.buttonState(.combinedSessionState, button: .right)
        let pressed = buttons || rightButtons
        let clickStarted = pressed && !lastButtonState
        lastButtonState = pressed

        let moved = abs(point.x - lastWrittenPosition.x) >= movementThreshold
            || abs(point.y - lastWrittenPosition.y) >= movementThreshold
        let heartbeatElapsed = now - lastWriteTime >= heartbeatInterval
        let intervalElapsed = now - lastWriteTime >= minimumWriteInterval

        guard intervalElapsed, (moved || clickStarted || heartbeatElapsed) else { return }

        lastWriteTime = now
        lastWrittenPosition = point

        let milliseconds = Int64((now - startUptime) * 1_000)
        lastTimestampMilliseconds = max(lastTimestampMilliseconds, milliseconds)

        var sample = CursorSample(t: milliseconds, x: point.x, y: point.y, visible: true)
        if clickStarted {
            sample.button = rightButtons ? .right : .left
            clickCount += 1
        }

        write(sample)
    }

    private func write(_ sample: CursorSample) {
        guard let handle else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        guard var data = try? encoder.encode(sample) else { return }
        data.append(0x0A)
        do {
            try handle.write(contentsOf: data)
            sampleCount += 1
        } catch {
            NSLog("[FrameRec] Cursor track write failed: %@", error.localizedDescription)
        }
    }
}
