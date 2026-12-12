import SwiftUI

/// The visual language, in one file.
///
/// The app is a tool that lives in the menu bar, so the palette stays quiet:
/// one accent, three greys, and a single red reserved exclusively for "recording
/// right now". Nothing else is allowed to be red, which is what makes the red
/// read instantly.
public enum Theme {
    public static let accent = Color(red: 1.0, green: 0.42, blue: 0.24)
    public static let recording = Color(red: 1.0, green: 0.27, blue: 0.23)

    public static let surface = Color(nsColor: .windowBackgroundColor)
    public static let elevated = Color(nsColor: .controlBackgroundColor)
    public static let separator = Color(nsColor: .separatorColor)
    public static let primaryText = Color(nsColor: .labelColor)
    public static let secondaryText = Color(nsColor: .secondaryLabelColor)
    public static let tertiaryText = Color(nsColor: .tertiaryLabelColor)

    public enum Spacing {
        public static let xs: CGFloat = 4
        public static let s: CGFloat = 8
        public static let m: CGFloat = 14
        public static let l: CGFloat = 20
        public static let xl: CGFloat = 28
    }

    public enum Radius {
        public static let small: CGFloat = 6
        public static let medium: CGFloat = 10
        public static let large: CGFloat = 14
    }

    public enum Typography {
        public static let title = Font.system(size: 17, weight: .semibold)
        public static let section = Font.system(size: 12, weight: .semibold)
        public static let body = Font.system(size: 13)
        public static let caption = Font.system(size: 11)
        public static let mono = Font.system(size: 12, design: .monospaced)
    }
}

/// A grouped settings section with a title above a card, matching the rhythm of
/// the rest of macOS while staying legible at a glance.
public struct SettingsSection<Content: View>: View {
    private let title: String
    private let subtitle: String?
    private let content: Content

    public init(_ title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Theme.Spacing.s) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title))
                    .font(Theme.Typography.section)
                    .tracking(0.6)
                    .textCase(.uppercase)
                    .foregroundStyle(Theme.secondaryText)
                if let subtitle {
                    Text(LocalizedStringKey(subtitle))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.tertiaryText)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                content
            }
            .padding(Theme.Spacing.m)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                    .fill(Theme.elevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.medium, style: .continuous)
                    .strokeBorder(Theme.separator.opacity(0.6), lineWidth: 1)
            )
        }
    }
}

/// A row inside a settings card: label on the left, control on the right.
public struct SettingRow<Control: View>: View {
    private let title: String
    private let help: String?
    private let control: Control

    public init(_ title: String, help: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.help = help
        self.control = control()
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.Spacing.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(title))
                    .font(Theme.Typography.body)
                    .foregroundStyle(Theme.primaryText)
                if let help {
                    Text(LocalizedStringKey(help))
                        .font(Theme.Typography.caption)
                        .foregroundStyle(Theme.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Theme.Spacing.m)
            control
        }
        .padding(.vertical, 6)
    }
}

public struct RowDivider: View {
    public init() {}
    public var body: some View {
        Rectangle()
            .fill(Theme.separator.opacity(0.5))
            .frame(height: 1)
            .padding(.leading, 0)
    }
}

public struct PrimaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                    .fill(Theme.accent.opacity(configuration.isPressed ? 0.75 : 1))
            )
            .foregroundStyle(.white)
    }
}

public struct SecondaryButtonStyle: ButtonStyle {
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                    .fill(Theme.elevated.opacity(configuration.isPressed ? 0.6 : 1))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Radius.small, style: .continuous)
                    .strokeBorder(Theme.separator, lineWidth: 1)
            )
            .foregroundStyle(Theme.primaryText)
    }
}

/// A small pill used for status ("Recording", "Paused", "Recovered").
public struct StatusPill: View {
    private let text: String
    private let color: Color
    private let showsDot: Bool

    public init(_ text: String, color: Color, showsDot: Bool = false) {
        self.text = text
        self.color = color
        self.showsDot = showsDot
    }

    public var body: some View {
        HStack(spacing: 5) {
            if showsDot {
                Circle().fill(color).frame(width: 6, height: 6)
            }
            Text(LocalizedStringKey(text))
                .font(.system(size: 10, weight: .medium))
                .textCase(.uppercase)
                .tracking(0.5)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Capsule().fill(color.opacity(0.14)))
        .foregroundStyle(color)
    }
}
