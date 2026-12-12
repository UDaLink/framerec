import Foundation

/// A tiny append-only log, written to `~/Library/Logs/FrameRec/framerec.log`.
///
/// Console output is invisible for a GUI app launched from Finder, and unified
/// logging is a haystack. When a recording or an export goes wrong, the user can
/// attach this one file to a bug report.
public enum FrameRecLog {
    public static let directory: URL = {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        return base.appendingPathComponent("Logs/FrameRec", isDirectory: true)
    }()

    public static var fileURL: URL { directory.appendingPathComponent("framerec.log") }

    private static let lock = NSLock()
    private static let stamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    public static func write(_ message: String) {
        lock.lock()
        defer { lock.unlock() }
        let line = "[\(stamp.string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: fileURL) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL)
        }
    }
}
