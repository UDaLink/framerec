import Foundation
import ServiceManagement

/// Login item management. macOS 13 replaced the helper-bundle dance with
/// `SMAppService`, which is one call and one status check.
public enum LaunchAtLogin {
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    @discardableResult
    public static func setEnabled(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            NSLog("[FrameRec] Launch at login failed: %@", error.localizedDescription)
            return false
        }
    }
}
