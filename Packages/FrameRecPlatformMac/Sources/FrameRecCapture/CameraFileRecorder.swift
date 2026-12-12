import Foundation
@preconcurrency import AVFoundation
import FrameRecCore

/// Records the camera to its own file, in parallel with the screen.
///
/// The bubble is composed later, not during capture. That keeps the recording
/// pipeline to a single video encode, which is the difference between a recorder
/// that idles at 6 % CPU and one that fights the machine, and it lets the user
/// move, resize or remove the bubble after the fact.
public final class CameraFileRecorder: NSObject, CameraRecorder, AVCaptureFileOutputRecordingDelegate {
    private let session = AVCaptureSession()
    private let output = AVCaptureMovieFileOutput()
    private var outputURL: URL?
    private var finishContinuation: CheckedContinuation<Void, Never>?
    private var pixelSize = PixelSize(width: 1280, height: 720)
    private var startOffset: FrameTimestamp = .zero
    private var startedAt: Date?

    public override init() {
        super.init()
    }

    public func start(settings: CameraSettings, outputURL: URL) async throws -> CameraTrackInfo {
        guard !session.isRunning else {
            throw FrameRecError.cameraUnavailable("A camera session is already running")
        }

        let device: AVCaptureDevice?
        if let uid = settings.deviceUID {
            device = AVCaptureDevice(uniqueID: uid)
        } else {
            device = AVCaptureDevice.default(for: .video)
        }
        guard let device else {
            throw FrameRecError.cameraUnavailable("No camera is available")
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: device)
        } catch {
            throw FrameRecError.cameraUnavailable(error.localizedDescription)
        }

        session.beginConfiguration()
        session.sessionPreset = .hd1280x720
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw FrameRecError.cameraUnavailable("The camera could not be attached")
        }
        session.addInput(input)
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            throw FrameRecError.cameraUnavailable("The camera writer could not be attached")
        }
        session.addOutput(output)
        session.commitConfiguration()

        if let connection = output.connection(with: .video), connection.isVideoMirroringSupported {
            connection.isVideoMirrored = true
        }

        // `session` is handed to a background queue on purpose: `startRunning()` blocks
        // for hundreds of milliseconds and must not run on the main thread.
        nonisolated(unsafe) let session = self.session
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                session.startRunning()
                continuation.resume()
            }
        }

        try? FileManager.default.removeItem(at: outputURL)
        self.outputURL = outputURL
        startedAt = Date()
        output.startRecording(to: outputURL, recordingDelegate: self)

        return CameraTrackInfo(
            url: outputURL,
            pixelSize: pixelSize,
            duration: .zero,
            startOffset: startOffset
        )
    }

    public func stop() async -> CameraTrackInfo? {
        guard session.isRunning else { return nil }

        if output.isRecording {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                finishContinuation = continuation
                output.stopRecording()
            }
        }

        session.stopRunning()

        guard let outputURL, FileManager.default.fileExists(atPath: outputURL.path) else { return nil }
        let asset = AVURLAsset(url: outputURL)
        let loadedDuration = (try? await asset.load(.duration)) ?? .zero
        let duration = FrameTimestamp(seconds: CMTimeGetSeconds(loadedDuration))
        if let track = try? await asset.loadTracks(withMediaType: .video).first {
            let naturalSize = (try? await track.load(.naturalSize)) ?? .zero
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let size = naturalSize.applying(transform)
            pixelSize = PixelSize(width: Int(abs(size.width)), height: Int(abs(size.height)))
        }

        let info = CameraTrackInfo(
            url: outputURL,
            pixelSize: pixelSize,
            duration: duration,
            startOffset: startOffset
        )
        self.outputURL = nil
        return info
    }

    // MARK: - AVCaptureFileOutputRecordingDelegate

    public func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        if let error {
            NSLog("[FrameRec] Camera recording finished with error: %@", error.localizedDescription)
        }
        finishContinuation?.resume()
        finishContinuation = nil
    }
}
