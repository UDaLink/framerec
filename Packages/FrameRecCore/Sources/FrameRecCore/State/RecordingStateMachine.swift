import Foundation

/// Formal lifecycle of a recording. The UI, the engine and the recovery code
/// all read the same value, so there is exactly one answer to "what is
/// happening right now".
public enum RecordingState: Equatable, Sendable {
    case idle
    case preparing
    case countingDown(remaining: Int)
    case recording
    case paused
    case stopping
    case finalizing
    case finished(RecordingArtifact)
    case failed(FrameRecError)

    public var isActive: Bool {
        switch self {
        case .preparing, .countingDown, .recording, .paused, .stopping, .finalizing:
            return true
        case .idle, .finished, .failed:
            return false
        }
    }

    public var isRecording: Bool {
        self == .recording || self == .paused
    }
}

public enum RecordingEvent: Equatable, Sendable {
    case prepare
    case beginCountdown(remaining: Int)
    case countdownTick
    case beginRecording
    case pause
    case resume
    case stop
    case beginFinalizing
    case complete(RecordingArtifact)
    case fail(FrameRecError)
    case reset
}

public enum StateTransitionError: Error, Equatable {
    case notAllowed(from: RecordingState, event: RecordingEvent)
}

/// A pure, deterministic state machine. It owns the recording clock as well:
/// pause/resume accounting lives here so that the engine never has to reason
/// about wall time in two places.
public struct RecordingStateMachine: Sendable {
    public private(set) var state: RecordingState = .idle
    /// Total recorded duration, excluding paused intervals.
    public private(set) var recordedDuration: FrameTimestamp = .zero
    private var lastResumeAt: FrameTimestamp?

    public init() {}

    /// Duration that should be written to the file right now.
    public func duration(at now: FrameTimestamp) -> FrameTimestamp {
        guard let lastResumeAt, state == .recording else { return recordedDuration }
        return recordedDuration + (now - lastResumeAt)
    }

    public mutating func apply(_ event: RecordingEvent, now: FrameTimestamp) throws {
        switch (state, event) {
        case (.idle, .prepare):
            state = .preparing

        case (.preparing, .beginCountdown(let remaining)):
            state = .countingDown(remaining: max(0, remaining))

        case (.preparing, .beginRecording):
            beginRecording(at: now)

        case (.countingDown(let remaining), .countdownTick):
            state = remaining > 0 ? .countingDown(remaining: remaining - 1) : .countingDown(remaining: 0)

        case (.countingDown, .beginRecording):
            beginRecording(at: now)

        case (.countingDown, .stop),
             (.preparing, .stop):
            state = .stopping

        case (.recording, .pause):
            recordedDuration = duration(at: now)
            lastResumeAt = nil
            state = .paused

        case (.paused, .resume):
            lastResumeAt = now
            state = .recording

        case (.recording, .stop), (.paused, .stop):
            recordedDuration = duration(at: now)
            lastResumeAt = nil
            state = .stopping

        case (.stopping, .beginFinalizing):
            state = .finalizing

        case (.finalizing, .complete(let artifact)):
            recordedDuration = artifact.duration
            state = .finished(artifact)

        case (_, .fail(let error)):
            recordedDuration = duration(at: now)
            lastResumeAt = nil
            state = .failed(error)

        case (.finished, .reset), (.failed, .reset), (.idle, .reset):
            reset()

        default:
            throw StateTransitionError.notAllowed(from: state, event: event)
        }
    }

    public mutating func reset() {
        state = .idle
        recordedDuration = .zero
        lastResumeAt = nil
    }

    private mutating func beginRecording(at now: FrameTimestamp) {
        recordedDuration = .zero
        lastResumeAt = now
        state = .recording
    }
}
