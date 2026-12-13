import Foundation

/// The live state of one audio track during a take.
///
/// The important distinction is between *intent* and *evidence*: `isEnabled`
/// says what the user asked for, while `framesWritten` and `framesDropped` say
/// what the pipeline actually did. A recording is not allowed to claim that a
/// track is off while samples from that track reached the writer.
public struct AudioTrackCaptureState: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var framesWritten: UInt64
    public var framesDropped: UInt64
    /// Recording-relative time when the track was most recently enabled or
    /// disabled. nil means it has not changed since the take started.
    public var changedAt: FrameTimestamp?

    public init(
        isEnabled: Bool,
        framesWritten: UInt64 = 0,
        framesDropped: UInt64 = 0,
        changedAt: FrameTimestamp? = nil
    ) {
        self.isEnabled = isEnabled
        self.framesWritten = framesWritten
        self.framesDropped = framesDropped
        self.changedAt = changedAt
    }
}

/// One user action on an audio track. Kept in the manifest so a support report
/// can answer "when did you actually turn it off?" without guessing from the
/// finished file.
public struct AudioTrackEvent: Codable, Sendable, Equatable {
    public var track: AudioTrackKind
    public var isEnabled: Bool
    /// Recording-relative time of the toggle.
    public var at: FrameTimestamp

    public init(track: AudioTrackKind, isEnabled: Bool, at: FrameTimestamp) {
        self.track = track
        self.isEnabled = isEnabled
        self.at = at
    }
}

/// The complete, serialisable audio story of a take.
public struct AudioRouteRecord: Codable, Sendable, Equatable {
    public var system: AudioTrackCaptureState
    public var microphone: AudioTrackCaptureState
    public var events: [AudioTrackEvent]

    public init(
        system: AudioTrackCaptureState,
        microphone: AudioTrackCaptureState,
        events: [AudioTrackEvent] = []
    ) {
        self.system = system
        self.microphone = microphone
        self.events = events
    }

    public func state(for track: AudioTrackKind) -> AudioTrackCaptureState {
        switch track {
        case .system: return system
        case .microphone: return microphone
        }
    }

    public mutating func setState(_ state: AudioTrackCaptureState, for track: AudioTrackKind) {
        switch track {
        case .system: system = state
        case .microphone: microphone = state
        }
    }

    /// True only when the track was disabled for the whole take. A track that
    /// was on earlier and muted later legitimately contains audio.
    public func neverEnabled(_ track: AudioTrackKind) -> Bool {
        state(for: track).framesWritten == 0
    }
}
