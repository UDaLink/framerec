import Foundation
import CoreGraphics
import CoreMedia
import FrameRecCore

/// Watches for mouse-down transitions without an event tap or Accessibility
/// permission.
///
/// Polling is intentional: `CGEventSource.buttonState` and
/// `CGEvent(source: nil)?.location` are available to a screen recorder that
/// already has Screen Recording access. A global event tap would add a second,
/// much heavier permission prompt just to draw a click ring.
public final class ClickTracker {
    private let queue = DispatchQueue(label: "app.framerec.clicks", qos: .userInitiated)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var clicks: [ClickHighlight] = []

    private var lastLeft = false
    private var lastRight = false
    private var lastOther = false

    private let sampleInterval: TimeInterval = 1.0 / 120.0
    /// Clicks older than this cannot affect a frame. A small margin covers the
    /// longest supported highlight duration.
    private let retention: TimeInterval = 5

    public init() {}

    public func start() {
        stop()
        lock.lock()
        clicks.removeAll(keepingCapacity: true)
        lastLeft = false
        lastRight = false
        lastOther = false
        lock.unlock()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: sampleInterval, leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in self?.tick() }
        timer.resume()
        self.timer = timer
    }

    public func stop() {
        timer?.cancel()
        timer = nil
        lock.lock()
        clicks.removeAll(keepingCapacity: false)
        lock.unlock()
    }

    /// A snapshot for the capture thread. The array is tiny (a handful of
    /// clicks at most), so copying under the lock is cheaper than keeping the
    /// renderer on a shared mutable buffer.
    public func snapshot() -> [ClickHighlight] {
        lock.lock()
        defer { lock.unlock() }
        return clicks
    }

    private func tick() {
        guard let event = CGEvent(source: nil) else { return }
        let left = CGEventSource.buttonState(.combinedSessionState, button: .left)
        let right = CGEventSource.buttonState(.combinedSessionState, button: .right)
        let other = CGEventSource.buttonState(.combinedSessionState, button: .center)

        // Global display points. The planner subtracts the recorded content
        // origin and scales to output pixels, so storing local points here
        // would subtract the origin twice for regions and secondary displays.
        let location = PixelPoint(x: event.location.x, y: event.location.y)
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        let timestamp = FrameTimestamp(seconds: CMTimeGetSeconds(now))

        var newClicks: [ClickHighlight] = []
        if left, !lastLeft { newClicks.append(ClickHighlight(timestamp: timestamp, position: location, button: .left)) }
        if right, !lastRight { newClicks.append(ClickHighlight(timestamp: timestamp, position: location, button: .right)) }
        if other, !lastOther { newClicks.append(ClickHighlight(timestamp: timestamp, position: location, button: .other)) }
        lastLeft = left
        lastRight = right
        lastOther = other

        guard !newClicks.isEmpty else { return }
        lock.lock()
        clicks.append(contentsOf: newClicks)
        let cutoff = timestamp.seconds - retention
        clicks.removeAll { $0.timestamp.seconds < cutoff }
        lock.unlock()
    }
}
