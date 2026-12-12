import Foundation

/// Every failure the recorder can surface to the user, with enough structure
/// that the UI can decide between "retry", "open settings" and "give up".
public enum FrameRecError: Error, Equatable, Sendable {
    case invalidConfiguration(String)
    case permissionDenied(PermissionKind)
    case noDisplaysAvailable
    case displayNotFound(DisplayIdentifier)
    case windowNotFound(WindowIdentifier)
    case captureFailed(String)
    case encoderFailed(String)
    case writerFailed(String)
    case diskFull(requiredBytes: Int64)
    case outputNotWritable(URL)
    case microphoneUnavailable(String)
    case cameraUnavailable(String)
    case compositionFailed(String)
    case recoveryFailed(String)
    case cancelled

    public var localizedDescription: String {
        switch self {
        case .invalidConfiguration(let reason):
            return "Invalid configuration: \(reason)"
        case .permissionDenied(let kind):
            return "\(kind.displayName) permission is required."
        case .noDisplaysAvailable:
            return "No display is available to record."
        case .displayNotFound(let id):
            return "The display \(id.rawValue) is no longer connected."
        case .windowNotFound(let id):
            return "The window \(id.rawValue) is no longer on screen."
        case .captureFailed(let reason):
            return "Capture failed: \(reason)"
        case .encoderFailed(let reason):
            return "Encoder failed: \(reason)"
        case .writerFailed(let reason):
            return "Could not write the recording: \(reason)"
        case .diskFull(let required):
            return "Not enough disk space, \(ByteCountFormatter.string(fromByteCount: required, countStyle: .file)) required."
        case .outputNotWritable(let url):
            return "Cannot write to \(url.path)."
        case .microphoneUnavailable(let reason):
            return "Microphone unavailable: \(reason)"
        case .cameraUnavailable(let reason):
            return "Camera unavailable: \(reason)"
        case .compositionFailed(let reason):
            return "Composition failed: \(reason)"
        case .recoveryFailed(let reason):
            return "Recovery failed: \(reason)"
        case .cancelled:
            return "Cancelled."
        }
    }

    /// One-line summary for tight UI: the menu bar header and the HUD.
    public var shortDescription: String {
        switch self {
        case .invalidConfiguration(let reason): return reason
        case .permissionDenied(let kind): return "\(kind.displayName) permission required"
        case .noDisplaysAvailable: return "No display available"
        case .displayNotFound: return "Display disconnected"
        case .windowNotFound: return "Window closed"
        case .diskFull: return "Not enough disk space"
        case .outputNotWritable: return "Output folder is not writable"
        case .microphoneUnavailable(let reason): return reason
        case .cameraUnavailable(let reason): return reason
        case .captureFailed(let reason): return reason
        case .encoderFailed(let reason): return reason
        case .writerFailed(let reason): return reason
        case .compositionFailed(let reason): return reason
        case .recoveryFailed(let reason): return reason
        case .cancelled: return "Cancelled"
        }
    }

    /// Failures the user can fix in System Settings, as opposed to failures
    /// that need a retry or a bug report.
    public var isPermissionIssue: Bool {
        if case .permissionDenied = self { return true }
        return false
    }
}

public enum PermissionKind: String, Sendable, Codable, CaseIterable, Identifiable {
    case screenRecording
    case microphone
    case camera
    case accessibility

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .screenRecording: return "Screen Recording"
        case .microphone: return "Microphone"
        case .camera: return "Camera"
        case .accessibility: return "Accessibility"
        }
    }

    public var rationale: String {
        switch self {
        case .screenRecording:
            return "FrameRec needs to see your screen to record it. macOS asks once; you can revoke it any time from System Settings."
        case .microphone:
            return "Needed only when you turn on microphone recording."
        case .camera:
            return "Needed only when you record a camera bubble."
        case .accessibility:
            return "Optional. Adds precise click highlights and global media keys; recording works without it."
        }
    }
}

public enum PermissionStatus: String, Sendable, Codable {
    case notDetermined
    case granted
    case denied
    case restricted

    public var isUsable: Bool { self == .granted }
}
