import Foundation
import Observation
import FrameRecCore
import FrameRecEngine
import FrameRecSystem

/// The single place the settings window gets its data from.
///
/// It owns no recording logic. It reads and writes `AppSettings`, lists the
/// devices the system actually has, and reports how much disk the library uses —
/// three things a settings window should never be clever about.
@Observable
public final class SettingsModel {
    public var settings: AppSettings {
        didSet {
            guard !isLoading else { return }
            store.mutate { $0 = settings }
            objectWillChangeSend()
        }
    }

    public private(set) var microphones: [AudioDevice] = []
    public private(set) var cameras: [VideoDevice] = []
    public private(set) var recordingCount: Int = 0
    public private(set) var recordingBytes: Int64 = 0

    private let store: SettingsStore
    private let catalog: DeviceCatalog
    private let library: RecordingLibrary
    private var isLoading = true
    private var settingsObserver: NSObjectProtocol?

    public init(
        store: SettingsStore,
        catalog: DeviceCatalog = SystemDeviceCatalog(),
        library: RecordingLibrary = RecordingLibrary()
    ) {
        self.store = store
        self.catalog = catalog
        self.library = library
        self.settings = store.settings
        self.isLoading = false
        self.settingsObserver = NotificationCenter.default.addObserver(
            forName: SettingsStore.didChangeNotification,
            object: store,
            queue: .main
        ) { [weak self] _ in
            guard let self, !self.isLoading else { return }
            self.isLoading = true
            self.settings = store.settings
            self.isLoading = false
        }
        refreshDevices()
        refreshLibraryStats()
    }

    deinit {
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
    }

    public func refreshDevices() {
        microphones = catalog.microphones()
        cameras = catalog.cameras()
        if settings.preferredMicrophoneUID == nil {
            settings.preferredMicrophoneUID = microphones.first(where: \.isDefault)?.id ?? microphones.first?.id
        }
        if settings.preferredCameraUID == nil {
            settings.preferredCameraUID = cameras.first?.id
        }
    }

    public func refreshLibraryStats() {
        let directory = settings.recordingsDirectory
        let artifacts = library.artifacts(in: directory)
        recordingCount = artifacts.count
        recordingBytes = artifacts.reduce(0) { $0 + $1.byteSize }
    }

    public func apply(preset: RecordingPreset) {
        var configuration = RecordingConfiguration(source: .display(DisplayIdentifier(rawValue: 1)))
        preset.apply(to: &configuration)
        settings.preset = preset
        settings.video = configuration.video
        settings.cursor = configuration.cursor
        settings.audio.capturesMicrophone = configuration.audio.capturesMicrophone
    }

    private func objectWillChangeSend() {
        // `@Observable` tracks the stored property itself; nothing extra needed.
    }
}

/// A tiny helper so `ByteCountFormatter` is not sprinkled through the views.
public enum ByteFormatting {
    public static func string(_ bytes: Int64) -> String {
        // ByteCountFormatter renders zero as "Zero KB", which reads like a typo
        // in a settings row that says "0 recordings, Zero KB".
        guard bytes > 0 else { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    public static func bitrate(_ bitsPerSecond: Double) -> String {
        guard bitsPerSecond > 0 else { return "—" }
        let mbps = bitsPerSecond / 1_000_000
        return String(format: "%.1f Mbps", mbps)
    }
}
