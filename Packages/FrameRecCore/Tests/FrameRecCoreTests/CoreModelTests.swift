import XCTest
@testable import FrameRecCore

final class CursorTrackTests: XCTestCase {
    func testRoundTrip() {
        let samples = [
            CursorSample(t: 0, x: 10, y: 20),
            CursorSample(t: 16, x: 11, y: 21, visible: false),
            CursorSample(t: 33, x: 12, y: 22, button: .left)
        ]
        let data = CursorTrackCodec.encode(samples)
        XCTAssertEqual(data.filter { $0 == 0x0A }.count, 3)
        XCTAssertEqual(CursorTrackCodec.decode(data), samples)
    }

    func testTruncatedLineIsIgnored() {
        let samples = [CursorSample(t: 0, x: 1, y: 2), CursorSample(t: 16, x: 3, y: 4)]
        var data = CursorTrackCodec.encode(samples)
        // Simulate a crash mid-write: half a JSON object at the end.
        data.append(contentsOf: Array(#"{"t":32,"x":5"#.utf8))
        let decoded = CursorTrackCodec.decode(data)
        XCTAssertEqual(decoded, samples)
    }

    func testBinarySearchReturnsFloorSample() {
        let samples = (0..<10).map { CursorSample(t: Int64($0 * 10), x: 0, y: 0) }
        XCTAssertEqual(CursorTrackCodec.index(of: FrameTimestamp(milliseconds: 0), in: samples), 0)
        XCTAssertEqual(CursorTrackCodec.index(of: FrameTimestamp(milliseconds: 34), in: samples), 3)
        XCTAssertEqual(CursorTrackCodec.index(of: FrameTimestamp(milliseconds: 35), in: samples), 3)
        XCTAssertEqual(CursorTrackCodec.index(of: FrameTimestamp(milliseconds: 1_000), in: samples), 9)
        XCTAssertNil(CursorTrackCodec.index(of: FrameTimestamp(milliseconds: -1), in: samples))
        XCTAssertNil(CursorTrackCodec.index(of: .zero, in: []))
    }

    func testEmptyTrackEncodesToEmptyData() {
        XCTAssertEqual(CursorTrackCodec.encode([]), Data())
        XCTAssertEqual(CursorTrackCodec.decode(Data()), [])
    }
}

final class CursorRenderPlannerTests: XCTestCase {
    private let settings = CursorSettings(
        recordsCursorTrack: true,
        highlightsClicks: true,
        cursorScale: 1.0,
        clickHighlightRadius: 30,
        clickHighlightDuration: FrameTimestamp(milliseconds: 500)
    )

    func testPositionMapsFromPointsToPixels() {
        let samples = [CursorSample(t: 0, x: 100, y: 50)]
        let state = CursorRenderPlanner.state(
            at: FrameTimestamp(milliseconds: 0),
            samples: samples,
            origin: PixelPoint(x: 20, y: 10),
            scaleFactor: 2,
            settings: settings
        )
        // (100-20)*2 = 160, (50-10)*2 = 80
        XCTAssertEqual(state.position, PixelPoint(x: 160, y: 80))
        XCTAssertTrue(state.isVisible)
    }

    func testCursorScaleNeverMovesThePosition() {
        var scaled = settings
        scaled.cursorScale = 1.5
        let samples = [CursorSample(t: 0, x: 10, y: 10)]
        let state = CursorRenderPlanner.state(
            at: .zero, samples: samples, origin: .zero, scaleFactor: 2, settings: scaled
        )
        // cursorScale only sizes the sprite; the hotspot stays at 10pt * 2 = 20px.
        XCTAssertEqual(state.position, PixelPoint(x: 20, y: 20))
    }

    func testHighlightAppearsOnlyInsideWindow() {
        let samples = [
            CursorSample(t: 0, x: 10, y: 10),
            CursorSample(t: 200, x: 10, y: 10, button: .left),
            CursorSample(t: 240, x: 12, y: 10)
        ]
        let during = CursorRenderPlanner.state(
            at: FrameTimestamp(milliseconds: 300), samples: samples, origin: .zero, scaleFactor: 1, settings: settings
        )
        XCTAssertEqual(during.activeHighlights.count, 1)
        XCTAssertEqual(during.activeHighlights.first?.button, .left)

        let after = CursorRenderPlanner.state(
            at: FrameTimestamp(milliseconds: 900), samples: samples, origin: .zero, scaleFactor: 1, settings: settings
        )
        XCTAssertTrue(after.activeHighlights.isEmpty)
    }

    func testClicklessSamplesProduceNoHighlights() {
        let samples = (0..<5).map { CursorSample(t: Int64($0 * 16), x: 1, y: 1) }
        let state = CursorRenderPlanner.state(
            at: FrameTimestamp(milliseconds: 64), samples: samples, origin: .zero, scaleFactor: 1, settings: settings
        )
        XCTAssertTrue(state.activeHighlights.isEmpty)
    }

    func testHiddenCursorStillReportsPosition() {
        let samples = [CursorSample(t: 0, x: 5, y: 5, visible: false)]
        let state = CursorRenderPlanner.state(
            at: .zero, samples: samples, origin: .zero, scaleFactor: 1, settings: settings
        )
        XCTAssertFalse(state.isVisible)
        XCTAssertEqual(state.position, PixelPoint(x: 5, y: 5))
    }
}

final class RecordingConfigurationTests: XCTestCase {
    func testNormalisationDisablesVoiceProcessingWithoutMicrophone() {
        var configuration = RecordingConfiguration(source: .display(DisplayIdentifier(rawValue: 1)))
        configuration.audio.capturesMicrophone = false
        configuration.audio.voiceProcessingEnabled = true
        XCTAssertFalse(configuration.normalised().audio.voiceProcessingEnabled)
    }

    func testBurningCursorDisablesDataTrack() {
        var configuration = RecordingConfiguration(source: .display(DisplayIdentifier(rawValue: 1)))
        configuration.video.burnsCursorIntoPixels = true
        configuration.cursor.recordsCursorTrack = true
        XCTAssertFalse(configuration.normalised().cursor.recordsCursorTrack)
    }

    func testValidationRejectsEmptyRegion() {
        let region = RegionSelection(
            display: DisplayIdentifier(rawValue: 1),
            rect: .zero,
            scaleFactor: 2
        )
        let configuration = RecordingConfiguration(source: .region(region))
        XCTAssertThrowsError(try configuration.validate())
    }

    func testValidationRejectsAbsurdCountdown() {
        var configuration = RecordingConfiguration(source: .display(DisplayIdentifier(rawValue: 1)))
        configuration.countdownSeconds = 30
        XCTAssertThrowsError(try configuration.validate())
    }

    func testResolutionPolicyPreservesAspectRatio() {
        let size = PixelSize(width: 3840, height: 2160)
        XCTAssertEqual(ResolutionPolicy.upTo1080p.constrain(size), PixelSize(width: 1920, height: 1080))
        XCTAssertEqual(ResolutionPolicy.native.constrain(size), size)
    }

    func testConfigurationIsCodable() throws {
        var configuration = RecordingConfiguration(
            source: .region(
                RegionSelection(
                    display: DisplayIdentifier(rawValue: 2),
                    rect: PixelRect(x: 10, y: 20, width: 800, height: 600),
                    scaleFactor: 2
                )
            )
        )
        configuration.audio.capturesMicrophone = true
        configuration.video.codec = .hevc

        let data = try JSONEncoder().encode(configuration)
        let decoded = try JSONDecoder().decode(RecordingConfiguration.self, from: data)
        XCTAssertEqual(decoded, configuration)
    }
}

