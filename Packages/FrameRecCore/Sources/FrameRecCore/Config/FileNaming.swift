import Foundation

/// File naming lives in Core because the rules must be identical in the
/// recorder, the recovery scanner and the tests.
public enum FileNaming {
    /// Characters that are legal on APFS but hostile in shells, URLs and
    /// cross-platform sync tools.
    private static let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")

    public static func sanitize(_ raw: String) -> String {
        let cleaned = raw
            .components(separatedBy: forbidden)
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let collapsed = cleaned.replacingOccurrences(of: "  ", with: " ")
        if collapsed.isEmpty { return "Recording" }
        // Keep well below the 255-byte APFS limit; the suffix and extensions
        // still have to fit.
        return String(collapsed.prefix(80))
    }

    /// `2026-12-12 10-30-15 Display` — sorts chronologically, reads naturally,
    /// and contains no characters that need escaping.
    public static func stem(
        for date: Date,
        source: CaptureSourceDescription,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let stamp = String(
            format: "%04d-%02d-%02d %02d-%02d-%02d",
            parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0
        )
        let suffix: String
        switch source.kind {
        case .display: suffix = "Display"
        case .window:
            suffix = sanitize(source.applicationName ?? "Window")
        case .region: suffix = "Region"
        }
        return sanitize("\(stamp) \(suffix)")
    }

    /// The partially-written file. The `.partial` marker is what makes crash
    /// recovery unambiguous: anything still carrying it was never closed.
    public static func partialName(stem: String, codec: VideoCodec) -> String {
        "\(stem).partial.\(codec == .hevc ? "mp4" : "mp4")"
    }

    public static func rawVideoName(stem: String) -> String {
        "\(stem).mp4"
    }

    public static func composedVideoName(stem: String) -> String {
        "\(stem) (cursor).mp4"
    }

    public static func cursorTrackName(stem: String) -> String {
        "\(stem).\(CursorTrackCodec.fileExtension)"
    }

    public static func cameraName(stem: String) -> String {
        "\(stem).camera.mov"
    }

    public static func gifName(stem: String) -> String {
        "\(stem).gif"
    }

    public static let rawSubdirectory = "raw"
}
