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
    /// When false the system pointer is excluded from the pixels and recorded
    /// as a data track instead (the default, see `CursorSettings`).
    public var burnsCursorIntoPixels: Bool

    public init(
        codec: VideoCodec = .h264,
        frameRate: FrameRate = .fps60,
        bitratePreset: BitratePreset = .standard,
        resolutionPolicy: ResolutionPolicy = .native,
        keyFrameIntervalSeconds: Double = 2,
        burnsCursorIntoPixels: Bool = false
    ) {
        self.codec = codec
        self.frameRate = frameRate
        self.bitratePreset = bitratePreset
        self.resolutionPolicy = resolutionPolicy
        self.keyFrameIntervalSeconds = keyFrameIntervalSeconds
        self.burnsCursorIntoPixels = burnsCursorIntoPixels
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

public enum ClickButton: String, Sendable, Codable {
    case left
    case right
    case other
}

public struct CursorSettings: Hashable, Sendable, Codable {
    /// Record pointer position and clicks as a sidecar track.
    public var recordsCursorTrack: Bool
    public var highlightsClicks: Bool
    /// Multiplier applied to the rendered pointer, 1.0 is life size.
    public var cursorScale: Double
    public var clickHighlightRadius: Double
    public var clickHighlightDuration: FrameTimestamp

    public init(
        recordsCursorTrack: Bool = true,
        highlightsClicks: Bool = true,
        cursorScale: Double = 1.15,
        clickHighlightRadius: Double = 34,
        clickHighlightDuration: FrameTimestamp = FrameTimestamp(milliseconds: 520)
    ) {
        self.recordsCursorTrack = recordsCursorTrack
        self.highlightsClicks = highlightsClicks
        self.cursorScale = cursorScale
        self.clickHighlightRadius = clickHighlightRadius
        self.clickHighlightDuration = clickHighlightDuration
    }

    public static let `default` = CursorSettings()
}

// MARK: - Camera

public struct CameraSettings: Hashable, Sendable, Codable {
    public var enabled: Bool
    public var deviceUID: String?
    /// Fraction of the shorter edge used for the picture-in-picture bubble.
    public var sizeRatio: Double
    public var marginRatio: Double
    /// Corner radius as a fraction of the bubble's shorter edge.
    public var cornerRadiusRatio: Double

    public init(
        enabled: Bool = false,
        deviceUID: String? = nil,
        sizeRatio: Double = 0.18,
        marginRatio: Double = 0.03,
        cornerRadiusRatio: Double = 0.5
    ) {
        self.enabled = enabled
        self.deviceUID = deviceUID
        self.sizeRatio = sizeRatio
        self.marginRatio = marginRatio
        self.cornerRadiusRatio = cornerRadiusRatio
    }

    public static let `default` = CameraSettings()
}

// MARK: - Output

public struct OutputSettings: Hashable, Sendable, Codable {
    /// nil means the default `~/Movies/FrameRec`.
    public var directory: URL?
    /// nil means a timestamp-based name.
    public var fileStem: String?
    /// After stopping, compose the cursor track into a share-ready file.
    public var autoComposesCursorTrack: Bool
    /// Keep the cursor-free original next to the composed result.
    public var keepsRawCopy: Bool

    public init(
        directory: URL? = nil,
        fileStem: String? = nil,
        autoComposesCursorTrack: Bool = true,
        keepsRawCopy: Bool = true
    ) {
        self.directory = directory
        self.fileStem = fileStem
        self.autoComposesCursorTrack = autoComposesCursorTrack
        self.keepsRawCopy = keepsRawCopy
    }

    public static let `default` = OutputSettings()
}
