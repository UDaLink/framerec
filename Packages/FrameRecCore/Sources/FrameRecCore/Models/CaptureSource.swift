import Foundation

/// A rectangular selection on a display, stored in display-local points so it
/// is independent of the display's backing scale.
public struct RegionSelection: Hashable, Sendable, Codable {
    public var display: DisplayIdentifier
    public var rect: PixelRect
    public var scaleFactor: Double

    public init(display: DisplayIdentifier, rect: PixelRect, scaleFactor: Double) {
        self.display = display
        self.rect = rect
        self.scaleFactor = scaleFactor
    }

    /// The encoded raster size for this selection.
    public var pixelSize: PixelSize {
        PixelSize(
            width: max(2, Int((Double(rect.size.width) * scaleFactor).rounded())),
            height: max(2, Int((Double(rect.size.height) * scaleFactor).rounded()))
        ).evenized
    }
}

/// What the recorder is pointed at.
public enum CaptureSource: Hashable, Sendable, Codable {
    case display(DisplayIdentifier)
    case window(WindowIdentifier)
    case region(RegionSelection)

    public var displayIdentifier: DisplayIdentifier? {
        switch self {
        case .display(let id): return id
        case .window: return nil
        case .region(let selection): return selection.display
        }
    }

    public var kind: Kind {
        switch self {
        case .display: return .display
        case .window: return .window
        case .region: return .region
        }
    }

    public enum Kind: String, Sendable, Codable, CaseIterable {
        case display
        case window
        case region
    }
}

/// A human-readable snapshot of what is being recorded, written into the
/// manifest so a recovered file can explain itself.
public struct CaptureSourceDescription: Hashable, Sendable, Codable {
    public var kind: CaptureSource.Kind
    public var displayName: String
    public var windowTitle: String?
    public var applicationName: String?
    public var regionRect: PixelRect?

    public init(
        kind: CaptureSource.Kind,
        displayName: String,
        windowTitle: String? = nil,
        applicationName: String? = nil,
        regionRect: PixelRect? = nil
    ) {
        self.kind = kind
        self.displayName = displayName
        self.windowTitle = windowTitle
        self.applicationName = applicationName
        self.regionRect = regionRect
    }

    public var summary: String {
        switch kind {
        case .display: return displayName
        case .window:
            guard let windowTitle, let applicationName else { return displayName }
            return "\(applicationName) — \(windowTitle)"
        case .region:
            guard let regionRect else { return displayName }
            return "\(displayName) \(regionRect.size)"
        }
    }
}

/// The concrete raster format the capture layer negotiated with the system.
public struct CapturePreparation: Hashable, Sendable, Codable {
    public var sourceDescription: CaptureSourceDescription
    public var pixelSize: PixelSize
    public var scaleFactor: Double
    public var frameRate: FrameRate
    /// True when the system clamped the requested frame rate (for example a
    /// 30 Hz external display asked to record at 60).
    public var frameRateWasClamped: Bool
    /// Top-left corner of the recorded content in global screen points. The
    /// cursor track stores absolute positions, so this is what maps them back
    /// onto the recorded raster for regions and windows.
    public var recordedContentOrigin: PixelPoint

    public init(
        sourceDescription: CaptureSourceDescription,
        pixelSize: PixelSize,
        scaleFactor: Double,
        frameRate: FrameRate,
        frameRateWasClamped: Bool = false,
        recordedContentOrigin: PixelPoint = .zero
    ) {
        self.sourceDescription = sourceDescription
        self.pixelSize = pixelSize
        self.scaleFactor = scaleFactor
        self.frameRate = frameRate
        self.frameRateWasClamped = frameRateWasClamped
        self.recordedContentOrigin = recordedContentOrigin
    }
}
