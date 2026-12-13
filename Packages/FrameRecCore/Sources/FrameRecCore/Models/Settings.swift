import Foundation

// MARK: - Video

public enum VideoCodec: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Widest compatibility: plays in every browser, chat client and editor.
    case h264
    /// Roughly 30–40 % smaller at equal quality. Not universally playable.
    case hevc

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        }
    }
}

public enum BitratePreset: String, Sendable, Codable, CaseIterable, Identifiable {
    case light
    case standard
    case high

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "Light"
        case .standard: return "Standard"
        case .high: return "High"
        }
    }

    /// Bits per second per megapixel per frame per second. Tuned so that
    /// 1920×1080@60 lands on 8 / 16 / 32 Mbps.
    var bitsPerMegapixelPerSecond: Double {
        switch self {
        case .light: return 64_000
        case .standard: return 129_000
        case .high: return 258_000
        }
    }
}

public enum ResolutionPolicy: String, Sendable, Codable, CaseIterable, Identifiable {
    case native
    case upTo1440p
    case upTo1080p

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .native: return "Native"
        case .upTo1440p: return "Up to 1440p"
        case .upTo1080p: return "Up to 1080p"
        }
    }

    /// Caps the encoded height while preserving aspect ratio.
    public func constrain(_ size: PixelSize) -> PixelSize {
        let maxHeight: Int?
        switch self {
        case .native: maxHeight = nil
        case .upTo1440p: maxHeight = 1440
        case .upTo1080p: maxHeight = 1080
        }
        guard let maxHeight, size.height > maxHeight else { return size.evenized }
        let scale = Double(maxHeight) / Double(size.height)
        return PixelSize(
            width: max(2, Int((Double(size.width) * scale).rounded())),
            height: maxHeight
        ).evenized
    }
}

public struct VideoSettings: Hashable, Sendable, Codable {
    public var codec: VideoCodec
    public var frameRate: FrameRate
    public var bitratePreset: BitratePreset
    public var resolutionPolicy: ResolutionPolicy
    /// Keyframe interval in seconds. Two seconds keeps seeking usable while
    /// avoiding the file-size penalty of dense keyframes.
    public var keyFrameIntervalSeconds: Double

    public init(
        codec: VideoCodec = .h264,
        frameRate: FrameRate = .fps60,
        bitratePreset: BitratePreset = .standard,
        resolutionPolicy: ResolutionPolicy = .native,
        keyFrameIntervalSeconds: Double = 2
    ) {
        self.codec = codec
        self.frameRate = frameRate
        self.bitratePreset = bitratePreset
        self.resolutionPolicy = resolutionPolicy
        self.keyFrameIntervalSeconds = keyFrameIntervalSeconds
    }

    public static let `default` = VideoSettings()
}

// MARK: - Audio

public struct AudioSettings: Hashable, Sendable, Codable {
    public var capturesSystemAudio: Bool
    public var capturesMicrophone: Bool
    /// `AVAudioDevice` UID of the preferred microphone; nil means system default.
    public var microphoneDeviceUID: String?
    /// Voice processing gives echo cancellation, automatic gain and noise
    /// suppression, but colours musical material and forces mono. Opt-out.
    public var voiceProcessingEnabled: Bool
    public var systemAudioGain: Float
    public var microphoneGain: Float
    public var sampleRate: Int

    public init(
        capturesSystemAudio: Bool = true,
        capturesMicrophone: Bool = false,
        microphoneDeviceUID: String? = nil,
        // Off by default: macOS 27's voice-processing unit exposes a spatial
        // multichannel layout that faults after ~1 minute in this configuration.
        // The raw device is stable; the toggle stays for users who want AEC.
        voiceProcessingEnabled: Bool = false,
        systemAudioGain: Float = 1.0,
        microphoneGain: Float = 1.0,
        sampleRate: Int = 48_000
    ) {
        self.capturesSystemAudio = capturesSystemAudio
        self.capturesMicrophone = capturesMicrophone
        self.microphoneDeviceUID = microphoneDeviceUID
        self.voiceProcessingEnabled = voiceProcessingEnabled
        self.systemAudioGain = systemAudioGain
        self.microphoneGain = microphoneGain
        self.sampleRate = sampleRate
    }

    public static let `default` = AudioSettings()

    public var hasAnyAudio: Bool {
        capturesSystemAudio || capturesMicrophone
    }
}

/// The fixed set of audio tracks written into every recording. Keeping them
/// separate lets the post-production step rebalance them without a remix of
/// the whole file.
public enum AudioTrackKind: String, Sendable, Codable, CaseIterable {
    case system
    case microphone

    public var displayName: String {
        switch self {
        case .system: return "System audio"
        case .microphone: return "Microphone"
        }
    }
}

// MARK: - Cursor

/// How the pointer is treated.
///
/// `.native` is the default and has no post-processing: ScreenCaptureKit draws
/// the system pointer into the captured pixels. `.enhanced` keeps that native
/// pointer and adds a GPU-rendered click ring that exists only in the video.
public enum CursorMode: String, Sendable, Codable, CaseIterable, Identifiable {
    case native
    case enhanced

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .native: return "Native pointer"
        case .enhanced: return "Click highlights"
        }
    }
}

public struct CursorSettings: Hashable, Sendable, Codable {
    public var mode: CursorMode
    public var clickHighlightRadius: Double
    public var clickHighlightDuration: FrameTimestamp

    public init(
        mode: CursorMode = .native,
        clickHighlightRadius: Double = 34,
        clickHighlightDuration: FrameTimestamp = FrameTimestamp(milliseconds: 520)
    ) {
        self.mode = mode
        self.clickHighlightRadius = clickHighlightRadius
        self.clickHighlightDuration = clickHighlightDuration
    }

    public static let `default` = CursorSettings()

    private enum CodingKeys: String, CodingKey {
        case mode
        case clickHighlightRadius
        case clickHighlightDuration
        // Read-only compatibility with 0.2.x settings. They are deliberately
        // not encoded again.
        case highlightsClicks
        case recordsCursorTrack
        case cursorScale
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 0.2.x stored "should clicks be highlighted?" and a data-track flag.
        // The new default is the native pointer; older files migrate to native
        // so an update never silently turns on a video effect.
        self.mode = try container.decodeIfPresent(CursorMode.self, forKey: .mode) ?? .native
        self.clickHighlightRadius = try container.decodeIfPresent(Double.self, forKey: .clickHighlightRadius) ?? 34
        self.clickHighlightDuration = try container.decodeIfPresent(FrameTimestamp.self, forKey: .clickHighlightDuration)
            ?? FrameTimestamp(milliseconds: 520)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(mode, forKey: .mode)
        try container.encode(clickHighlightRadius, forKey: .clickHighlightRadius)
        try container.encode(clickHighlightDuration, forKey: .clickHighlightDuration)
    }
}

// MARK: - Output

public struct OutputSettings: Hashable, Sendable, Codable {
    /// nil means the default `~/Movies/FrameRec`.
    public var directory: URL?
    /// nil means a timestamp-based name.
    public var fileStem: String?

    public init(
        directory: URL? = nil,
        fileStem: String? = nil
    ) {
        self.directory = directory
        self.fileStem = fileStem
    }

    public static let `default` = OutputSettings()
}
