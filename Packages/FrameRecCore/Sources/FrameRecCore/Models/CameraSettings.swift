import Foundation

// MARK: - Camera layout vocabulary

/// How the live camera window sits on screen while recording.
///
/// The camera is a real window captured by ScreenCaptureKit, not a post-process
/// composition. These values therefore describe window geometry, not a render
/// graph.
public enum CameraLayoutMode: String, Sendable, Codable, CaseIterable, Identifiable {
    /// Fills the recorded area. On a display recording this covers the menu bar
    /// and the Dock; on a region recording it fills the selected region.
    case fullScreen
    /// A 1:1 circle anchored to the bottom-right corner by default.
    case circle
    /// A rectangular window with a fixed or free aspect ratio.
    case rectangle

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fullScreen: return "Full screen"
        case .circle: return "Circle"
        case .rectangle: return "Rectangle"
        }
    }
}

public enum CameraSizePreset: String, Sendable, Codable, CaseIterable, Identifiable {
    case small
    case medium
    case large
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        case .custom: return "Custom…"
        }
    }

    /// Circle diameter as a fraction of the screen height.
    public var circleRatio: Double? {
        switch self {
        case .small: return 0.12
        case .medium: return 0.18
        case .large: return 0.25
        case .custom: return nil
        }
    }

    /// Rectangle width as a fraction of the screen width.
    public var rectangleRatio: Double? {
        switch self {
        case .small: return 0.25
        case .medium: return 0.35
        case .large: return 0.45
        case .custom: return nil
        }
    }
}

public enum CameraAspectRatio: String, Sendable, Codable, CaseIterable, Identifiable {
    case ratio16x9
    case ratio4x3
    case ratio1x1
    case ratio9x16
    case ratio3x4
    case free

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ratio16x9: return "16:9"
        case .ratio4x3: return "4:3"
        case .ratio1x1: return "1:1"
        case .ratio9x16: return "9:16"
        case .ratio3x4: return "3:4"
        case .free: return "Free"
        }
    }

    /// Width divided by height. `nil` means dragging decides both axes.
    public var value: Double? {
        switch self {
        case .ratio16x9: return 16.0 / 9.0
        case .ratio4x3: return 4.0 / 3.0
        case .ratio1x1: return 1
        case .ratio9x16: return 9.0 / 16.0
        case .ratio3x4: return 3.0 / 4.0
        case .free: return nil
        }
    }
}

public enum CameraQuality: String, Sendable, Codable, CaseIterable, Identifiable {
    case p720
    case p1080
    case deviceMaximum

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .p720: return "720p"
        case .p1080: return "1080p"
        case .deviceMaximum: return "Device maximum"
        }
    }
}

/// A single change requested from the camera menu. Keeping it as a value type
/// means the menu never has to know how settings are persisted or how a live
/// window is resized.
public enum CameraLayoutChange: Sendable, Equatable {
    case layout(CameraLayoutMode)
    case size(CameraSizePreset)
    case customSize(Double)
    case aspect(CameraAspectRatio)
}

// MARK: - Settings

public struct CameraSettings: Hashable, Sendable, Codable {
    /// Open the camera automatically when a normal recording starts. Off by
    /// default: a screen recording should not surprise anyone with a face.
    public var autoOpenDuringRecording: Bool
    /// `AVCaptureDevice.uniqueID`; nil means the system default camera.
    public var deviceUID: String?
    /// The layout used the first time the camera opens.
    public var defaultLayout: CameraLayoutMode
    /// Circle diameter as a fraction of the screen height.
    public var circleDiameterRatio: Double
    /// Rectangle width as a fraction of the screen width.
    public var rectangleWidthRatio: Double
    public var rectangleAspect: CameraAspectRatio
    /// Mirror the preview like a mirror, which is what people expect from a
    /// selfie camera. The captured window shows the mirrored preview, so the
    /// recording matches what the user arranged.
    public var mirrorsPreview: Bool
    public var showsBorder: Bool
    public var showsShadow: Bool
    public var quality: CameraQuality

    public init(
        autoOpenDuringRecording: Bool = false,
        deviceUID: String? = nil,
        defaultLayout: CameraLayoutMode = .circle,
        circleDiameterRatio: Double = 0.18,
        rectangleWidthRatio: Double = 0.35,
        rectangleAspect: CameraAspectRatio = .ratio16x9,
        mirrorsPreview: Bool = true,
        showsBorder: Bool = true,
        showsShadow: Bool = true,
        quality: CameraQuality = .p1080
    ) {
        self.autoOpenDuringRecording = autoOpenDuringRecording
        self.deviceUID = deviceUID
        self.defaultLayout = defaultLayout
        self.circleDiameterRatio = circleDiameterRatio
        self.rectangleWidthRatio = rectangleWidthRatio
        self.rectangleAspect = rectangleAspect
        self.mirrorsPreview = mirrorsPreview
        self.showsBorder = showsBorder
        self.showsShadow = showsShadow
        self.quality = quality
    }

