import XCTest
@testable import FrameRecCore

final class CameraSettingsTests: XCTestCase {
    func testDefaultsMatchTheMenu() {
        let settings = CameraSettings.default
        XCTAssertFalse(settings.autoOpenDuringRecording)
        XCTAssertEqual(settings.defaultLayout, .circle)
        XCTAssertEqual(settings.circleDiameterRatio, 0.18, accuracy: 0.0001)
        XCTAssertEqual(settings.rectangleWidthRatio, 0.35, accuracy: 0.0001)
        XCTAssertEqual(settings.rectangleAspect, .ratio16x9)
        XCTAssertTrue(settings.mirrorsPreview)
        XCTAssertTrue(settings.showsBorder)
        XCTAssertTrue(settings.showsShadow)
        XCTAssertEqual(settings.quality, .p1080)
    }

    func testOldCameraKeysMigrateInsteadOfResettingTheFile() throws {
        let json = """
        {
          "enabled": true,
          "deviceUID": "camera-1",
          "sizeRatio": 0.25,
          "marginRatio": 0.03,
          "cornerRadiusRatio": 0.5
        }
        """.data(using: .utf8)!

        let settings = try JSONDecoder().decode(CameraSettings.self, from: json)
        XCTAssertFalse(settings.autoOpenDuringRecording)
        XCTAssertEqual(settings.deviceUID, "camera-1")
        XCTAssertEqual(settings.circleDiameterRatio, 0.25, accuracy: 0.0001)
        XCTAssertEqual(settings.rectangleWidthRatio, 0.35, accuracy: 0.0001)
        XCTAssertEqual(settings.defaultLayout, .circle)
    }

    func testRoundTripPreservesEveryNewField() throws {
        var settings = CameraSettings()
        settings.autoOpenDuringRecording = true
        settings.defaultLayout = .rectangle
        settings.circleDiameterRatio = 0.21
        settings.rectangleWidthRatio = 0.42
        settings.rectangleAspect = .ratio3x4
        settings.mirrorsPreview = false
        settings.showsBorder = false
        settings.showsShadow = false
        settings.quality = .deviceMaximum

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(CameraSettings.self, from: data)
        XCTAssertEqual(decoded, settings)
    }

    func testGeometryPutsTheCircleInTheBottomRight() {
        let settings = CameraSettings()
        let area = PixelRect(x: 0, y: 0, width: 1710, height: 1112)
        let frame = CameraGeometry.frame(
            for: settings,
            layout: .circle,
            in: area,
            screenSize: PixelSize(width: 1710, height: 1112)
        )
        XCTAssertEqual(frame.size.width, 200, accuracy: 1)
        XCTAssertEqual(frame.size.height, frame.size.width)
        XCTAssertEqual(frame.maxX, 1686, accuracy: 1)
        XCTAssertEqual(frame.origin.y, 24, accuracy: 1)
    }

    func testRectangleKeepsItsAspectRatio() {
        var settings = CameraSettings()
        settings.rectangleAspect = .ratio9x16
        let area = PixelRect(x: 0, y: 0, width: 1710, height: 1112)
        let frame = CameraGeometry.frame(
            for: settings,
            layout: .rectangle,
            in: area,
            screenSize: PixelSize(width: 1710, height: 1112)
        )
        XCTAssertEqual(Double(frame.size.width) / Double(frame.size.height), 9.0 / 16.0, accuracy: 0.01)
        XCTAssertLessThanOrEqual(frame.maxX, 1710)
        XCTAssertLessThanOrEqual(frame.maxY, 1112)
    }

    func testCircleIsClampedInsideASmallSelection() {
        let settings = CameraSettings()
        let area = PixelRect(x: 100, y: 50, width: 400, height: 300)
        let frame = CameraGeometry.frame(
            for: settings,
            layout: .circle,
            in: area,
            screenSize: PixelSize(width: 1710, height: 1112)
        )
        XCTAssertLessThanOrEqual(frame.maxX, Double(area.maxX))
        XCTAssertLessThanOrEqual(frame.maxY, Double(area.maxY))
        XCTAssertGreaterThanOrEqual(frame.origin.x, Double(area.origin.x))
        XCTAssertGreaterThanOrEqual(frame.origin.y, Double(area.origin.y))
    }

    func testFullScreenFillsTheRecordedArea() {
        let settings = CameraSettings()
        let area = PixelRect(x: 10, y: 20, width: 800, height: 600)
        let frame = CameraGeometry.frame(
            for: settings,
            layout: .fullScreen,
            in: area,
            screenSize: PixelSize(width: 1710, height: 1112)
        )
        XCTAssertEqual(frame, area)
    }

    func testTinyRegionClampsCircleAndRectangleInsideThePixels() {
        var settings = CameraSettings()
        settings.circleDiameterRatio = 0.25
        let tiny = PixelRect(x: 100, y: 100, width: 90, height: 80)
        let circle = CameraGeometry.frame(
            for: settings,
            layout: .circle,
            in: tiny,
            screenSize: PixelSize(width: 1710, height: 1112)
        )
        XCTAssertLessThanOrEqual(circle.size.width, 90)
        XCTAssertLessThanOrEqual(circle.size.height, 80)
        XCTAssertEqual(circle.size.width, circle.size.height)

        settings.rectangleAspect = .ratio9x16
        settings.rectangleWidthRatio = 0.9
        let rectangle = CameraGeometry.frame(
            for: settings,
            layout: .rectangle,
            in: tiny,
            screenSize: PixelSize(width: 1710, height: 1112)
        )
        XCTAssertLessThanOrEqual(rectangle.size.width, 90)
        XCTAssertLessThanOrEqual(rectangle.size.height, 80)
    }
}
