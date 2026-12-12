import Foundation
import AppKit
import AVFoundation
import ApplicationServices
import ScreenCaptureKit
import os
import FrameRecCore

/// macOS implementation of the permission checks.
///
/// Two subtleties worth knowing: screen recording has no "denied" state that can
/// be read back before first launch — Apple only exposes "granted or not" — and
/// changing the binary invalidates the grant, which is why `CGPreflightScreenCaptureAccess`
/// is re-checked on every launch rather than cached.
public final class SystemPermissionService: PermissionService {
    private struct State {
        var promptShown = false
        /// Set once ScreenCaptureKit has confirmed a real capture session is
        /// allowed. Needed because `CGPreflightScreenCaptureAccess` still reports
        /// false on macOS 27 for apps that were switched on in System Settings.
        var verified = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Set when ScreenCaptureKit answered with "user declined" — on macOS that
    /// error means the consent dialog is (or was just) on screen, so the caller
    /// must not open a second dialog of its own.
    public var screenRecordingPromptIsShowing: Bool {
        state.withLock { $0.promptShown }
    }

    private func setPromptShown(_ value: Bool) {
        state.withLock { $0.promptShown = value }
    }

    public func status(of kind: PermissionKind) -> PermissionStatus {
        switch kind {
        case .screenRecording:
            if CGPreflightScreenCaptureAccess() { return .granted }
            return state.withLock { $0.verified } ? .granted : .notDetermined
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
            setPromptShown(false)
            if CGPreflightScreenCaptureAccess() { return .granted }
            if await verifyScreenRecordingAccess() { return .granted }
            // Registers the bundle with TCC and, on a fresh identity, raises the
            // system prompt. Harmless when the grant already exists.
            if CGRequestScreenCaptureAccess() { return .granted }
            // CoreGraphics alone cannot do it any more: when TCC has no record of
            // this bundle (first install, or after `tccutil reset`) the call above
            // just returns false and the app never shows up in the settings list.
            // ScreenCaptureKit is the component that owns the modern consent UI,
            // so touch it once and let the system record the request.
            let raisedPrompt = await Self.registerWithScreenCaptureKit()
            setPromptShown(raisedPrompt)
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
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

    @discardableResult
    public func verifyScreenRecordingAccess() async -> Bool {
        guard await Self.screenCaptureKitUsable() else { return false }
        state.withLock { $0.verified = true }
        return true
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

    /// Touches ScreenCaptureKit so macOS re-registers this bundle in
    /// System Settings → Privacy & Security → Screen & System Audio Recording.
    ///
    /// The call is expected to fail while consent is missing; the side effect we
    /// need is the TCC request it leaves behind, which is what makes the app
    /// appear in the settings list with a switch the user can flip.
    /// A successful shareable-content fetch is the strongest proof that capture
    /// will work, and it shows no UI.
    private static func screenCaptureKitUsable() async -> Bool {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return true
        } catch {
            NSLog("[FrameRec] ScreenCaptureKit probe failed: %@", String(describing: error))
            return false
        }
    }

    private static func registerWithScreenCaptureKit() async -> Bool {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            return false
        } catch {
            NSLog("[FrameRec] ScreenCaptureKit registration call failed: %@", String(describing: error))
            // -3801 is SCStreamError.userDeclined: consent is missing and the
            // system has just put its own dialog in front of the user.
            return (error as NSError).code == -3801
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
