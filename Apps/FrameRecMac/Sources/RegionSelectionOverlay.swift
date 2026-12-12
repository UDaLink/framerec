import AppKit
import FrameRecCore

/// Drag-to-select overlay, one borderless window per display.
///
/// macOS crosshairs (⇧⌘4) are the benchmark, so this mirrors them: dim
/// everything, punch a hole, show live pixel dimensions, ESC to bail, and the
/// selection is expressed in top-left display points because that is what
/// ScreenCaptureKit's `sourceRect` speaks.
@MainActor
final class RegionSelectionOverlay {
    private var windows: [OverlayWindow] = []
    private var onComplete: ((RegionSelection?) -> Void)?
    private var isFinished = false

    func present(onComplete: @escaping (RegionSelection?) -> Void) {
        // A second ⇧⌘4 while the overlay is up used to stack another full-screen
        // window on top and leave the first one orphaned.
        guard windows.isEmpty else { return }
        self.onComplete = onComplete
        self.isFinished = false

        for screen in NSScreen.screens {
            let window = OverlayWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.level = .screenSaver
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.sharingType = .none
            window.setFrame(screen.frame, display: false)

            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.screen = screen
            view.onFinish = { [weak self] selection in
                self?.finish(selection)
            }
            window.contentView = view
            windows.append(window)
            window.makeKeyAndOrderFront(nil)
        }
        // A menu bar app is not frontmost just because a borderless window is
        // ordered in: without an explicit activation the drag goes to whatever
        // app is in front and the overlay looks dead.
        if #available(macOS 14.0, *) {
            NSApp.activate()
        } else {
            NSApp.activate(ignoringOtherApps: true)
        }
        NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
        windows.first?.makeKey()
    }

    private func finish(_ selection: RegionSelection?) {
        guard !isFinished else { return }
        isFinished = true
        windows.forEach { $0.orderOut(nil) }
        windows.removeAll()
        let callback = onComplete
        onComplete = nil
        callback?(selection)
    }
}

private final class OverlayWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private final class SelectionView: NSView {
    weak var screen: NSScreen?
    var onFinish: ((RegionSelection?) -> Void)?
    private var anchor: NSPoint?
    private var current: NSPoint?

    override var acceptsFirstResponder: Bool { true }

    // Without this the first click only activates the app: the drag starts with
    // no mouseDown, so the selection never begins and the overlay looks dead.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var selectionRect: NSRect? {
        guard let anchor, let current else { return nil }
        return NSRect(
            x: min(anchor.x, current.x),
            y: min(anchor.y, current.y),
            width: abs(current.x - anchor.x),
            height: abs(current.y - anchor.y)
        )
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        context.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
        context.fill(bounds)

        if let rect = selectionRect, rect.width > 1, rect.height > 1 {
            context.setBlendMode(.clear)
            context.fill(rect)
            context.setBlendMode(.normal)

            context.setStrokeColor(NSColor.white.withAlphaComponent(0.9).cgColor)
            context.setLineWidth(1)
            context.stroke(rect.insetBy(dx: 0.5, dy: 0.5))

            drawDimensions(for: rect)
            drawCorners(for: rect)
        } else {
            drawCrosshair(at: current ?? anchor)
        }

        if selectionRect == nil {
            drawHint()
        }
    }

    private func drawCrosshair(at point: NSPoint?) {
        guard let point else { return }
        let context = NSGraphicsContext.current?.cgContext
        context?.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
        context?.setLineWidth(0.5)
        context?.move(to: CGPoint(x: point.x, y: bounds.minY))
        context?.addLine(to: CGPoint(x: point.x, y: bounds.maxY))
        context?.move(to: CGPoint(x: bounds.minX, y: point.y))
        context?.addLine(to: CGPoint(x: bounds.maxX, y: point.y))
        context?.strokePath()
    }

    private func drawDimensions(for rect: NSRect) {
        guard let screen else { return }
        let scale = screen.backingScaleFactor
        let pixelWidth = Int((rect.width * scale).rounded())
        let pixelHeight = Int((rect.height * scale).rounded())
        let text = "\(pixelWidth) × \(pixelHeight)"
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attributes)
        let padding = NSSize(width: 8, height: 4)
        var origin = NSPoint(x: rect.minX, y: rect.minY - size.height - padding.height * 2 - 6)
        if origin.y < bounds.minY + 4 { origin.y = rect.maxY + 6 }
        let box = NSRect(
            x: origin.x,
            y: origin.y,
            width: size.width + padding.width * 2,
            height: size.height + padding.height * 2
        )
        let path = NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5)
        NSColor.black.withAlphaComponent(0.72).setFill()
        path.fill()
        text.draw(at: NSPoint(x: box.minX + padding.width, y: box.minY + padding.height), withAttributes: attributes)
    }

    private func drawCorners(for rect: NSRect) {
        let context = NSGraphicsContext.current?.cgContext
        context?.setStrokeColor(NSColor.controlAccentColor.cgColor)
        context?.setLineWidth(3)
        let arm: CGFloat = 10
        let corners: [(CGPoint, CGPoint, CGPoint)] = [
            (CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX + arm, y: rect.minY), CGPoint(x: rect.minX, y: rect.minY + arm)),
            (CGPoint(x: rect.maxX, y: rect.minY), CGPoint(x: rect.maxX - arm, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY + arm)),
            (CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.minX + arm, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY - arm)),
            (CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX - arm, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY - arm))
        ]
        for (corner, horizontal, vertical) in corners {
            context?.move(to: corner)
            context?.addLine(to: horizontal)
            context?.move(to: corner)
            context?.addLine(to: vertical)
        }
        context?.strokePath()
    }

    private func drawHint() {
        let text = L("Drag to select an area  ·  Esc to cancel")
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.85)
        ]
        let size = text.size(withAttributes: attributes)
        let origin = NSPoint(x: bounds.midX - size.width / 2, y: bounds.midY + 40)
        text.draw(at: origin, withAttributes: attributes)
    }

    // MARK: - Interaction

    override func mouseDown(with event: NSEvent) {
        anchor = convert(event.locationInWindow, from: nil)
        current = anchor
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        current = convert(event.locationInWindow, from: nil)
        defer {
            anchor = nil
            current = nil
        }
        guard let rect = selectionRect, rect.width >= 8, rect.height >= 8, let screen else {
            onFinish?(nil)
            return
        }

        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
            ?? CGMainDisplayID()
        // AppKit is bottom-left; ScreenCaptureKit is top-left. Flip here, once,
        // so nothing downstream has to remember which system it is in.
        let flippedY = screen.frame.height - (rect.maxY)
        let displayRect = PixelRect(
            x: Double(rect.minX.rounded()),
            y: Double(flippedY.rounded()),
            width: Int(rect.width.rounded()),
            height: Int(rect.height.rounded())
        )
        let selection = RegionSelection(
            display: DisplayIdentifier(rawValue: displayID),
            rect: displayRect,
            scaleFactor: screen.backingScaleFactor
        )
        onFinish?(selection)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // Escape
            onFinish?(nil)
        } else {
            super.keyDown(with: event)
        }
    }
}
