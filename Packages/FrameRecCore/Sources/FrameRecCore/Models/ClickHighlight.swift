import Foundation

/// A mouse button that can produce a click highlight.
///
/// The pointer itself is captured by the platform, not drawn by FrameRec. This
/// type exists only for the optional click emphasis, which is a small overlay
/// rather than a cursor sprite.
public enum ClickButton: String, Sendable, Codable, CaseIterable {
    case left
    case right
    case other
}

/// One click, in the capture clock's time base and global display points.
///
/// Keeping clicks as data is deliberately *not* a post-production step: the
/// capture backend uses this value to draw the highlight into the frame before
/// it reaches the encoder. Nothing is written to disk beside the video.
public struct ClickHighlight: Hashable, Sendable {
    public var timestamp: FrameTimestamp
    public var position: PixelPoint
    public var button: ClickButton

    public init(timestamp: FrameTimestamp, position: PixelPoint, button: ClickButton) {
        self.timestamp = timestamp
        self.position = position
        self.button = button
    }
}

/// A resolved ring for one output frame. Positions are already in output pixels.
public struct ClickRing: Hashable, Sendable {
    public var position: PixelPoint
    public var radius: Double
    public var opacity: Double

    public init(position: PixelPoint, radius: Double, opacity: Double) {
        self.position = position
        self.radius = radius
        self.opacity = opacity
    }
}

/// Turns recorded clicks into drawable rings.
///
/// This lives in Core so the timing and coordinate rules are unit-testable
/// without a screen or a GPU. The renderer only has to draw circles.
public enum ClickHighlightPlanner {
    public static func rings(
        at timestamp: FrameTimestamp,
        clicks: [ClickHighlight],
        origin: PixelPoint,
        scaleFactor: Double,
        settings: CursorSettings,
        outputSize: PixelSize? = nil
    ) -> [ClickRing] {
        guard settings.mode == .enhanced, !clicks.isEmpty else { return [] }
        let duration = max(settings.clickHighlightDuration.seconds, 0.001)
        let baseRadius = max(4, settings.clickHighlightRadius * scaleFactor)

        var result: [ClickRing] = []
        for click in clicks {
            let age = timestamp.seconds - click.timestamp.seconds
            guard age >= 0, age < duration else { continue }

            let position = PixelPoint(
                x: (click.position.x - origin.x) * scaleFactor,
                y: (click.position.y - origin.y) * scaleFactor
            )
            if let outputSize {
                let margin = baseRadius * 1.5
                guard position.x >= -margin,
                      position.y >= -margin,
                      position.x <= Double(outputSize.width) + margin,
                      position.y <= Double(outputSize.height) + margin else { continue }
            }

            let progress = min(1, max(0, age / duration))
            // A short fade-in avoids a hard pop; the long fade-out matches the
            // soft ripple people expect from a click highlight.
            let opacity: Double
            if progress < 0.12 {
                opacity = progress / 0.12
            } else if progress > 0.7 {
                opacity = max(0, (1 - progress) / 0.3)
            } else {
                opacity = 1
            }
            let radius = baseRadius * (0.82 + 0.34 * progress)
            result.append(ClickRing(position: position, radius: radius, opacity: opacity))
        }
        return result
    }

    /// Keeps only clicks that can still be visible, so the capture thread does
    /// not grow a list for the lifetime of a long take.
    public static func prune(
        _ clicks: [ClickHighlight],
        at timestamp: FrameTimestamp,
        settings: CursorSettings
    ) -> [ClickHighlight] {
        let duration = max(settings.clickHighlightDuration.seconds, 0.001)
        return clicks.filter { timestamp.seconds - $0.timestamp.seconds < duration }
    }
}
