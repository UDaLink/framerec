import Foundation

/// A size in pixels. Always the encoded raster size, never points.
public struct PixelSize: Hashable, Sendable, Codable, CustomStringConvertible {
    public var width: Int
    public var height: Int

    public init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    public static let zero = PixelSize(width: 0, height: 0)

    public var pixelCount: Int { width * height }

    public var aspectRatio: Double {
        height == 0 ? 1 : Double(width) / Double(height)
    }

    /// Rounds the size down to an even number of pixels, which every hardware
    /// encoder requires for 4:2:0 chroma subsampling.
    public var evenized: PixelSize {
        PixelSize(width: width - (width % 2), height: height - (height % 2))
    }

    public var description: String { "\(width)×\(height)" }

    public func scaled(toWidth targetWidth: Int) -> PixelSize {
        guard width > 0 else { return .zero }
        let ratio = Double(targetWidth) / Double(width)
        return PixelSize(width: targetWidth, height: max(2, Int((Double(height) * ratio).rounded()))).evenized
    }
}

public struct PixelPoint: Hashable, Sendable, Codable, CustomStringConvertible {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public static let zero = PixelPoint(x: 0, y: 0)

    public var description: String { String(format: "(%.1f, %.1f)", x, y) }
}

/// A rectangle in a single coordinate space. The space is always named by the
/// property that carries it — never implied.
public struct PixelRect: Hashable, Sendable, Codable, CustomStringConvertible {
    public var origin: PixelPoint
    public var size: PixelSize

    public init(origin: PixelPoint, size: PixelSize) {
        self.origin = origin
        self.size = size
    }

    public init(x: Double, y: Double, width: Int, height: Int) {
        self.init(origin: PixelPoint(x: x, y: y), size: PixelSize(width: width, height: height))
    }

    public static let zero = PixelRect(origin: .zero, size: .zero)

    public var maxX: Double { origin.x + Double(size.width) }
    public var maxY: Double { origin.y + Double(size.height) }
    public var isEmpty: Bool { size.width <= 0 || size.height <= 0 }

    /// Standardiser-like intersection used when clipping a selection to a display.
    public func intersected(with other: PixelRect) -> PixelRect {
        let x0 = Swift.max(origin.x, other.origin.x)
        let y0 = Swift.max(origin.y, other.origin.y)
        let x1 = Swift.min(maxX, other.maxX)
        let y1 = Swift.min(maxY, other.maxY)
        guard x1 > x0, y1 > y0 else { return .zero }
        return PixelRect(
            x: x0,
            y: y0,
            width: Int((x1 - x0).rounded()),
            height: Int((y1 - y0).rounded())
        )
    }

    public func insetBy(_ amount: Double) -> PixelRect {
        PixelRect(
            x: origin.x + amount,
            y: origin.y + amount,
            width: Swift.max(0, size.width - Int(amount * 2)),
            height: Swift.max(0, size.height - Int(amount * 2))
        )
    }

    public var description: String {
        String(format: "%.0f,%.0f %@", origin.x, origin.y, size.description)
    }
}

/// Stable identifier for a display, wrapping the CoreGraphics display ID.
///
/// It survives reconnects of the same physical display, which `SCDisplay`
/// object identity does not.
public struct DisplayIdentifier: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public var description: String { "display#\(rawValue)" }
}

/// Stable identifier for a window, wrapping the CoreGraphics window number.
public struct WindowIdentifier: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public var description: String { "window#\(rawValue)" }
}

/// Everything the capture layer needs to know about a display, described in a
/// platform-neutral way.
public struct DisplayDescriptor: Hashable, Sendable, Codable, Identifiable {
    public var id: DisplayIdentifier
    /// Bounds in the global display space, in points.
    public var frame: PixelRect
    /// Backing scale, 2.0 on Retina, 1.0 on a standard display.
    public var scaleFactor: Double
    public var pixelSize: PixelSize
    public var isMain: Bool
    public var localizedName: String

    public init(
        id: DisplayIdentifier,
        frame: PixelRect,
        scaleFactor: Double,
        pixelSize: PixelSize,
        isMain: Bool,
        localizedName: String
    ) {
        self.id = id
        self.frame = frame
        self.scaleFactor = scaleFactor
        self.pixelSize = pixelSize
        self.isMain = isMain
        self.localizedName = localizedName
    }
}

/// A capturable window, described platform-neutrally.
public struct WindowDescriptor: Hashable, Sendable, Codable, Identifiable {
    public var id: WindowIdentifier
    public var title: String
    public var applicationName: String
    public var bundleIdentifier: String?
    public var frame: PixelRect
    public var display: DisplayIdentifier?
    public var layer: Int

    public init(
        id: WindowIdentifier,
        title: String,
        applicationName: String,
        bundleIdentifier: String?,
        frame: PixelRect,
        display: DisplayIdentifier?,
        layer: Int
    ) {
        self.id = id
        self.title = title
        self.applicationName = applicationName
        self.bundleIdentifier = bundleIdentifier
        self.frame = frame
        self.display = display
        self.layer = layer
    }

    /// Windows below the normal window layer are things like the desktop
    /// background or the Dock; they are never useful recording targets.
    public var isCapturable: Bool {
        layer == 0 && !title.isEmpty
    }
}
