import XCTest
import SwiftUI
import FrameRecCore
import FrameRecSystem
import FrameRecFeatures
@testable import FrameRec

@MainActor
final class AppSmokeTests: XCTestCase {
    func testBundleIdentifierMatchesTCCIdentity() {
        // The screen-recording grant is keyed to this exact identifier. Changing
        // it silently resets every user's permission, so it is pinned by a test.
        XCTAssertEqual(AppInfo.bundleIdentifier, "io.github.udalink.FrameRec")
    }

    func testDefaultSettingsProduceUsableConfiguration() {
        let settings = AppSettings()
        let configuration = settings.recordingConfiguration(for: .display(DisplayIdentifier(rawValue: 1)))
        let bitrate = BitratePolicy.bitrate(
            for: PixelSize(width: 1920, height: 1080),
            frameRate: configuration.video.frameRate,
            preset: configuration.video.bitratePreset,
            codec: configuration.video.codec
        )
        XCTAssertGreaterThan(bitrate, 0)
    }

    /// Hosting the real settings window catches the class of bug a compile cannot:
    /// a `@Bindable` initialised in the wrong order, or a picker whose tag type does
    /// not match its selection.
    func testSettingsViewHostsWithoutCrashing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("framerec-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
        let model = SettingsModel(store: store, catalog: SystemDeviceCatalog())
        let controller = NSHostingController(rootView: SettingsView(model: model))
        controller.view.frame = NSRect(x: 0, y: 0, width: 560, height: 560)
        controller.view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(controller.view.fittingSize.width, 0)
    }

    func testHistoryViewHostsWithoutCrashing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("framerec-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let model = HistoryModel(root: directory) { _ in nil }
        let view = HistoryView(model: model, onExportGIF: { _ in }, onCompose: { _ in })
        let controller = NSHostingController(rootView: view)
        controller.view.frame = NSRect(x: 0, y: 0, width: 720, height: 520)
        controller.view.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(controller.view.fittingSize.width, 0)
    }
}
