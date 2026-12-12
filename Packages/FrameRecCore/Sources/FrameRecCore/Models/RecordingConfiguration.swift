import Foundation

/// The complete description of one recording. Everything the engine does is a
/// function of this value, which is what makes the engine testable without a
/// screen, a microphone or a file system.
public struct RecordingConfiguration: Hashable, Sendable, Codable {
    public var video: VideoSettings
    public var audio: AudioSettings
    public var cursor: CursorSettings
    public var camera: CameraSettings
    public var output: OutputSettings
    /// 0 disables the countdown.
    public var countdownSeconds: Int
    public var source: CaptureSource

    public init(
        source: CaptureSource,
        video: VideoSettings = .default,
        audio: AudioSettings = .default,
        cursor: CursorSettings = .default,
        camera: CameraSettings = .default,
        output: OutputSettings = .default,
        countdownSeconds: Int = 3
    ) {
        self.source = source
        self.video = video
        self.audio = audio
        self.cursor = cursor
        self.camera = camera
        self.output = output
        self.countdownSeconds = countdownSeconds
    }

    public func validate() throws {
        if video.frameRate.value > 240 {
            throw FrameRecError.invalidConfiguration("Unsupported frame rate \(video.frameRate)")
        }
        if !(0...10).contains(countdownSeconds) {
            throw FrameRecError.invalidConfiguration("Countdown must be between 0 and 10 seconds")
        }
        if output.fileStem?.isEmpty == true {
            throw FrameRecError.invalidConfiguration("File name must not be empty")
        }
        if case .region(let selection) = source, selection.rect.isEmpty {
            throw FrameRecError.invalidConfiguration("Selected region is empty")
        }
        if audio.capturesMicrophone == false && audio.voiceProcessingEnabled {
            // Not an error, but recording this state is meaningless. Normalise
            // it so the manifest never lies about what the pipeline did.
            var normalised = self
            normalised.audio.voiceProcessingEnabled = false
            _ = normalised
        }
        if audio.sampleRate < 8_000 || audio.sampleRate > 192_000 {
            throw FrameRecError.invalidConfiguration("Unsupported audio sample rate \(audio.sampleRate)")
        }
    }

    /// The configuration with meaningless flags switched off. Called once at
    /// the start of a session so downstream layers can trust it.
    public func normalised() -> RecordingConfiguration {
        var copy = self
        if !copy.audio.capturesMicrophone {
            copy.audio.voiceProcessingEnabled = false
        }
        if copy.audio.capturesSystemAudio == false && copy.audio.capturesMicrophone == false {
            copy.audio.systemAudioGain = 1
            copy.audio.microphoneGain = 1
        }
        if copy.video.burnsCursorIntoPixels {
            copy.cursor.recordsCursorTrack = false
        }
        return copy
    }
}

/// Convenience presets surfaced in the UI. Keeping them in Core means the
/// tests cover exactly the values the app ships.
public enum RecordingPreset: String, Sendable, Codable, CaseIterable, Identifiable {
    case documentation
    case demo
    case raw

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .documentation: return "Documentation"
        case .demo: return "Product demo"
        case .raw: return "Raw capture"
        }
    }

    public func apply(to configuration: inout RecordingConfiguration) {
        switch self {
        case .documentation:
            configuration.video.codec = .h264
            configuration.video.frameRate = .fps30
            configuration.video.bitratePreset = .light
            configuration.cursor.recordsCursorTrack = true
            configuration.cursor.highlightsClicks = false
            configuration.audio.capturesMicrophone = false
        case .demo:
            configuration.video.codec = .h264
            configuration.video.frameRate = .fps60
            configuration.video.bitratePreset = .standard
            configuration.cursor.recordsCursorTrack = true
            configuration.cursor.highlightsClicks = true
            configuration.audio.capturesMicrophone = true
        case .raw:
            configuration.video.codec = .hevc
            configuration.video.frameRate = .fps60
            configuration.video.bitratePreset = .high
            configuration.cursor.recordsCursorTrack = true
            configuration.output.autoComposesCursorTrack = false
            configuration.audio.capturesMicrophone = true
            configuration.audio.voiceProcessingEnabled = false
        }
    }
}
