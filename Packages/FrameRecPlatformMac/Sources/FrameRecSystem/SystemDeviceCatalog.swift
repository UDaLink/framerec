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
        let session = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return session.devices.map { VideoDevice(id: $0.uniqueID, name: $0.localizedName) }
    }
}
