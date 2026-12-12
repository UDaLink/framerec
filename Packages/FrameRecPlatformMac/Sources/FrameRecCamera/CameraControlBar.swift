import AppKit
import FrameRecCore

/// The small floating strip that owns Stop / Pause / Close while the camera is
/// on. It is deliberately a separate panel with `sharingType = .none`: the
/// camera window itself must be captured, this must not.
@MainActor
final class CameraControlBar {
    private let panel: CameraPanel
    private let background = FadingVisualEffectView()
    private let timerLabel = NSTextField(labelWithString: "00:00")
    private let pauseButton = NSButton()
    private let stopButton = NSButton()
    private let closeButton = NSButton()
    private var fadeWork: DispatchWorkItem?

    var onTogglePause: (() -> Void)?
    var onStop: (() -> Void)?
    var onCloseCamera: (() -> Void)?

    init() {
        panel = CameraPanel(
            contentRect: NSRect(x: 0, y: 0, width: 218, height: 42),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.animationBehavior = .none

        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 14
        background.layer?.masksToBounds = true
        background.translatesAutoresizingMaskIntoConstraints = false
        background.onMouseEntered = { [weak self] in self?.reveal() }
        background.onMouseExited = { [weak self] in self?.scheduleFade() }

        let dot = NSView()
        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false
        dot.widthAnchor.constraint(equalToConstant: 8).isActive = true
        dot.heightAnchor.constraint(equalToConstant: 8).isActive = true

        timerLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        timerLabel.textColor = .white
        timerLabel.translatesAutoresizingMaskIntoConstraints = false
        timerLabel.widthAnchor.constraint(equalToConstant: 48).isActive = true

        configure(pauseButton, symbol: "pause.fill", description: "Pause recording", action: #selector(togglePause))
        configure(stopButton, symbol: "stop.fill", description: "Stop recording", action: #selector(stop))
        configure(closeButton, symbol: "xmark", description: "Close camera", action: #selector(closeCamera))
        stopButton.contentTintColor = .systemRed

        let stack = NSStackView(views: [dot, timerLabel, pauseButton, stopButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false

        background.addSubview(stack)
        panel.contentView = background

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor)
        ])
    }

    private func configure(_ button: NSButton, symbol: String, description: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: description)
        button.imageScaling = .scaleProportionallyDown
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.contentTintColor = .white
        button.target = self
        button.action = action
        button.toolTip = description
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 22).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    // MARK: - Presentation

    func show(attachedTo cameraFrame: NSRect, screen: NSScreen, cameraIsFullScreen: Bool) {
        layoutBar(attachedTo: cameraFrame, screen: screen, cameraIsFullScreen: cameraIsFullScreen)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
        scheduleFade()
    }

    /// Keeps the strip beside a camera window the user is dragging or resizing.
    /// Does not steal focus, reorder the panel, or reset its fade state.
    func follow(cameraFrame: NSRect, screen: NSScreen, cameraIsFullScreen: Bool) {
        layoutBar(attachedTo: cameraFrame, screen: screen, cameraIsFullScreen: cameraIsFullScreen)
    }

    private func layoutBar(attachedTo cameraFrame: NSRect, screen: NSScreen, cameraIsFullScreen: Bool) {
        panel.level = cameraIsFullScreen
            ? NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
            : NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)

        let size = panel.frame.size
        let bounds = screen.frame
        let gap: CGFloat = 12
        let inset: CGFloat = 8

        // A full-screen camera leaves no "beside" or "below"; park the strip at
        // the top centre where it is predictable and never covers the preview.
        if cameraIsFullScreen {
            panel.setFrameOrigin(NSPoint(
                x: bounds.midX - size.width / 2,
                y: bounds.maxY - size.height - gap
            ))
            return
        }

        var x = cameraFrame.midX - size.width / 2
        var y = cameraFrame.minY - size.height - gap

        if y < bounds.minY + inset {
            // No room below. Prefer above; if the camera is too tall for that,
            // park the bar beside it so it never covers the preview.
            let above = cameraFrame.maxY + gap
            if above + size.height <= bounds.maxY - inset {
                y = above
            } else {
                x = cameraFrame.minX - size.width - gap
                if x < bounds.minX + inset {
                    x = cameraFrame.maxX + gap
                }
                y = cameraFrame.midY - size.height / 2
            }
        }
        x = min(max(x, bounds.minX + inset), bounds.maxX - size.width - inset)
        y = min(max(y, bounds.minY + inset), bounds.maxY - size.height - inset)
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    func hide() {
        fadeWork?.cancel()
        panel.orderOut(nil)
    }

    func update(isRecording: Bool, isPaused: Bool, elapsed: FrameTimestamp) {
        timerLabel.stringValue = elapsed.clockString
        pauseButton.image = NSImage(
            systemSymbolName: isPaused ? "play.fill" : "pause.fill",
            accessibilityDescription: isPaused ? "Resume recording" : "Pause recording"
        )
        pauseButton.isEnabled = isRecording
        stopButton.isEnabled = isRecording
        pauseButton.alphaValue = isRecording ? 1 : 0.35
        stopButton.alphaValue = isRecording ? 1 : 0.35
    }

    // MARK: - Fading

    private func reveal() {
        fadeWork?.cancel()
        fadeWork = nil
        panel.animator().alphaValue = 1
    }

    private func scheduleFade() {
        fadeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.panel.animator().alphaValue = 0.35
        }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    // MARK: - Actions

    @objc private func togglePause() { onTogglePause?() }
    @objc private func stop() { onStop?() }
    @objc private func closeCamera() { onCloseCamera?() }
}

/// A non-activating panel that can still receive clicks for dragging and
/// resizing, but never steals focus from the app being recorded.
class CameraPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class FadingVisualEffectView: NSVisualEffectView {
    var onMouseEntered: (() -> Void)?
    var onMouseExited: (() -> Void)?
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

    override func mouseEntered(with event: NSEvent) { onMouseEntered?() }
    override func mouseExited(with event: NSEvent) { onMouseExited?() }
}
