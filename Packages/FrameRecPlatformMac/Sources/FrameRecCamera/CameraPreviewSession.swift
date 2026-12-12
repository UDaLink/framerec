import AppKit
@preconcurrency import AVFoundation
import FrameRecCore

public enum CameraPreviewError: LocalizedError {
    case noCamera
    case inputRejected(String)
    case sessionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .noCamera:
            return "No camera is available"
        case .inputRejected(let reason):
            return "The camera could not be attached: \(reason)"
        case .sessionFailed(let reason):
            return "The camera session failed: \(reason)"
        }
    }
}

/// Owns the `AVCaptureSession` behind the live camera window.
///
/// The preview is a real `AVCaptureVideoPreviewLayer`, which is the whole point
/// of this design: ScreenCaptureKit captures the composited window, so there is
/// no second encode and no post-production composite to drift out of sync.
@MainActor
public final class CameraPreviewSession: NSObject {
    public enum State: Equatable {
        case starting
        case running
        case unavailable(String)
    }

    public let previewLayer = AVCaptureVideoPreviewLayer()

    public private(set) var state: State = .starting
    public var onStateChange: ((State) -> Void)?

    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "app.framerec.camera.session", qos: .userInitiated)
    private var currentDeviceUID: String?
    private var preferredDeviceUID: String?
    private var quality: CameraQuality = .p1080
    private var mirrors = true
    private var isRunning = false
    /// True only while a window is asking for a preview. Device-connect
    /// notifications must not resurrect a camera the user closed.
    private var wantsPreview = false
    private var reconnectTimer: Timer?
    private var observers: [NSObjectProtocol] = []

    public override init() {
        super.init()
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.backgroundColor = NSColor.black.cgColor
        observeDeviceChanges()
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
        reconnectTimer?.invalidate()
    }

    // MARK: - Lifecycle

    /// Starts (or restarts) the preview. Safe to call while another start is in
    /// flight: all session work is serialised on `sessionQueue`.
    public func start(deviceUID: String?, quality: CameraQuality, mirrors: Bool) async throws {
        wantsPreview = true
        stopReconnect()
        preferredDeviceUID = deviceUID
        self.quality = quality
        self.mirrors = mirrors
        stopSession()
        setState(.starting)

        guard let device = Self.resolveDevice(uid: deviceUID) else {
            setState(.unavailable("No camera found"))
            throw CameraPreviewError.noCamera
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            setState(.unavailable("Camera unavailable"))
            throw CameraPreviewError.inputRejected(error.localizedDescription)
        }

        let preset = Self.preset(for: quality)
        let session = self.session
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                sessionQueue.async {
                    session.beginConfiguration()
                    for existing in session.inputs {
                        session.removeInput(existing)
                    }
                    session.sessionPreset = session.canSetSessionPreset(preset) ? preset : .high
                    guard session.canAddInput(input) else {
                        session.commitConfiguration()
                        continuation.resume(throwing: CameraPreviewError.inputRejected("The camera could not be attached"))
                        return
                    }
                    session.addInput(input)
                    Self.configureFrameRate(device: device, framesPerSecond: 30)
                    session.commitConfiguration()
                    session.startRunning()
                    continuation.resume()
                }
            }
        } catch {
            setState(.unavailable("Camera unavailable"))
            throw error
        }

        currentDeviceUID = device.uniqueID
        previewLayer.session = session
        applyMirroring()
        isRunning = true
        setState(.running)

        // The preview connection is created lazily by AVFoundation; a second
        // application a moment later catches the case where the first call ran
        // before the connection existed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            self?.applyMirroring()
        }
    }

    public func stop() {
        wantsPreview = false
        stopReconnect()
        stopSession()
        previewLayer.session = nil
        isRunning = false
        currentDeviceUID = nil
        setState(.unavailable("Camera off"))
    }

    public func setMirrored(_ mirrored: Bool) {
        mirrors = mirrored
        applyMirroring()
    }

    public var isPreviewing: Bool {
        if case .running = state { return true }
        return false
    }

    // MARK: - Session plumbing

    private func stopSession() {
        isRunning = false
        let session = self.session
        sessionQueue.async {
            if session.isRunning {
                session.stopRunning()
            }
        }
    }

    private func applyMirroring() {
        guard let connection = previewLayer.connection else { return }
        connection.automaticallyAdjustsVideoMirroring = false
        if connection.isVideoMirroringSupported {
            connection.isVideoMirrored = mirrors
        }
    }

    private func setState(_ newState: State) {
        state = newState
        onStateChange?(newState)
    }

    // MARK: - Devices

    private static func resolveDevice(uid: String?) -> AVCaptureDevice? {
        if let uid, let device = AVCaptureDevice(uniqueID: uid) {
            return device
        }
        if let preferred = AVCaptureDevice.default(for: .video) {
            return preferred
        }
        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera],
            mediaType: .video,
            position: .unspecified
        )
        return discovery.devices.first
    }

    private static func preset(for quality: CameraQuality) -> AVCaptureSession.Preset {
        switch quality {
        case .p720:
            return .hd1280x720
        case .p1080:
            return .hd1920x1080
        case .deviceMaximum:
            return .hd4K3840x2160
        }
    }

    nonisolated private static func configureFrameRate(device: AVCaptureDevice, framesPerSecond: Double) {
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        guard ranges.contains(where: { $0.minFrameRate <= framesPerSecond && $0.maxFrameRate >= framesPerSecond }) else {
            return
        }
        do {
            try device.lockForConfiguration()
            let duration = CMTime(value: 1, timescale: CMTimeScale(framesPerSecond))
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            device.unlockForConfiguration()
        } catch {
            NSLog("[FrameRec] Could not pin the camera frame rate: %@", error.localizedDescription)
        }
    }

    // MARK: - Disconnect and reconnect

    private func observeDeviceChanges() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: AVCaptureDevice.wasDisconnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let device = note.object as? AVCaptureDevice else { return }
            let uid = device.uniqueID
            Task { @MainActor in
                guard let self, uid == self.currentDeviceUID else { return }
                self.handleDisconnect()
            }
        })
        observers.append(center.addObserver(
            forName: AVCaptureDevice.wasConnectedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.attemptReconnectIfNeeded() }
        })
        observers.append(center.addObserver(
            forName: AVCaptureSession.runtimeErrorNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let self else { return }
            let error = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            Task { @MainActor in
                self.handleDisconnect(message: error?.localizedDescription)
            }
        })
    }

    private func handleDisconnect(message: String? = nil) {
        guard wantsPreview, isPreviewing else { return }
        stopSession()
        previewLayer.session = nil
        setState(.unavailable(message ?? "Camera unavailable"))
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard reconnectTimer == nil else { return }
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.attemptReconnectIfNeeded() }
        }
    }

    private func stopReconnect() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
    }

    private func attemptReconnectIfNeeded() {
        guard wantsPreview else { return }
        guard case .unavailable = state else {
            stopReconnect()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                try await self.start(
                    deviceUID: self.preferredDeviceUID,
                    quality: self.quality,
                    mirrors: self.mirrors
                )
                self.stopReconnect()
            } catch {
                // `start` cancels the old timer before it tries. If the device is
                // still missing, arm a fresh one so a reconnected camera is picked
                // up without the user reopening the window or restarting the app.
                self.scheduleReconnect()
            }
        }
    }
}
