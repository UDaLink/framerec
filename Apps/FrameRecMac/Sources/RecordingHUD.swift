import AppKit
import FrameRecCore

/// The live overlay shown while recording.
///
/// Three constraints shaped this: it must never appear in the recording
/// (`sharingType = .none` + ScreenCaptureKit honours it), it must not steal
/// focus from the app being recorded (`nonactivatingPanel`), and it must stay
/// cheap — a 4 Hz label update, not a per-frame SwiftUI invalidation.
@MainActor
final class RecordingHUD {
    private let panel: NSPanel
    private let dot = NSView()
    private let timerLabel = NSTextField(labelWithString: "00:00")
    private let statusLabel = NSTextField(labelWithString: L("Recording"))
    private let detailLabel = NSTextField(labelWithString: "")
    private let pauseButton = NSButton()
    private let stopButton = NSButton()
    private var refreshTimer: Timer?
    private var pendingHide: DispatchWorkItem?

    var onPauseResume: (() -> Void)?
    var onStop: (() -> Void)?

    private var isPaused = false

    init() {
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 248, height: 92),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        // The one line that keeps the HUD out of the file it is describing.
        panel.sharingType = .none
        panel.ignoresMouseEvents = false
        buildContent()
    }

    // MARK: - Visibility

    func show() {
        cancelPendingHide()
        positionOnActiveScreen()
        panel.orderFrontRegardless()
        startRefresh()
    }

    func hide() {
        stopRefresh()
        panel.orderOut(nil)
    }

    func update(state: RecordingState, statistics: RecordingStats, elapsed: FrameTimestamp) {
        isPaused = state == .paused
        timerLabel.stringValue = elapsed.clockString
        switch state {
        case .paused:
            statusLabel.stringValue = L("Paused")
            pauseButton.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: L("Resume"))
        case .recording:
            statusLabel.stringValue = L("Recording")
            pauseButton.image = NSImage(systemSymbolName: "pause.fill", accessibilityDescription: L("Pause"))
        case .stopping, .finalizing:
            statusLabel.stringValue = L("Writing file…")
        default:
            statusLabel.stringValue = L("Starting…")
        }
        dot.layer?.opacity = isPaused ? 0.35 : 1
        detailLabel.stringValue = detail(for: statistics)
    }

    func showComposing(progress: Double) {
        cancelPendingHide()
        isPaused = true
        statusLabel.stringValue = L("Cursor pass")
        detailLabel.stringValue = String(format: L("%d%% — you can start a new take"), Int(progress * 100))
        pauseButton.isHidden = true
        stopButton.isHidden = true
        dot.layer?.opacity = 0.35
        panel.orderFrontRegardless()
    }

    func showSaved(url: URL) {
        isPaused = true
        statusLabel.stringValue = L("Saved")
        detailLabel.stringValue = url.lastPathComponent
        pauseButton.isHidden = true
        stopButton.isHidden = true
        dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
        panel.orderFrontRegardless()
        scheduleHide(after: 2.4)
    }

    func showError(_ message: String) {
        cancelPendingHide()
        statusLabel.stringValue = L("Failed")
        detailLabel.stringValue = message
        dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
        panel.orderFrontRegardless()
        scheduleHide(after: 4)
    }

    private func scheduleHide(after seconds: TimeInterval) {
        cancelPendingHide()
        let work = DispatchWorkItem { [weak self] in
            self?.hide()
            self?.resetChrome()
        }
        pendingHide = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func cancelPendingHide() {
        pendingHide?.cancel()
        pendingHide = nil
    }

    private func resetChrome() {
        pauseButton.isHidden = false
        stopButton.isHidden = false
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        panel.alphaValue = 1
    }

    // MARK: - Refresh loop

    private func startRefresh() {
        guard refreshTimer == nil else { return }
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let env = AppEnvironment.shared
                self.update(state: env.state, statistics: env.statistics, elapsed: env.elapsed)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        refreshTimer = timer
    }

    private func stopRefresh() {
        refreshTimer?.invalidate()
        refreshTimer = nil
    }

    private func detail(for statistics: RecordingStats) -> String {
        guard let config = AppEnvironment.shared.coordinator?.preparation else {
            return L("Preparing…")
        }
        let size = config.pixelSize
        let mbps = statistics.averageBitrate / 1_000_000
        var parts = ["\(size)"]
        if mbps >= 0.1 { parts.append(String(format: "%.1f Mbps", mbps)) }
        if statistics.droppedFrames > 0 {
            parts.append("\(statistics.droppedFrames) " + L("dropped"))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - Layout

    private func buildContent() {
        let effect = NSVisualEffectView()
        effect.material = .hudWindow
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.layer?.borderWidth = 0.5
        effect.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        panel.contentView = effect

        dot.wantsLayer = true
        dot.layer?.backgroundColor = NSColor.systemRed.cgColor
        dot.layer?.cornerRadius = 4
        dot.translatesAutoresizingMaskIntoConstraints = false

        timerLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 17, weight: .semibold)
        timerLabel.textColor = .labelColor
        timerLabel.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = NSColor.secondaryLabelColor
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        detailLabel.font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        detailLabel.textColor = NSColor.tertiaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.translatesAutoresizingMaskIntoConstraints = false

        configure(pauseButton, symbol: "pause.fill", tooltip: L("Pause"), action: #selector(togglePause))
        configure(stopButton, symbol: "stop.fill", tooltip: L("Stop"), action: #selector(stop))
        stopButton.contentTintColor = NSColor.systemRed

        [dot, timerLabel, statusLabel, detailLabel, pauseButton, stopButton].forEach { effect.addSubview($0) }

        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
            dot.topAnchor.constraint(equalTo: effect.topAnchor, constant: 16),
            dot.widthAnchor.constraint(equalToConstant: 8),
            dot.heightAnchor.constraint(equalToConstant: 8),

            timerLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 8),
            timerLabel.centerYAnchor.constraint(equalTo: dot.centerYAnchor),

            statusLabel.leadingAnchor.constraint(equalTo: timerLabel.leadingAnchor),
            statusLabel.topAnchor.constraint(equalTo: timerLabel.bottomAnchor, constant: 1),

            detailLabel.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 16),
            detailLabel.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -58),
            detailLabel.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -14),

            stopButton.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -12),
            stopButton.centerYAnchor.constraint(equalTo: effect.centerYAnchor),
            stopButton.widthAnchor.constraint(equalToConstant: 30),
            stopButton.heightAnchor.constraint(equalToConstant: 30),

            pauseButton.trailingAnchor.constraint(equalTo: stopButton.leadingAnchor, constant: -4),
            pauseButton.centerYAnchor.constraint(equalTo: stopButton.centerYAnchor),
            pauseButton.widthAnchor.constraint(equalToConstant: 30),
            pauseButton.heightAnchor.constraint(equalToConstant: 30)
        ])
    }

    private func configure(_ button: NSButton, symbol: String, tooltip: String, action: Selector) {
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tooltip)
        button.imagePosition = .imageOnly
        button.contentTintColor = NSColor.labelColor
        button.toolTip = tooltip
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        button.layer?.cornerRadius = 15
    }

    private func positionOnActiveScreen() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        let origin = NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.minY + 28
        )
        panel.setFrameOrigin(origin)
    }

    // MARK: - Actions

    @objc private func togglePause() { onPauseResume?() }
    @objc private func stop() { onStop?() }
}
