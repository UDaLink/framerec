import Foundation

/// AppKit string lookup.
///
/// SwiftUI localises `Text("literal")` automatically through `LocalizedStringKey`.
/// AppKit has no such mechanism, so every menu title, HUD label and alert that is
/// built in code goes through this helper. The key is the English string itself,
/// which keeps the String Catalog readable and means a missing translation falls
/// back to English rather than showing a key.
func L(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}
