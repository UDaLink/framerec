import Foundation
import AppKit
import AVFoundation
import FrameRecCore

/// Live microphone and camera enumeration.
public final class SystemDeviceCatalog: DeviceCatalog {
    public init() {}

    public func microphones() -> [AudioDevice] {
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone],
            mediaType: .audio,
            position: .unspecified
        )
        let defaultDevice = AVCaptureDevice.default(for: .audio)
        return session.devices.map {
            AudioDevice(
                id: $0.uniqueID,
                name: $0.localizedName,
                isDefault: $0.uniqueID == defaultDevice?.uniqueID
            )
        }
    }

    public func cameras() -> [VideoDevice] {
        let types: [AVCaptureDevice.DeviceType] = [
            .builtInWideAngleCamera,
            .external,
            .continuityCamera
        ]
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: types,
            mediaType: .video,
            position: .unspecified
        )
        // Right after launch (and while the camera daemon is still waking up)
        // DiscoverySession can briefly return nothing even though a camera is
        // present. Fall back to the default device so the menu never lies.
        var devices = session.devices
        if devices.isEmpty, let fallback = AVCaptureDevice.default(for: .video) {
            devices = [fallback]
        }
        return devices.map { VideoDevice(id: $0.uniqueID, name: $0.localizedName) }
    }
}
