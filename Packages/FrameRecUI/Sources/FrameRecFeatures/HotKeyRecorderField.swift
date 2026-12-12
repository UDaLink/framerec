import SwiftUI
import AppKit
import Carbon.HIToolbox
import FrameRecSystem

/// A field that captures the next key combination the user presses.
///
/// AppKit rather than SwiftUI because it needs raw `keyDown` with modifier flags;
/// a SwiftUI text field would fight the event for characters and dead keys.
public struct HotKeyRecorderField: NSViewRepresentable {
    @Binding private var spec: HotKeySpec
    private let onStatus: (String) -> Void

    public init(spec: Binding<HotKeySpec>, onStatus: @escaping (String) -> Void) {
        self._spec = spec
        self.onStatus = onStatus
    }

    public func makeNSView(context: Context) -> NSView {
        let view = RecorderView()
        view.onCapture = { captured in
            spec = captured
            if captured.modifiers == 0 {
                onStatus("Add ⌘, ⌥ or ⌃")
            } else {
                onStatus("Click, then press the new combination.")
            }
        }
        return view
    }

    public func updateNSView(_ view: NSView, context: Context) {
        (view as? RecorderView)?.spec = spec
    }

    final class RecorderView: NSView {
        var spec: HotKeySpec = .recordToggle {
            didSet { needsDisplay = true }
        }
        var onCapture: ((HotKeySpec) -> Void)?
        private var isRecording = false
        private var monitor: Any?

        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            let rect = bounds.insetBy(dx: 1, dy: 1)
            let path = NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6)
            (isRecording ? NSColor.controlAccentColor.withAlphaComponent(0.15) : NSColor.controlBackgroundColor).setFill()
            path.fill()
            (isRecording ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
            path.lineWidth = 1
            path.stroke()

            let text = isRecording ? "Press keys…" : spec.displayString
            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
                .foregroundColor: isRecording ? NSColor.controlAccentColor : NSColor.labelColor
            ]
            let size = text.size(withAttributes: attributes)
            let origin = NSPoint(
                x: bounds.midX - size.width / 2,
                y: bounds.midY - size.height / 2
            )
            text.draw(at: origin, withAttributes: attributes)
        }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            isRecording = true
            needsDisplay = true
            installMonitor()
        }

        override func resignFirstResponder() -> Bool {
            stopRecording()
            return super.resignFirstResponder()
        }

        override func keyDown(with event: NSEvent) {
            guard isRecording else {
                super.keyDown(with: event)
                return
            }
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return
            }
            var carbon: UInt32 = 0
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if flags.contains(.control) { carbon |= UInt32(controlKey) }
            if flags.contains(.option) { carbon |= UInt32(optionKey) }
            if flags.contains(.shift) { carbon |= UInt32(shiftKey) }
            if flags.contains(.command) { carbon |= UInt32(cmdKey) }

            let captured = HotKeySpec(keyCode: UInt32(event.keyCode), modifiers: carbon)
            stopRecording()
            onCapture?(captured)
        }

        private func installMonitor() {
            removeMonitor()
            // Catch the click-away case: if the user clicks elsewhere the field
            // must stop listening rather than swallow the next keystroke.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
                guard let self else { return event }
                if self.isRecording, event.window !== self.window {
                    self.stopRecording()
                }
                return event
            }
        }

        private func removeMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        private func stopRecording() {
            isRecording = false
            needsDisplay = true
            removeMonitor()
        }
    }
}
