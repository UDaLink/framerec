import Foundation
import AppKit
import AVFoundation
import ApplicationServices
import FrameRecCore

/// macOS implementation of the permission checks.
///
/// Two subtleties worth knowing: screen recording has no "denied" state that can
/// be read back before first launch — Apple only exposes "granted or not" — and
/// changing the binary invalidates the grant, which is why `CGPreflightScreenCaptureAccess`
/// is re-checked on every launch rather than cached.
public final class SystemPermissionService: PermissionService {
    public init() {}

    public func status(of kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .screenRecording:
            return CGPreflightScreenCaptureAccess() ? .granted : .notDetermined
        case .microphone:
            return Self.map(AVCaptureDevice.authorizationStatus(for: .audio))
        case .camera:
            return Self.map(AVCaptureDevice.authorizationStatus(for: .video))
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .notDetermined
        }
    }

    public func request(_ kind: PermissionKind) async -> PermissionStatus {
        switch kind {
        case .screenRecording:
            return CGRequestScreenCaptureAccess() ? .granted : .denied
        case .microphone:
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            return granted ? .granted : .denied
        case .camera:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            return granted ? .granted : .denied
        case .accessibility:
            let prompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            let trusted = AXIsProcessTrustedWithOptions([prompt: true] as CFDictionary)
            return trusted ? .granted : .denied
        }
    }

    public func openSystemSettings(for kind: PermissionKind) {
        let url: String
        switch kind {
        case .screenRecording:
            url = "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        case .microphone:
            url = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
        case .camera:
            url = "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera"
        case .accessibility:
            url = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        }
        if let destination = URL(string: url) {
            NSWorkspace.shared.open(destination)
        }
    }

    public func requiresRestartToApplyScreenRecording() -> Bool {
        // ScreenCaptureKit reports an empty display list when the grant was just
        // revoked; the UI turns that into a restart prompt rather than a black
        // recording.
        false
    }

    private static func map(_ status: AVAuthorizationStatus) -> PermissionStatus {
        switch status {
        case .authorized: return .granted
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .notDetermined
        }
    }
}
