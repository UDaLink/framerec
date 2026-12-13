import XCTest
@testable import FrameRecCore

final class ClickHighlightPlannerTests: XCTestCase {
    private let settings = CursorSettings(
        mode: .enhanced,
        clickHighlightRadius: 30,
        clickHighlightDuration: FrameTimestamp(milliseconds: 500)
    )

    func testPositionMapsFromPointsToPixels() {
        let clicks = [ClickHighlight(timestamp: .zero, position: PixelPoint(x: 100, y: 50), button: .left)]
        let rings = ClickHighlightPlanner.rings(
            at: FrameTimestamp(milliseconds: 100),
            clicks: clicks,
            origin: PixelPoint(x: 20, y: 10),
            scaleFactor: 2,
            settings: settings,
            outputSize: PixelSize(width: 400, height: 300)
        )
        XCTAssertEqual(rings.count, 1)
        // (100-20)*2 = 160, (50-10)*2 = 80
        XCTAssertEqual(rings.first?.position, PixelPoint(x: 160, y: 80))
        XCTAssertGreaterThan(rings.first?.opacity ?? 0, 0)
    }

    func testClickFadesAndExpires() {
        let clicks = [ClickHighlight(timestamp: .zero, position: PixelPoint(x: 10, y: 10), button: .left)]
        let early = ClickHighlightPlanner.rings(
            at: FrameTimestamp(milliseconds: 10), clicks: clicks, origin: .zero, scaleFactor: 1, settings: settings
        )
        let late = ClickHighlightPlanner.rings(
            at: FrameTimestamp(milliseconds: 480), clicks: clicks, origin: .zero, scaleFactor: 1, settings: settings
        )
        let expired = ClickHighlightPlanner.rings(
            at: FrameTimestamp(milliseconds: 600), clicks: clicks, origin: .zero, scaleFactor: 1, settings: settings
        )
        XCTAssertGreaterThan(early.first?.opacity ?? 0, late.first?.opacity ?? 0)
        XCTAssertTrue(expired.isEmpty)
    }

    func testNativeModeDoesNotDrawAnything() {
        var native = settings
        native.mode = .native
        let clicks = [ClickHighlight(timestamp: .zero, position: PixelPoint(x: 10, y: 10), button: .left)]
        XCTAssertTrue(ClickHighlightPlanner.rings(
            at: FrameTimestamp(milliseconds: 100), clicks: clicks, origin: .zero, scaleFactor: 1, settings: native
        ).isEmpty)
    }

    func testClickOutsideRegionIsDropped() {
        let clicks = [ClickHighlight(timestamp: .zero, position: PixelPoint(x: 500, y: 500), button: .left)]
        let rings = ClickHighlightPlanner.rings(
            at: FrameTimestamp(milliseconds: 100),
            clicks: clicks,
            origin: .zero,
            scaleFactor: 1,
            settings: settings,
            outputSize: PixelSize(width: 200, height: 200)
        )
        XCTAssertTrue(rings.isEmpty)
    }

    func testPruneKeepsOnlyLiveClicks() {
        let clicks = [
            ClickHighlight(timestamp: .zero, position: .zero, button: .left),
            ClickHighlight(timestamp: FrameTimestamp(milliseconds: 400), position: .zero, button: .left)
        ]
        let kept = ClickHighlightPlanner.prune(clicks, at: FrameTimestamp(milliseconds: 600), settings: settings)
        XCTAssertEqual(kept.count, 1)
        XCTAssertEqual(kept.first?.timestamp, FrameTimestamp(milliseconds: 400))
    }

    func testSettingsMigrationFromCursorTrackEra() throws {
        let legacy = """
        {"recordsCursorTrack":true,"highlightsClicks":true,"cursorScale":1.15,
         "clickHighlightRadius":34,"clickHighlightDuration":{"nanoseconds":520000000}}
        """
        let decoded = try JSONDecoder().decode(CursorSettings.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.mode, .native)
        XCTAssertEqual(decoded.clickHighlightRadius, 34)
    }
}

final class RecordingConfigurationTests: XCTestCase {
    func testNormalisationDisablesVoiceProcessingWithoutMicrophone() {
        var configuration = RecordingConfiguration(source: .display(DisplayIdentifier(rawValue: 1)))
        configuration.audio.capturesMicrophone = false
        configuration.audio.voiceProcessingEnabled = true
        XCTAssertFalse(configuration.normalised().audio.voiceProcessingEnabled)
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

