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
        // Hosting in a real window gives SwiftUI a concrete width; laying the view
        // out detached makes it warn about negative geometry during the first pass.
        let controller = NSHostingController(rootView: SettingsView(model: model))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.layoutIfNeeded()
        XCTAssertGreaterThan(controller.view.fittingSize.width, 0)
    }

    /// The menu bar can change system audio and microphone while the settings
    /// window is open. The window must pick that change up instead of writing
    /// its stale copy back on the next unrelated edit.
    func testSettingsModelObservesExternalAudioChanges() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("framerec-settings-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = SettingsStore(url: directory.appendingPathComponent("settings.json"))
        let model = SettingsModel(store: store, catalog: SystemDeviceCatalog())

        store.mutate {
            $0.audio.capturesSystemAudio = true
            $0.audio.capturesMicrophone = false
        }
        XCTAssertTrue(model.settings.audio.capturesSystemAudio)
        XCTAssertFalse(model.settings.audio.capturesMicrophone)

        model.settings.cursor.mode = .enhanced
        XCTAssertEqual(store.settings.cursor.mode, .enhanced)
        XCTAssertTrue(store.settings.audio.capturesSystemAudio)
        XCTAssertFalse(store.settings.audio.capturesMicrophone)
    }

    func testHistoryViewHostsWithoutCrashing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("framerec-history-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let model = HistoryModel(root: directory) { _ in nil }
        let view = HistoryView(model: model, onExportGIF: { _ in })
        let controller = NSHostingController(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 520),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentViewController = controller
        window.layoutIfNeeded()
        XCTAssertGreaterThan(controller.view.fittingSize.width, 0)
    }
}