    public static let `default` = CameraSettings()

    // MARK: Migration

    private enum CodingKeys: String, CodingKey {
        case autoOpenDuringRecording
        /// Pre-0.2 key. Decoded so an upgrade never wipes a user's config.
        case enabled
        case deviceUID
        case defaultLayout
        case circleDiameterRatio
        case rectangleWidthRatio
        case rectangleAspect
        case mirrorsPreview
        case showsBorder
        case showsShadow
        case quality
        /// Pre-0.2 keys. Kept only for migration.
        case sizeRatio
        case marginRatio
        case cornerRadiusRatio
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Pre-0.2 `enabled` meant "write a sidecar camera track", not "show a
        // live camera window". Carrying it over would make an ordinary screen
        // recording open a camera without the user asking, so the new switch
        // starts off and the old key is only decoded for compatibility.
        autoOpenDuringRecording = try container.decodeIfPresent(Bool.self, forKey: .autoOpenDuringRecording)
            ?? false
        deviceUID = try container.decodeIfPresent(String.self, forKey: .deviceUID)
        defaultLayout = try container.decodeIfPresent(CameraLayoutMode.self, forKey: .defaultLayout) ?? .circle
        let legacySize = try container.decodeIfPresent(Double.self, forKey: .sizeRatio)
        circleDiameterRatio = try container.decodeIfPresent(Double.self, forKey: .circleDiameterRatio)
            ?? legacySize
            ?? 0.18
        rectangleWidthRatio = try container.decodeIfPresent(Double.self, forKey: .rectangleWidthRatio) ?? 0.35
        rectangleAspect = try container.decodeIfPresent(CameraAspectRatio.self, forKey: .rectangleAspect) ?? .ratio16x9
        mirrorsPreview = try container.decodeIfPresent(Bool.self, forKey: .mirrorsPreview) ?? true
        showsBorder = try container.decodeIfPresent(Bool.self, forKey: .showsBorder) ?? true
        showsShadow = try container.decodeIfPresent(Bool.self, forKey: .showsShadow) ?? true
        quality = try container.decodeIfPresent(CameraQuality.self, forKey: .quality) ?? .p1080
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(autoOpenDuringRecording, forKey: .autoOpenDuringRecording)
        try container.encodeIfPresent(deviceUID, forKey: .deviceUID)
        try container.encode(defaultLayout, forKey: .defaultLayout)
        try container.encode(circleDiameterRatio, forKey: .circleDiameterRatio)
        try container.encode(rectangleWidthRatio, forKey: .rectangleWidthRatio)
        try container.encode(rectangleAspect, forKey: .rectangleAspect)
        try container.encode(mirrorsPreview, forKey: .mirrorsPreview)
        try container.encode(showsBorder, forKey: .showsBorder)
        try container.encode(showsShadow, forKey: .showsShadow)
        try container.encode(quality, forKey: .quality)
    }

    // MARK: Geometry helpers

    public func sizeRatio(for layout: CameraLayoutMode) -> Double? {
        switch layout {
        case .fullScreen: return nil
        case .circle: return circleDiameterRatio
        case .rectangle: return rectangleWidthRatio
        }
    }

    public func matches(_ preset: CameraSizePreset, layout: CameraLayoutMode) -> Bool {
        switch layout {
        case .fullScreen:
            return false
        case .circle:
            guard let ratio = preset.circleRatio else { return false }
            return abs(circleDiameterRatio - ratio) < 0.005
        case .rectangle:
            guard let ratio = preset.rectangleRatio else { return false }
            return abs(rectangleWidthRatio - ratio) < 0.005
        }
    }

    public mutating func apply(_ preset: CameraSizePreset, layout: CameraLayoutMode) {
        guard let ratio = layout == .circle ? preset.circleRatio : preset.rectangleRatio else { return }
        if layout == .circle {
            circleDiameterRatio = ratio
        } else if layout == .rectangle {
            rectangleWidthRatio = ratio
        }
    }

    public func contentAspect(for layout: CameraLayoutMode) -> Double? {
        switch layout {
        case .fullScreen: return nil
        case .circle: return 1
        case .rectangle: return rectangleAspect.value ?? 16.0 / 9.0
        }
    }
}

// MARK: - Window geometry

/// Pure geometry for the live camera window. Kept in Core so it can be tested
/// without a screen, and so a future Windows shell can position the same way.
public enum CameraGeometry {
    public static let minimumDiameter: Double = 64
    public static let minimumRectangleWidth: Double = 80
    public static let minimumRectangleHeight: Double = 60
    public static let defaultMargin: Double = 24

