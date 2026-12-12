import AppKit

/// The 3-2-1 countdown. Large, centred, and excluded from capture so it never
/// leaks into the first frames of the take it is counting into.
@MainActor
final class CountdownOverlay {
    private var window: NSPanel?
    private var numberLabel: NSTextField?
    private var subtitleLabel: NSTextField?

    func run(seconds: Int) async {
        guard seconds > 0 else { return }
        show(seconds: seconds)
        for remaining in stride(from: seconds, through: 1, by: -1) {
            numberLabel?.stringValue = "\(remaining)"
            // A scale pop on each tick; cheap enough to be free at this cadence.
            if let label = numberLabel {
                let animation = CABasicAnimation(keyPath: "transform.scale")
                animation.fromValue = 1.18
                animation.toValue = 1.0
                animation.duration = 0.28
                label.layer?.add(animation, forKey: "pop")
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        hide()
    }

    private func show(seconds: Int) {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 200),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.sharingType = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.ignoresMouseEvents = true

        let container = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 240, height: 200))
        container.material = .hudWindow
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = 24
        container.layer?.masksToBounds = true

        let number = NSTextField(labelWithString: "\(seconds)")
        number.font = NSFont.monospacedDigitSystemFont(ofSize: 96, weight: .bold)
        number.textColor = .white
        number.alignment = .center
        number.frame = NSRect(x: 0, y: 44, width: 240, height: 110)
        number.wantsLayer = true

        let subtitle = NSTextField(labelWithString: L("Recording starts in"))
        subtitle.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        subtitle.textColor = NSColor.white.withAlphaComponent(0.6)
        subtitle.alignment = .center
        subtitle.frame = NSRect(x: 0, y: 26, width: 240, height: 16)

        container.addSubview(number)
        container.addSubview(subtitle)
        panel.contentView = container

        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(
                x: frame.midX - 120,
                y: frame.midY - 100
            ))
        }
        panel.orderFrontRegardless()

        window = panel
        numberLabel = number
        subtitleLabel = subtitle
    }

    private func hide() {
        window?.orderOut(nil)
        window = nil
        numberLabel = nil
        subtitleLabel = nil
    }
}
