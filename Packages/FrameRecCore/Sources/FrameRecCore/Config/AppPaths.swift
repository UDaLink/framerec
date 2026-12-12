import Foundation

/// Default locations. Everything the app writes lives under one folder so that
/// "delete my recordings" is a single, obvious operation.
public enum AppPaths {
    public static var applicationSupport: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("FrameRec", isDirectory: true)
    }

    public static var defaultRecordingsDirectory: URL {
        let movies = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Movies")
        return movies.appendingPathComponent("FrameRec", isDirectory: true)
    }

    public static var logsDirectory: URL {
        applicationSupport.appendingPathComponent("Logs", isDirectory: true)
    }

    public static var settingsURL: URL {
        applicationSupport.appendingPathComponent("settings.json")
    }
}

public enum DiskSpace {
    /// Free bytes available for a new recording, or nil when the volume cannot
    /// report it (network volumes, some external disks).
    public static func availableBytes(at url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    public static func hasRoom(for bytes: Int64, at url: URL) -> Bool {
        guard let available = availableBytes(at: url) else { return true }
        return available >= bytes
    }
}