    /// Bottom-right placement inside `area`, clamped so the window always fits
    /// in the recorded pixels. `screenSize` is the full display size in points
    /// and supplies the ratio the presets were defined against.
    public static func frame(
        for settings: CameraSettings,
        layout: CameraLayoutMode,
        in area: PixelRect,
        screenSize: PixelSize,
        margin: Double = defaultMargin
    ) -> PixelRect {
        guard !area.isEmpty else { return .zero }
        let margin = max(0, margin)
        switch layout {
        case .fullScreen:
            return area

        case .circle:
            let available = max(
                1,
                min(Double(area.size.width), Double(area.size.height)) - margin * 2
            )
            let desired = Double(max(1, screenSize.height)) * settings.circleDiameterRatio
            let diameter = max(1, min(max(desired, minimumDiameter), available))
            let side = Int(diameter.rounded())
            return PixelRect(
                x: area.maxX - Double(side) - margin,
                y: area.origin.y + margin,
                width: side,
                height: side
            )

        case .rectangle:
            let aspect = settings.rectangleAspect.value ?? 16.0 / 9.0
            let maxWidth = max(1, Double(area.size.width) - margin * 2)
            let maxHeight = max(1, Double(area.size.height) - margin * 2)
            var width = max(
                minimumRectangleWidth,
                Double(max(1, screenSize.width)) * settings.rectangleWidthRatio
            )
            var height = width / aspect
            if height > maxHeight {
                height = maxHeight
                width = height * aspect
            }
            if width > maxWidth {
                width = maxWidth
                height = width / aspect
            }
            // Preserve the aspect ratio even after the area clamp. A tiny
            // region may end up below the normal minimum; fitting inside the
            // recorded pixels matters more than the preferred floor.
            if height > maxHeight {
                height = maxHeight
                width = height * aspect
            }
            return PixelRect(
                x: area.maxX - width - margin,
                y: area.origin.y + margin,
                width: Int(width.rounded()),
                height: Int(height.rounded())
            )
        }
    }

    /// Resizes a window by dragging one corner while keeping the opposite
    /// corner pinned. `corner` uses AppKit's bottom-left origin: 0 = bottom-left,
    /// 1 = bottom-right, 2 = top-left, 3 = top-right.
    public static func resizedFrame(
        from original: PixelRect,
        corner: Int,
        to point: PixelPoint,
        layout: CameraLayoutMode,
        aspect: Double?,
        area: PixelRect,
        margin: Double = defaultMargin
    ) -> PixelRect {
        let anchor: PixelPoint
        switch corner {
        case 0: anchor = PixelPoint(x: original.maxX, y: original.maxY)
        case 1: anchor = PixelPoint(x: original.origin.x, y: original.maxY)
        case 2: anchor = PixelPoint(x: original.maxX, y: original.origin.y)
        default: anchor = PixelPoint(x: original.origin.x, y: original.origin.y)
        }

        let left = min(anchor.x, point.x)
        let right = max(anchor.x, point.x)
        let bottom = min(anchor.y, point.y)
        let top = max(anchor.y, point.y)
        var width = right - left
        var height = top - bottom

        switch layout {
        case .fullScreen:
            return area
        case .circle:
            let diameter = max(minimumDiameter, max(width, height))
            width = diameter
            height = diameter
        case .rectangle:
            if let aspect {
                let proposed = max(width, height * aspect)
                width = proposed
                height = proposed / aspect
            }
            width = max(minimumRectangleWidth, width)
            height = max(minimumRectangleHeight, height)
        }

        // Clamp to the recorded area, keeping the anchor pinned. The margin is
        // only applied to the outer edge the window is growing toward.
        let maxWidth = max(minimumRectangleWidth, min(
            abs(area.maxX - anchor.x) - margin,
            abs(anchor.x - area.origin.x) - margin
        ))
        let maxHeight = max(minimumRectangleHeight, min(
            abs(area.maxY - anchor.y) - margin,
            abs(anchor.y - area.origin.y) - margin
        ))
        if width > maxWidth {
            width = maxWidth
            if layout == .circle { height = width }
            if layout == .rectangle, let aspect { height = width / aspect }
        }
        if height > maxHeight {
            height = maxHeight
            if layout == .circle { width = height }
            if layout == .rectangle, let aspect { width = height * aspect }
        }

        // Re-pin the opposite corner after clamping.
        let x = point.x < anchor.x ? anchor.x - width : anchor.x
        let y = point.y < anchor.y ? anchor.y - height : anchor.y
        return PixelRect(
            x: x,
            y: y,
            width: Int(width.rounded()),
            height: Int(height.rounded())
        )
    }
}
