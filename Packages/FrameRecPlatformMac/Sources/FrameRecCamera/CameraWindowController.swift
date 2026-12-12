import AppKit
import FrameRecCore
@preconcurrency import AVFoundation

/// Owns the live camera window: a borderless always-on-top panel whose pixels
/// are part of the screen, so ScreenCaptureKit records it directly.
///
/// There is intentionally no second video track and no post-production
/// composite here. What the user arranges on screen is what lands in the file.
@MainActor
public final class CameraWindowController: NSObject {
    public private(set) var isVisible = false
    public private(set) var layout: CameraLayoutMode = .circle

    public var onStopRecording: (() -> Void)?
    public var onTogglePause: (() -> Void)?
    public var onCloseCamera: (() -> Void)?
    /// Called after a manual resize, with the new ratio for the active layout.
    public var onLayoutChanged: ((CameraLayoutMode, Double) -> Void)?
    public var onError: ((String) -> Void)?

    private var settings = CameraSettings()
    private var area = PixelRect.zero
    private weak var screen: NSScreen?
    private var panel: CameraPanel?
    private var content: CameraContentView?
    private var preview: CameraPreviewSession?
    private var controlBar: CameraControlBar?
    private var isRecording = false
    private var isPaused = false
    private var elapsed: FrameTimestamp = .zero

    public override init() {
        super.init()
    }

    // MARK: - Lifecycle

    /// Shows the window and starts the camera. Throws before the recording
    /// starts if the device cannot be opened, so the caller can explain why.
    public func show(
        layout: CameraLayoutMode,
        in area: PixelRect,
        on screen: NSScreen,
        settings: CameraSettings,
        isRecording: Bool,
        isPaused: Bool,
        elapsed: FrameTimestamp
    ) async throws {
        if isVisible {
            update(layout: layout, in: area, on: screen, settings: settings)
            updateRecording(isRecording: isRecording, isPaused: isPaused, elapsed: elapsed)
            return
        }

        self.layout = layout
        self.settings = settings
        self.area = area
        self.screen = screen
        self.isRecording = isRecording
        self.isPaused = isPaused
        self.elapsed = elapsed

        let frame = frameForCurrentLayout()
        let panel = CameraPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "FrameRec Camera"
        panel.delegate = self
        let isFullScreen = layout == .fullScreen
        panel.isOpaque = isFullScreen
        panel.backgroundColor = isFullScreen ? .black : .clear
        panel.hasShadow = settings.showsShadow && !isFullScreen
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.acceptsMouseMovedEvents = true
        panel.animationBehavior = .none
        panel.sharingType = .readOnly
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.level = layout == .fullScreen ? .statusBar : .floating

        let content = CameraContentView(
            frame: NSRect(origin: .zero, size: frame.size),
            layout: layout,
            settings: settings
        )
        content.autoresizingMask = [.width, .height]
        content.onLayoutChanged = { [weak self] mode, ratio in
            self?.onLayoutChanged?(mode, ratio)
        }
        content.configureInteraction(area: area, screen: screen, layout: layout, settings: settings)
        panel.contentView = content
        content.setHandlesEnabled(!isRecording)
        panel.setFrame(frame, display: false)
        panel.orderFrontRegardless()

        self.panel = panel
        self.content = content
        self.isVisible = true

        let preview = CameraPreviewSession()
        preview.onStateChange = { [weak self] state in
            self?.apply(previewState: state)
        }
        content.attach(previewLayer: preview.previewLayer)
        self.preview = preview

        do {
            try await preview.start(
                deviceUID: settings.deviceUID,
                quality: settings.quality,
                mirrors: settings.mirrorsPreview
            )
        } catch {
            hide()
            throw error
        }

        let controlBar = CameraControlBar()
        controlBar.onStop = { [weak self] in self?.onStopRecording?() }
        controlBar.onTogglePause = { [weak self] in self?.onTogglePause?() }
        controlBar.onCloseCamera = { [weak self] in self?.onCloseCamera?() }
        controlBar.update(isRecording: isRecording, isPaused: isPaused, elapsed: elapsed)
        controlBar.show(
            attachedTo: panel.frame,
            screen: screen,
            cameraIsFullScreen: layout == .fullScreen
        )
        self.controlBar = controlBar
    }

