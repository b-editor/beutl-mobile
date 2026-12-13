import AudioToolbox
import AVFoundation
@preconcurrency import WebRTC

/// WebRTC's audio device for the preview: it plays the stream's audio and never records.
///
/// WebRTC's built-in device is a voice-processing unit in the `playAndRecord` category. It turns its input on as soon
/// as the peer plays any audio, even from a receive-only transceiver, so iOS shows the microphone in use and routes
/// sound as a call. This device plays through a plain output unit in the `playback` category, mixed with other apps'
/// audio, and turns down every request to record.
///
/// WebRTC calls it on its audio device thread, and the output unit calls ``render`` on its I/O thread.
final class PlaybackOnlyAudioDevice: NSObject, RTCAudioDevice, @unchecked Sendable {
    /// The audio session the device plays in.
    struct SessionSetup: Equatable {
        let category: AVAudioSession.Category
        let mode: AVAudioSession.Mode
        let options: AVAudioSession.CategoryOptions
    }

    static let session = SessionSetup(category: .playback, mode: .default, options: [.mixWithOthers])
    /// The format WebRTC hands over: 16-bit mono PCM at 48 kHz, as its built-in device uses. The output unit converts
    /// it to the hardware's rate.
    static let sampleRate = 48_000.0
    static let channels = 1

    private var delegate: (any RTCAudioDeviceDelegate)?
    private var getPlayoutData: RTCAudioDeviceGetPlayoutDataBlock?
    private var unit: AudioUnit?
    private var interruptions: (any NSObjectProtocol)?

    private(set) var isInitialized = false
    private(set) var isPlayoutInitialized = false
    private(set) var isPlaying = false
    var isRecordingInitialized: Bool { false }
    var isRecording: Bool { false }

    var deviceInputSampleRate: Double { Self.sampleRate }
    var inputIOBufferDuration: TimeInterval { 0.01 }
    var inputNumberOfChannels: Int { 1 }
    var inputLatency: TimeInterval { 0 }
    var deviceOutputSampleRate: Double { Self.sampleRate }
    var outputIOBufferDuration: TimeInterval { 0.01 }
    var outputNumberOfChannels: Int { Self.channels }
    var outputLatency: TimeInterval { AVAudioSession.sharedInstance().outputLatency }

    /// Whether the output unit's input is on, for the tests: it must never be.
    var isInputEnabled: Bool {
        guard let unit else { return false }
        var enabled: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        AudioUnitGetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enabled, &size)
        return enabled != 0
    }

    func initialize(with delegate: any RTCAudioDeviceDelegate) -> Bool {
        self.delegate = delegate
        getPlayoutData = delegate.getPlayoutData
        isInitialized = true
        return true
    }

    func terminateDevice() -> Bool {
        _ = stopPlayout()
        disposeUnit()
        getPlayoutData = nil
        delegate = nil
        isInitialized = false
        return true
    }

    func initializePlayout() -> Bool {
        guard isInitialized else { return false }
        if isPlayoutInitialized { return true }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(Self.session.category, mode: Self.session.mode, options: Self.session.options)
        } catch {
            return false
        }
        guard makeUnit() else { return false }
        isPlayoutInitialized = true
        observeInterruptions()
        return true
    }

    func startPlayout() -> Bool {
        guard isPlayoutInitialized, let unit else { return false }
        if isPlaying { return true }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            return false
        }
        guard AudioOutputUnitStart(unit) == noErr else { return false }
        isPlaying = true
        return true
    }

    func stopPlayout() -> Bool {
        guard isPlaying, let unit else { return true }
        AudioOutputUnitStop(unit)
        isPlaying = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        return true
    }

    func initializeRecording() -> Bool { false }
    func startRecording() -> Bool { false }
    func stopRecording() -> Bool { true }

    /// A RemoteIO unit with its input left off, fed 16-bit mono PCM by ``render``.
    private func makeUnit() -> Bool {
        var description = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_RemoteIO,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &description) else { return false }
        var made: AudioUnit?
        guard AudioComponentInstanceNew(component, &made) == noErr, let made else { return false }
        unit = made

        var input: UInt32 = 0
        var format = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: UInt32(2 * Self.channels), mFramesPerPacket: 1,
            mBytesPerFrame: UInt32(2 * Self.channels), mChannelsPerFrame: UInt32(Self.channels),
            mBitsPerChannel: 16, mReserved: 0)
        var callback = AURenderCallbackStruct(
            inputProc: { refCon, flags, timestamp, bus, frames, data in
                Unmanaged<PlaybackOnlyAudioDevice>.fromOpaque(refCon).takeUnretainedValue()
                    .render(flags: flags, timestamp: timestamp, bus: bus, frames: frames, data: data)
            },
            inputProcRefCon: Unmanaged.passUnretained(self).toOpaque())
        let configured =
            AudioUnitSetProperty(
                made, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &input,
                UInt32(MemoryLayout<UInt32>.size)) == noErr
            && AudioUnitSetProperty(
                made, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size)) == noErr
            && AudioUnitSetProperty(
                made, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
                UInt32(MemoryLayout<AURenderCallbackStruct>.size)) == noErr
            && AudioUnitInitialize(made) == noErr
        if !configured { disposeUnit() }
        return configured
    }

    private func disposeUnit() {
        if let interruptions { NotificationCenter.default.removeObserver(interruptions) }
        interruptions = nil
        if let unit {
            AudioOutputUnitStop(unit)
            AudioUnitUninitialize(unit)
            AudioComponentInstanceDispose(unit)
        }
        unit = nil
        isPlaying = false
        isPlayoutInitialized = false
    }

    private func render(
        flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>, timestamp: UnsafePointer<AudioTimeStamp>,
        bus: UInt32, frames: UInt32, data: UnsafeMutablePointer<AudioBufferList>?
    ) -> OSStatus {
        guard let data else { return noErr }
        guard let getPlayoutData else {
            for buffer in UnsafeMutableAudioBufferListPointer(data) {
                if let bytes = buffer.mData { memset(bytes, 0, Int(buffer.mDataByteSize)) }
            }
            flags.pointee.insert(.unitRenderAction_OutputIsSilence)
            return noErr
        }
        return getPlayoutData(flags, timestamp, Int(bus), frames, data)
    }

    /// Starts the unit again after a call or another app's audio interrupted it, on WebRTC's audio device thread.
    private func observeInterruptions() {
        interruptions = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification, object: nil, queue: nil
        ) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                AVAudioSession.InterruptionType(rawValue: raw) == .ended
            else { return }
            self?.delegate?.dispatchAsync {
                guard let self, self.isPlaying, let unit = self.unit else { return }
                try? AVAudioSession.sharedInstance().setActive(true)
                AudioOutputUnitStart(unit)
            }
        }
    }
}
