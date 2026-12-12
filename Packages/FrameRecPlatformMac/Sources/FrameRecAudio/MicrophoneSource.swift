import Foundation
import AVFoundation
import AudioToolbox
import CoreAudio
import CoreMedia
import FrameRecCore

/// Microphone capture with optional voice processing.
///
/// Voice processing is one switch for three features — echo cancellation,
/// automatic gain and noise suppression — because macOS exposes them as a single
/// IO unit (`kAudioUnitSubType_VoiceProcessingIO`). It is deliberately opt-out:
/// it is right for narration and wrong for music, and pretending otherwise would
/// quietly damage half the recordings people make.
public final class MicrophoneSource: AudioFrameSource {
    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private var handler: ((AudioFrame) -> Void)?
    private var targetFormat: AVAudioFormat?
    private var accumulator: AVAudioFramePosition = 0
    private var isRunning = false

    public private(set) var level: Double = 0

    public init() {}

    public func start(settings: AudioSettings, handler: @escaping (AudioFrame) -> Void) throws {
        guard !isRunning else { return }
        self.handler = handler

        let input = engine.inputNode
        if let uid = settings.microphoneDeviceUID {
            try? selectDevice(uid: uid, on: input)
        }

        if settings.voiceProcessingEnabled {
            do {
                try input.setVoiceProcessingEnabled(true)
            } catch {
                // Not fatal: the raw device still records, just without AEC.
                NSLog("[FrameRec] Voice processing unavailable: %@", error.localizedDescription)
            }
        }

        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0 else {
            throw FrameRecError.microphoneUnavailable("The selected input reports no channels")
        }

        let desiredChannels: AVAudioChannelCount = settings.voiceProcessingEnabled ? 1 : min(2, inputFormat.channelCount)
        guard let target = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(settings.sampleRate),
            channels: desiredChannels,
            interleaved: false
        ) else {
            throw FrameRecError.microphoneUnavailable("Could not build the target audio format")
        }
        targetFormat = target
        converter = AVAudioConverter(from: inputFormat, to: target)

        input.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { [weak self] buffer, time in
            self?.process(buffer: buffer, time: time)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw FrameRecError.microphoneUnavailable(error.localizedDescription)
        }
        isRunning = true
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        handler = nil
        converter = nil
        level = 0
    }

    // MARK: - Processing

    private func process(buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        guard let targetFormat, let converter, let handler else { return }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }

        var consumed = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, converted.frameLength > 0 else { return }

        updateLevel(from: converted)

        let pts: CMTime
        if time.isHostTimeValid {
            pts = CMClockMakeHostTimeFromSystemUnits(time.hostTime)
        } else {
            pts = CMTime(value: accumulator, timescale: CMTimeScale(targetFormat.sampleRate))
        }
        accumulator += AVAudioFramePosition(converted.frameLength)

        guard let sampleBuffer = Self.makeSampleBuffer(from: converted, presentationTime: pts) else { return }

        handler(
            AudioFrame(
                timing: FrameTimestamp(seconds: CMTimeGetSeconds(pts)),
                track: .microphone,
                sampleRate: Int(targetFormat.sampleRate),
                channelCount: Int(targetFormat.channelCount),
                buffer: OpaqueSampleBuffer(sampleBuffer)
            )
        )
    }

    private func updateLevel(from buffer: AVAudioPCMBuffer) {
        guard let channel = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        var sum: Float = 0
        for index in 0..<count {
            let sample = channel[index]
            sum += sample * sample
        }
        let rms = sqrt(sum / Float(count))
        // One-pole smoothing so the meter moves like a VU meter, not like noise.
        let instant = Double(min(1, max(0, rms * 4)))
        level = level + (instant - level) * 0.25
    }

    // MARK: - Device selection

    /// Routes the engine's input unit to a specific device by UID.
    private func selectDevice(uid: String, on input: AVAudioInputNode) throws {
        guard let deviceID = Self.audioDeviceID(forUID: uid), let audioUnit = input.audioUnit else { return }
        var mutableID = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &mutableID,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status != noErr {
            throw FrameRecError.microphoneUnavailable("Could not select microphone (OSStatus \(status))")
        }
    }

    static func audioDeviceID(forUID uid: String) -> AudioDeviceID? {
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfUID = uid as CFString
        let status = withUnsafeMutablePointer(to: &cfUID) { pointer in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                pointer,
                &size,
                &deviceID
            )
        }
        return status == noErr && deviceID != 0 ? deviceID : nil
    }

    // MARK: - Sample buffer bridging

    /// Wraps PCM in a `CMSampleBuffer` so it goes through exactly the same
    /// retiming and append path as system audio.
    static func makeSampleBuffer(from buffer: AVAudioPCMBuffer, presentationTime: CMTime) -> CMSampleBuffer? {
        var asbd = buffer.format.streamDescription.pointee
        var formatDescription: CMAudioFormatDescription?
        let formatStatus = CMAudioFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            asbd: &asbd,
            layoutSize: 0,
            layout: nil,
            magicCookieSize: 0,
            magicCookie: nil,
            extensions: nil,
            formatDescriptionOut: &formatDescription
        )
        guard formatStatus == noErr, let formatDescription else { return nil }

        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: CMTimeScale(asbd.mSampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )

        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreate(
            allocator: kCFAllocatorDefault,
            dataBuffer: nil,
            dataReady: false,
            makeDataReadyCallback: nil,
            refcon: nil,
            formatDescription: formatDescription,
            sampleCount: CMItemCount(buffer.frameLength),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr, let sampleBuffer else { return nil }

        let dataStatus = CMSampleBufferSetDataBufferFromAudioBufferList(
            sampleBuffer,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: 0,
            bufferList: buffer.audioBufferList
        )
        return dataStatus == noErr ? sampleBuffer : nil
    }
}