    public func hide() {
        guard isVisible else { return }
        isVisible = false
        preview?.stop()
        preview = nil
        controlBar?.hide()
        controlBar = nil
        panel?.orderOut(nil)
        panel = nil
        content = nil
    }

    private func followControlBar() {
        guard let controlBar, let panel, let screen else { return }
        controlBar.follow(
            cameraFrame: panel.frame,
            screen: screen,
            cameraIsFullScreen: layout == .fullScreen
        )
    }

    // MARK: - Live updates

    public func update(layout: CameraLayoutMode, in area: PixelRect, on screen: NSScreen, settings: CameraSettings) {
        guard isVisible else { return }
        let layoutChanged = self.layout != layout
        self.layout = layout
        self.area = area
        self.screen = screen
        self.settings = settings

        content?.configure(layout: layout, settings: settings)
        content?.configureInteraction(area: area, screen: screen, layout: layout, settings: settings)
        preview?.setMirrored(settings.mirrorsPreview)

        guard let panel else { return }
        panel.level = layout == .fullScreen ? .statusBar : .floating
        panel.isOpaque = layout == .fullScreen
        panel.backgroundColor = layout == .fullScreen ? .black : .clear
        panel.hasShadow = settings.showsShadow && layout != .fullScreen
        if layoutChanged {
            panel.setFrame(frameForCurrentLayout(), display: true)
        }
        if let controlBar {
            controlBar.show(
                attachedTo: panel.frame,
                screen: screen,
                cameraIsFullScreen: layout == .fullScreen
            )
        }
    }

    /// Appearance-only changes. Never resets a window the user has dragged or
    /// resized by hand.
    public func apply(settings: CameraSettings) {
        guard isVisible else { return }
        self.settings = settings
        content?.configure(layout: layout, settings: settings)
        content?.configureInteraction(area: area, screen: screen ?? NSScreen.main ?? NSScreen.screens[0], layout: layout, settings: settings)
        preview?.setMirrored(settings.mirrorsPreview)
        panel?.hasShadow = settings.showsShadow && layout != .fullScreen
    }

    /// Recomputes the window from the current size preset. Called when the user
    /// picks a preset from the menu, not when they drag a corner.
    public func resizeToCurrentSettings() {
        guard isVisible, layout != .fullScreen, let panel else { return }
        let old = panel.frame
        var frame = frameForCurrentLayout()
        // Keep the window where the user put it; only the size changes. The
        // default bottom-right anchor still wins when the new size would push
        // the window outside the recorded area.
        frame.origin.x = old.midX - frame.width / 2
        frame.origin.y = old.midY - frame.height / 2
        let margin = CGFloat(CameraGeometry.defaultMargin)
        frame.origin.x = min(
            max(frame.origin.x, CGFloat(area.origin.x) + margin),
            CGFloat(area.maxX) - frame.width - margin
        )
        frame.origin.y = min(
            max(frame.origin.y, CGFloat(area.origin.y) + margin),
            CGFloat(area.maxY) - frame.height - margin
        )
        panel.setFrame(frame, display: true)
        if let controlBar, let screen {
            controlBar.show(
                attachedTo: panel.frame,
                screen: screen,
                cameraIsFullScreen: false
            )
        }
    }

    public func updateRecording(isRecording: Bool, isPaused: Bool, elapsed: FrameTimestamp) {
        self.isRecording = isRecording
        self.isPaused = isPaused
        self.elapsed = elapsed
        content?.setHandlesEnabled(!isRecording)
        controlBar?.update(isRecording: isRecording, isPaused: isPaused, elapsed: elapsed)
    }

    public var currentFrame: NSRect? { panel?.frame }

    // MARK: - Geometry

    private func frameForCurrentLayout() -> NSRect {
        guard let screen else { return .zero }
        let screenSize = PixelSize(
            width: Int(screen.frame.width.rounded()),
            height: Int(screen.frame.height.rounded())
        )
        let frame = CameraGeometry.frame(
            for: settings,
            layout: layout,
            in: area,
            screenSize: screenSize
        )
        return NSRect(
            x: frame.origin.x,
            y: frame.origin.y,
            width: CGFloat(frame.size.width),
            height: CGFloat(frame.size.height)
        )
    }

    // MARK: - Preview state

    private func apply(previewState: CameraPreviewSession.State) {
        switch previewState {
        case .starting:
            content?.setPlaceholder(NSLocalizedString("Starting camera…", bundle: .main, comment: ""))
        case .running:
            content?.setPlaceholder(nil)
        case .unavailable(let message):
            content?.setPlaceholder(NSLocalizedString(message, bundle: .main, comment: ""))
        }
    }
}

