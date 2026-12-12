import XCTest
@testable import FrameRecCore

final class BitratePolicyTests: XCTestCase {
    private let hd = PixelSize(width: 1920, height: 1080)

    func test1080p60HitsDocumentedTargets() {
        XCTAssertEqual(BitratePolicy.bitrate(for: hd, frameRate: .fps60, preset: .light, codec: .h264), 8_000_000)
        XCTAssertEqual(BitratePolicy.bitrate(for: hd, frameRate: .fps60, preset: .standard, codec: .h264), 16_000_000)
        XCTAssertEqual(BitratePolicy.bitrate(for: hd, frameRate: .fps60, preset: .high, codec: .h264), 32_100_000)
    }

    func testHEVCIsRoughlyOneThirdSmaller() {
        let h264 = BitratePolicy.bitrate(for: hd, frameRate: .fps60, preset: .standard, codec: .h264)
        let hevc = BitratePolicy.bitrate(for: hd, frameRate: .fps60, preset: .standard, codec: .hevc)
        XCTAssertLessThan(hevc, h264)
        XCTAssertEqual(Double(hevc) / Double(h264), 0.65, accuracy: 0.05)
    }

    func testScalesWithPixelCount() {
        let small = BitratePolicy.bitrate(for: PixelSize(width: 1280, height: 720), frameRate: .fps30, preset: .standard, codec: .h264)
        let large = BitratePolicy.bitrate(for: PixelSize(width: 3840, height: 2160), frameRate: .fps60, preset: .standard, codec: .h264)
        XCTAssertLessThan(small, large)
        // 4K60 should not silently explode past the ceiling.
        XCTAssertLessThanOrEqual(large, BitratePolicy.maximumBitrate)
    }

    func testClampsAtBothEnds() {
        let tiny = BitratePolicy.bitrate(for: PixelSize(width: 320, height: 200), frameRate: .fps24, preset: .light, codec: .hevc)
        XCTAssertGreaterThanOrEqual(tiny, BitratePolicy.minimumBitrate)

        let huge = BitratePolicy.bitrate(for: PixelSize(width: 7680, height: 4320), frameRate: .fps120, preset: .high, codec: .h264)
        XCTAssertLessThanOrEqual(huge, BitratePolicy.maximumBitrate)
    }

    func testAudioBitrate() {
        XCTAssertEqual(BitratePolicy.audioBitrate(channelCount: 2), 192_000)
        XCTAssertEqual(BitratePolicy.audioBitrate(channelCount: 1), 128_000)
    }

    func testDiskBudgetIsConservative() {
        let bytes = DiskBudget.estimatedBytes(
            videoBitrate: 16_000_000,
            audioBitrates: [192_000],
            duration: FrameTimestamp(seconds: 60)
        )
        // 60 s at ~16.2 Mbps is ~121 MB.
        XCTAssertEqual(Double(bytes) / 1_000_000, 121.4, accuracy: 2)
        let required = DiskBudget.requiredFreeBytes(forEstimated: bytes)
        XCTAssertGreaterThan(required, bytes * 2)
    }
}

final class FileNamingTests: XCTestCase {
    func testSanitizeRemovesHostileCharacters() {
        XCTAssertEqual(FileNaming.sanitize("a/b:c*d?"), "a-b-c-d-")
        XCTAssertEqual(FileNaming.sanitize("   "), "Recording")
        XCTAssertEqual(FileNaming.sanitize("Safari — Apple"), "Safari — Apple")
    }

    func testSanitizeTruncatesLongTitles() {
        let long = String(repeating: "x", count: 200)
        XCTAssertEqual(FileNaming.sanitize(long).count, 80)
    }

    func testStemIsChronologicalAndReadable() {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = 12
        components.hour = 10
        components.minute = 30
        components.second = 15
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let date = calendar.date(from: components)!

        let source = CaptureSourceDescription(kind: .display, displayName: "Built-in Display")
        let stem = FileNaming.stem(for: date, source: source, timeZone: TimeZone(identifier: "Asia/Shanghai")!)
        XCTAssertEqual(stem, "2026-12-12 10-30-15 Display")
    }

    func testPartialNameKeepsMarkerVisible() {
        let name = FileNaming.partialName(stem: "2026-12-12 10-30-15 Display", codec: .h264)
        XCTAssertTrue(name.hasSuffix(".partial.mp4"))
    }
}
