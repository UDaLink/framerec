import Foundation
import FrameRecCore

/// Everything the app remembers between launches.
///
/// This is deliberately a plain value type with an explicit schema version: a
/// settings file that silently changes shape is how apps lose their users'
/// configuration during an update.
public struct AppSettings: Codable, Sendable, Equatable {
    public static let currentSchema = 2

    public var schema: Int
    public var preset: RecordingPreset
    public var video: VideoSettings
    public var audio: AudioSettings
    public var cursor: CursorSettings
    public var camera: CameraSettings
    public var output: OutputSettings
    public var countdownSeconds: Int
    public var recordingsDirectory: URL
    public var showsHUD: Bool
    public var playsFeedbackSounds: Bool
    public var hasCompletedOnboarding: Bool
    public var preferredMicrophoneUID: String?
    public var preferredCameraUID: String?
    public var launchAtLogin: Bool

    public init(
        schema: Int = AppSettings.currentSchema,
        preset: RecordingPreset = .demo,
        video: VideoSettings = .default,
        audio: AudioSettings = .default,
        cursor: CursorSettings = .default,
        camera: CameraSettings = .default,
        output: OutputSettings = .default,
        countdownSeconds: Int = 3,
        recordingsDirectory: URL = AppPaths.defaultRecordingsDirectory,
        showsHUD: Bool = false,
        playsFeedbackSounds: Bool = true,
        hasCompletedOnboarding: Bool = false,
        preferredMicrophoneUID: String? = nil,
        preferredCameraUID: String? = nil,
        launchAtLogin: Bool = false
    ) {
        self.schema = schema
        self.preset = preset
        self.video = video
        self.audio = audio
        self.cursor = cursor
        self.camera = camera
        self.output = output
        self.countdownSeconds = countdownSeconds
        self.recordingsDirectory = recordingsDirectory
        self.showsHUD = showsHUD
        self.playsFeedbackSounds = playsFeedbackSounds
        self.hasCompletedOnboarding = hasCompletedOnboarding
        self.preferredMicrophoneUID = preferredMicrophoneUID
        self.preferredCameraUID = preferredCameraUID
        self.launchAtLogin = launchAtLogin
    }

    /// Camera settings with the device picker folded in. The picker lives in
    /// `preferredCameraUID` for historical reasons; every consumer should see
    /// one resolved value.
    public var effectiveCameraSettings: CameraSettings {
        var camera = self.camera
        camera.deviceUID = preferredCameraUID
        return camera
    }

    /// Builds the recording configuration for a given source from these
    /// settings. One place, so the menu bar, the region overlay and the settings
    /// window can never disagree about what will be recorded.
    public func recordingConfiguration(for source: CaptureSource) -> RecordingConfiguration {
        var audio = self.audio
        audio.microphoneDeviceUID = preferredMicrophoneUID
        let camera = self.effectiveCameraSettings
        return RecordingConfiguration(
            source: source,
            video: video,
            audio: audio,
            cursor: cursor,
            camera: camera,
            output: output,
            countdownSeconds: countdownSeconds
        )
    }
}

/// Loads and saves `AppSettings`, and fails soft: a corrupt file is replaced by
/// defaults rather than blocking launch.
public final class SettingsStore {
    /// Posted after every accepted mutation, including changes made from the
    /// menu bar while the settings window is open. The settings window listens
    /// so an unrelated edit cannot write a stale copy back over the change.
    public static let didChangeNotification = Notification.Name(
        "io.github.udalink.FrameRec.SettingsStoreDidChange"
    )

    public private(set) var settings: AppSettings
    public var onChange: ((AppSettings) -> Void)?

    private let url: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(url: URL = AppPaths.settingsURL, loadImmediately: Bool = true) {
        self.url = url
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601

        if loadImmediately, let data = try? Data(contentsOf: url),
           let decoded = try? decoder.decode(AppSettings.self, from: data),
           decoded.schema > 0, decoded.schema <= AppSettings.currentSchema {
            if decoded.schema < AppSettings.currentSchema {
                var migrated = decoded
                migrated.schema = AppSettings.currentSchema
                self.settings = migrated
                save()
            } else {
                self.settings = decoded
            }
        } else {
            self.settings = AppSettings()
        }
    }

    public func mutate(_ block: (inout AppSettings) -> Void) {
        var copy = settings
        block(&copy)
        guard copy != settings else { return }
        settings = copy
        save()
        onChange?(settings)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func reset() {
        settings = AppSettings()
        save()
        onChange?(settings)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: self)
    }

    public func save() {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try encoder.encode(settings)
            try data.write(to: url, options: .atomic)
        } catch {
            NSLog("[FrameRec] Could not save settings: \(error.localizedDescription)")
        }
    }
}

/// A tiny rotating log so a support report can be produced without a debugger.
public final class DiagnosticsLog {
    public static let shared = DiagnosticsLog()

    private let queue = DispatchQueue(label: "app.framerec.log")
    private let url: URL?
    private var handle: FileHandle?

    private init() {
        let directory = AppPaths.logsDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appendingPathComponent("framerec.log")
        rotateIfNeeded()
    }

    public func log(_ message: String, file: String = #fileID, line: Int = #line) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        let entry = "[\(stamp)] \(file):\(line) \(message)\n"
        NSLog("[FrameRec] %@", message)
        queue.async { [url] in
            guard let url else { return }
            guard let data = entry.data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url)
            }
        }
    }

    public var logFileURL: URL? { url }

    private func rotateIfNeeded() {
        guard let url,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber,
              size.intValue > 1_000_000 else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
