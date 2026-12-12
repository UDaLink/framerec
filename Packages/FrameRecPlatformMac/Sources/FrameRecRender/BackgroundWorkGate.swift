import Foundation

/// A tiny process-wide gate that lets background exports yield to a live
/// recording. The compositor checks it once per frame; the app closes it the
/// moment a take becomes active and opens it when the take is finalized.
///
/// This is deliberately not an actor: the compositor frame loop is synchronous
/// and calling `await` per frame would add a hop to every frame. `NSCondition`
/// gives us a cheap, explicit wait with no busy loop.
public final class BackgroundWorkGate: @unchecked Sendable {
    public static let shared = BackgroundWorkGate()

    private let condition = NSCondition()
    private var recordingActive = false

    private init() {}

    public var isRecordingActive: Bool {
        condition.lock()
        defer { condition.unlock() }
        return recordingActive
    }

    public func setRecordingActive(_ active: Bool) {
        condition.lock()
        recordingActive = active
        condition.broadcast()
        condition.unlock()
    }

    /// Blocks the calling background thread while a take is active. The wait is
    /// interruptible by `setRecordingActive(false)` and has a short timeout so a
    /// missed broadcast cannot deadlock the export forever.
    public func waitUntilRecordingStops() {
        condition.lock()
        while recordingActive {
            condition.wait(until: Date().addingTimeInterval(0.2))
        }
        condition.unlock()
    }
}