// MARK: - Content view

private final class CameraContentView: NSView {
    var onLayoutChanged: ((CameraLayoutMode, Double) -> Void)?

    private let clipView = NSView()
    private let borderView = NSView()
    private let placeholder = NSTextField(labelWithString: "")
    private let handles = ResizeHandleView()
    private var previewLayer: AVCaptureVideoPreviewLayer?

    private var mode: CameraLayoutMode
    private var settings: CameraSettings
    private var area = PixelRect.zero
    private weak var screen: NSScreen?
    private var resizeCorner: Int?
    private var initialFrame: NSRect = .zero
    private var handlesVisible = false {
        didSet { handles.isHidden = !handlesVisible }
    }
    /// Editing affordances are part of the window, and the window is captured.
    /// Hide the dots while a take is live so they can never leak into the file;
    /// the crosshair cursor still advertises the resize corners.
    private var handlesEnabled = true

    init(frame frameRect: NSRect, layout: CameraLayoutMode, settings: CameraSettings) {
        self.mode = layout
        self.settings = settings
        super.init(frame: frameRect)
        wantsLayer = true

        clipView.wantsLayer = true
        clipView.layer?.masksToBounds = true
        clipView.layer?.backgroundColor = NSColor.black.cgColor
        clipView.autoresizingMask = [.width, .height]
        addSubview(clipView)

        borderView.wantsLayer = true
        borderView.layer?.backgroundColor = NSColor.clear.cgColor
        borderView.autoresizingMask = [.width, .height]
        addSubview(borderView)

        placeholder.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        placeholder.textColor = .white
        placeholder.alignment = .center
        placeholder.drawsBackground = true
        placeholder.backgroundColor = NSColor.black.withAlphaComponent(0.55)
        placeholder.isBezeled = false
        placeholder.isEditable = false
        placeholder.isHidden = true
        addSubview(placeholder)

        handles.autoresizingMask = [.width, .height]
        handles.isHidden = true
        addSubview(handles)

        applyShape()
    }

    required init?(coder: NSCoder) { nil }

    func attach(previewLayer: AVCaptureVideoPreviewLayer) {
        self.previewLayer = previewLayer
        previewLayer.frame = clipView.bounds
        clipView.layer?.addSublayer(previewLayer)
    }

    func configure(layout: CameraLayoutMode, settings: CameraSettings) {
        self.mode = layout
        self.settings = settings
        applyShape()
    }

    func configureInteraction(area: PixelRect, screen: NSScreen, layout: CameraLayoutMode, settings: CameraSettings) {
        self.area = area
        self.screen = screen
        self.mode = layout
        self.settings = settings
    }

    func setHandlesEnabled(_ enabled: Bool) {
        handlesEnabled = enabled
        if !enabled { handlesVisible = false }
    }

    func setPlaceholder(_ text: String?) {
        guard let text, !text.isEmpty else {
            placeholder.isHidden = true
            return
        }
        placeholder.stringValue = text
        placeholder.isHidden = false
        needsLayout = true
    }

    // MARK: Layout and shape

    private var cornerRadius: CGFloat {
        switch mode {
        case .fullScreen: return 0
        case .circle: return bounds.width / 2
        case .rectangle: return 16
        }
    }

    private func applyShape() {
        clipView.layer?.cornerRadius = cornerRadius
        borderView.layer?.cornerRadius = cornerRadius
        let bordered = settings.showsBorder && mode != .fullScreen
        borderView.layer?.borderWidth = bordered ? 2 : 0
        borderView.layer?.borderColor = NSColor.white.withAlphaComponent(0.92).cgColor
        borderView.isHidden = !bordered
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        clipView.frame = bounds
        borderView.frame = bounds
        handles.frame = bounds
        previewLayer?.frame = clipView.bounds
        let width: CGFloat = 210
        placeholder.frame = NSRect(
            x: bounds.midX - width / 2,
            y: bounds.midY - 14,
            width: width,
            height: 28
        )
    }

