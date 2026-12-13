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
    private var voiceProcessingActive = false

    public private(set) var level: Double = 0

    public init() {}

    public func start(settings: AudioSettings, handler: @escaping (AudioFrame) -> Void) throws {
        guard !isRunning else { return }
        FrameRecLog.write("mic source: start")
        self.handler = handler

        let input = engine.inputNode
        if let uid = settings.microphoneDeviceUID {
            try? selectDevice(uid: uid, on: input)
        }

        voiceProcessingActive = false
        if settings.voiceProcessingEnabled {
            do {
                try input.setVoiceProcessingEnabled(true)
                voiceProcessingActive = true
            } catch {
                // Not fatal: the raw device still records, just without AEC.
                FrameRecLog.write("voice processing unavailable: \(error.localizedDescription)")
            }
        }


        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0 else {
            throw FrameRecError.microphoneUnavailable("The selected input reports no channels")
        }

        // Voice processing is mono by design (it is a speech signal after AEC);
        // the raw device keeps its stereo image. The sink declares the matching
        // channel count before capture starts.
        let desiredChannels: AVAudioChannelCount = voiceProcessingActive ? 1 : 2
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
        FrameRecLog.write("mic source: stop requested running=\(isRunning)")
        guard isRunning else { return }
        // Invalidate before touching the engine, so a render callback already
        // in flight cannot see a half-torn-down source.
        isRunning = false
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        engine.reset()
        if voiceProcessingActive {
            // Voice processing is sticky on the input node. Leaving it on
            // changes the channel layout of the next start.
            try? engine.inputNode.setVoiceProcessingEnabled(false)
            voiceProcessingActive = false
        }
        handler = nil
        converter = nil
        targetFormat = nil
        accumulator = 0
        level = 0
    }

    // MARK: - Processing

    private func process(buffer: AVAudioPCMBuffer, time: AVAudioTime) {
        guard isRunning, let targetFormat, let converter, let handler else { return }

        // Voice processing hands back a multichannel (7-channel on macOS 27)
        // spatial buffer. AVAudioConverter silently produces unusable PCM for
        // that layout, which the AAC encoder turns into a corrupt MP4, so mono
        // downmix is done by hand and only rate conversion is left to the
        // converter.
        let canDownmix = targetFormat.channelCount == 1
            && buffer.format.commonFormat == .pcmFormatFloat32
            && buffer.format.sampleRate == targetFormat.sampleRate
            && buffer.format.channelCount > 1
        let source = canDownmix ? (Self.downmixToMono(buffer) ?? buffer) : buffer

        let converted: AVAudioPCMBuffer
        if canDownmix, source.format.sampleRate == targetFormat.sampleRate {
            // The converter was built for the device's own layout; feeding it
            // the hand-downmixed mono buffer makes it return nothing at all.
            converted = source
        } else {
            let ratio = targetFormat.sampleRate / source.format.sampleRate
            let capacity = AVAudioFrameCount(Double(source.frameLength) * ratio) + 64
            guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var consumed = false
            var error: NSError?
            converter.convert(to: output, error: &error) { _, status in
                if consumed {
                    status.pointee = .noDataNow
                    return nil
                }
                consumed = true
                status.pointee = .haveData
                return source
            }
            guard error == nil, output.frameLength > 0 else { return }
            converted = output
        }

        updateLevel(from: converted)

        let pts: CMTime
        if time.isHostTimeValid {
            pts = CMClockMakeHostTimeFromSystemUnits(time.hostTime)
        } else {
            // The tap sometimes arrives without a host time. Sampling the host
            // clock keeps mic timestamps on the same timeline as screen frames
            // (a sample-count accumulator would start at zero and be rebased to
            // a negative offset, collapsing every buffer onto the same PTS).
            pts = CMClockGetTime(CMClockGetHostTimeClock())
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

    /// Averages every channel into a new mono float buffer. Cheap enough for
    /// voice rate (48 kHz × 7 channels) and avoids the converter's channel-mix
    /// path entirely.
    static func downmixToMono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let channels = buffer.floatChannelData else { return nil }
        let frames = Int(buffer.frameLength)
        let count = Int(buffer.format.channelCount)
        guard frames > 0, count > 0,
              let mono = AVAudioPCMBuffer(
                pcmFormat: AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: buffer.format.sampleRate,
                    channels: 1,
                    interleaved: false
                )!,
                frameCapacity: buffer.frameCapacity
              ) else { return nil }
        mono.frameLength = buffer.frameLength
        guard let out = mono.floatChannelData?[0] else { return nil }
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<count { sum += channels[channel][frame] }
            out[frame] = sum / Float(count)
        }
        return mono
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

        // One timing entry describes the *whole* buffer: its duration must cover
        // every frame it holds. A duration of one sample makes consecutive mic
        // buffers overlap, which corrupts the AAC track (and the MP4 with it).
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: CMTimeValue(buffer.frameLength), timescale: CMTimeScale(asbd.mSampleRate)),
            presentationTimeStamp: presentationTime,
            decodeTimeStamp: .invalid
        )

        // Copy the PCM into a CMBlockBuffer. A non-interleaved buffer has one
        // `AudioBuffer` per channel, so both the byte count and the copy have to
        // walk the whole list — copying only the first channel produced a sample
        // buffer whose size disagreed with its sample count, and the AAC track
        // (plus the MP4 around it) came out unreadable.
        let audioBufferList = UnsafeMutableAudioBufferListPointer(
            UnsafeMutablePointer(mutating: buffer.audioBufferList)
        )
        // Size the copy from the *frame count*, not from `mDataByteSize`: a
        // non-interleaved buffer reports its capacity there, so copying that
        // many bytes pads the sample buffer past its declared sample count and
        // the AAC encoder produces a corrupt track.
        let channels = Int(buffer.format.channelCount)
        let bytesPerFrame = 4 // Float32
        let frames = Int(buffer.frameLength)
        let perBufferBytes = frames * bytesPerFrame
        let byteCount = audioBufferList.count == 1 && channels > 1
            ? perBufferBytes * channels
            : perBufferBytes * max(1, min(channels, audioBufferList.count))
        guard byteCount > 0 else { return nil }

        var blockBuffer: CMBlockBuffer?
        let blockStatus = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: byteCount,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: byteCount,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard blockStatus == kCMBlockBufferNoErr, let blockBuffer else { return nil }

        var offset = 0
        for audioBuffer in audioBufferList {
            let size = audioBufferList.count == 1
                ? byteCount
                : min(perBufferBytes, byteCount - offset)
            guard size > 0, let data = audioBuffer.mData else { continue }
            let copyStatus = CMBlockBufferReplaceDataBytes(
                with: data,
                blockBuffer: blockBuffer,
                offsetIntoDestination: offset,
                dataLength: size
            )
            guard copyStatus == kCMBlockBufferNoErr else { return nil }
            offset += size
        }

        var sampleBuffer: CMSampleBuffer?
        let createStatus = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: formatDescription,
            sampleCount: CMItemCount(buffer.frameLength),
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 0,
            sampleSizeArray: nil,
            sampleBufferOut: &sampleBuffer
        )
        guard createStatus == noErr else {
            FrameRecLog.write("mic CreateReady failed \(createStatus)")
            return nil
        }
        return sampleBuffer
    }
}
