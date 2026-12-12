import Foundation

/// Identifiers that must never drift: the bundle id is the key macOS stores the
/// screen-recording grant under, and the project URLs end up in the About box.
enum AppInfo {
    static let bundleIdentifier = "io.github.udalink.FrameRec"
    static let displayName = "FrameRec"
    static let repositoryURL = URL(string: "https://github.com/udalink/framerec")!

    static var version: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0"
        return "\(short) (\(build))"
    }
}