    // MARK: Tracking and cursor

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        handlesVisible = handlesEnabled && mode != .fullScreen
    }

    override func mouseExited(with event: NSEvent) {
        handlesVisible = false
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: mode == .fullScreen ? .arrow : .openHand)
        guard mode != .fullScreen else { return }
        for point in handleCenters(in: bounds) {
            addCursorRect(
                NSRect(x: point.x - 8, y: point.y - 8, width: 16, height: 16),
                cursor: .crosshair
            )
        }
    }

    // MARK: Dragging and resizing

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if mode != .fullScreen, let corner = resizeCorner(at: point) {
            resizeCorner = corner
            initialFrame = window?.frame ?? .zero
            handlesVisible = true
            return
        }
        window?.performDrag(with: event)
        clampWindow()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let corner = resizeCorner, let window else { return }
        let mouse = NSEvent.mouseLocation
        let frame = CameraGeometry.resizedFrame(
            from: PixelRect(
                x: Double(initialFrame.origin.x),
                y: Double(initialFrame.origin.y),
                width: Int(initialFrame.width.rounded()),
                height: Int(initialFrame.height.rounded())
            ),
            corner: corner,
            to: PixelPoint(x: Double(mouse.x), y: Double(mouse.y)),
            layout: mode,
            aspect: mode == .rectangle ? settings.rectangleAspect.value : nil,
            area: area,
            margin: 0
        )
        window.setFrame(
            NSRect(
                x: frame.origin.x,
                y: frame.origin.y,
                width: CGFloat(frame.size.width),
                height: CGFloat(frame.size.height)
            ),
            display: true
        )
        contentFrameDidChange()
    }

    override func mouseUp(with event: NSEvent) {
        guard resizeCorner != nil else { return }
        resizeCorner = nil
        guard let window, let screen else { return }
        let size = window.frame.size
        let ratio: Double
        switch mode {
        case .circle:
            ratio = Double(size.width) / max(1, Double(screen.frame.height))
        case .rectangle:
            ratio = Double(size.width) / max(1, Double(screen.frame.width))
        case .fullScreen:
            return
        }
        onLayoutChanged?(mode, ratio)
    }

    private func clampWindow() {
        guard mode != .fullScreen, let window else { return }
        var frame = window.frame
        let minX = CGFloat(area.origin.x)
        let minY = CGFloat(area.origin.y)
        let maxX = CGFloat(area.maxX) - frame.width
        let maxY = CGFloat(area.maxY) - frame.height
        frame.origin.x = min(max(frame.origin.x, minX), max(minX, maxX))
        frame.origin.y = min(max(frame.origin.y, minY), max(minY, maxY))
        if frame != window.frame {
            window.setFrame(frame, display: true)
        }
    }

    private func contentFrameDidChange() {
        needsLayout = true
        needsDisplay = true
        handles.needsDisplay = true
    }

    // MARK: Hit testing

    private func handleCenters(in rect: NSRect) -> [NSPoint] {
        let inset: CGFloat = 1
        return [
            NSPoint(x: rect.minX + inset, y: rect.minY + inset),
            NSPoint(x: rect.maxX - inset, y: rect.minY + inset),
            NSPoint(x: rect.minX + inset, y: rect.maxY - inset),
            NSPoint(x: rect.maxX - inset, y: rect.maxY - inset)
        ]
    }

    private func resizeCorner(at point: NSPoint) -> Int? {
        guard mode != .fullScreen else { return nil }
        let centers = handleCenters(in: bounds)
        for (index, center) in centers.enumerated() {
            if hypot(point.x - center.x, point.y - center.y) <= 16 {
                return index
            }
        }
        return nil
    }
}

// MARK: - Resize handles

private final class ResizeHandleView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 4.5
        let centers = [
            NSPoint(x: bounds.minX + 1, y: bounds.minY + 1),
            NSPoint(x: bounds.maxX - 1, y: bounds.minY + 1),
            NSPoint(x: bounds.minX + 1, y: bounds.maxY - 1),
            NSPoint(x: bounds.maxX - 1, y: bounds.maxY - 1)
        ]
        for center in centers {
            let rect = NSRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )
            NSColor.white.setFill()
            NSBezierPath(ovalIn: rect).fill()
            NSColor.black.withAlphaComponent(0.45).setStroke()
            let stroke = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
            stroke.lineWidth = 1
            stroke.stroke()
        }
    }
}


extension CameraWindowController: NSWindowDelegate {
    public func windowDidMove(_ notification: Notification) {
        followControlBar()
    }

    public func windowDidResize(_ notification: Notification) {
        followControlBar()
    }
}
