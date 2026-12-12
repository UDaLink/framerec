import XCTest
@testable import FrameRecCore

final class RecordingStateMachineTests: XCTestCase {
    private func artifact(duration: FrameTimestamp = FrameTimestamp(seconds: 12)) -> RecordingArtifact {
        RecordingArtifact(
            sessionID: UUID(),
            rawVideoURL: URL(fileURLWithPath: "/tmp/a.mp4"),
            manifestURL: URL(fileURLWithPath: "/tmp/recording.json"),
            duration: duration,
            byteSize: 1_000,
            pixelSize: PixelSize(width: 1920, height: 1080),
            sourceSummary: "Display",
            createdAt: Date()
        )
    }

    func testHappyPath() throws {
        var machine = RecordingStateMachine()
        XCTAssertEqual(machine.state, .idle)

        try machine.apply(.prepare, now: FrameTimestamp(seconds: 0))
        XCTAssertEqual(machine.state, .preparing)

        try machine.apply(.beginCountdown(remaining: 3), now: FrameTimestamp(seconds: 0))
        XCTAssertEqual(machine.state, .countingDown(remaining: 3))

        try machine.apply(.countdownTick, now: FrameTimestamp(seconds: 1))
        XCTAssertEqual(machine.state, .countingDown(remaining: 2))

        try machine.apply(.beginRecording, now: FrameTimestamp(seconds: 3))
        XCTAssertEqual(machine.state, .recording)

        try machine.apply(.stop, now: FrameTimestamp(seconds: 15))
        XCTAssertEqual(machine.state, .stopping)

        try machine.apply(.beginFinalizing, now: FrameTimestamp(seconds: 15))
        let result = artifact()
        try machine.apply(.complete(result), now: FrameTimestamp(seconds: 15))
        XCTAssertEqual(machine.state, .finished(result))
    }

    func testPauseExcludesIntervalsFromDuration() throws {
        var machine = RecordingStateMachine()
        try machine.apply(.prepare, now: FrameTimestamp(seconds: 0))
        try machine.apply(.beginRecording, now: FrameTimestamp(seconds: 10))

        // Record for 5 seconds.
        try machine.apply(.pause, now: FrameTimestamp(seconds: 15))
        XCTAssertEqual(machine.duration(at: FrameTimestamp(seconds: 15)), FrameTimestamp(seconds: 5))

        // Sitting paused must not advance the clock, no matter how long.
        XCTAssertEqual(machine.duration(at: FrameTimestamp(seconds: 95)), FrameTimestamp(seconds: 5))

        try machine.apply(.resume, now: FrameTimestamp(seconds: 95))
        // Three more recorded seconds after a 80 second pause.
        XCTAssertEqual(machine.duration(at: FrameTimestamp(seconds: 98)), FrameTimestamp(seconds: 8))

        try machine.apply(.stop, now: FrameTimestamp(seconds: 98))
        XCTAssertEqual(machine.recordedDuration, FrameTimestamp(seconds: 8))
    }

    func testStoppingWhilePausedUsesPausedDuration() throws {
        var machine = RecordingStateMachine()
        try machine.apply(.prepare, now: .zero)
        try machine.apply(.beginRecording, now: FrameTimestamp(seconds: 1))
        try machine.apply(.pause, now: FrameTimestamp(seconds: 4))
        try machine.apply(.stop, now: FrameTimestamp(seconds: 60))
        XCTAssertEqual(machine.recordedDuration, FrameTimestamp(seconds: 3))
    }

    func testInvalidTransitionsAreRejected() {
        var machine = RecordingStateMachine()
        XCTAssertThrowsError(try machine.apply(.pause, now: .zero)) { error in
            XCTAssertEqual(
                error as? StateTransitionError,
                .notAllowed(from: .idle, event: .pause)
            )
        }
        XCTAssertEqual(machine.state, .idle, "A rejected event must not mutate state")
    }

    func testFailureFreezesDuration() throws {
        var machine = RecordingStateMachine()
        try machine.apply(.prepare, now: .zero)
        try machine.apply(.beginRecording, now: FrameTimestamp(seconds: 0))
        try machine.apply(.fail(.captureFailed("stream died")), now: FrameTimestamp(seconds: 7))
        XCTAssertEqual(machine.state, .failed(.captureFailed("stream died")))
        XCTAssertEqual(machine.recordedDuration, FrameTimestamp(seconds: 7))
        XCTAssertEqual(machine.duration(at: FrameTimestamp(seconds: 100)), FrameTimestamp(seconds: 7))
    }

    func testResetOnlyLeavesTerminalStates() throws {
        var machine = RecordingStateMachine()
        try machine.apply(.prepare, now: .zero)
        XCTAssertThrowsError(try machine.apply(.reset, now: .zero))

        try machine.apply(.fail(.cancelled), now: .zero)
        try machine.apply(.reset, now: .zero)
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.recordedDuration, .zero)
    }
}
