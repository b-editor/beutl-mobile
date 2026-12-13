import AudioToolbox
import AVFoundation
import Testing
@preconcurrency import WebRTC
@testable import BeutlMobile

/// WebRTC's side of ``PlaybackOnlyAudioDevice``: it only hands out silence and records nothing.
private final class SilentDelegate: NSObject, RTCAudioDeviceDelegate, @unchecked Sendable {
    let deliverRecordedData: RTCAudioDeviceDeliverRecordedDataBlock = { _, _, _, _, _, _, _ in noErr }
    let getPlayoutData: RTCAudioDeviceGetPlayoutDataBlock = { _, _, _, _, data in
        for buffer in UnsafeMutableAudioBufferListPointer(data) {
            if let bytes = buffer.mData { memset(bytes, 0, Int(buffer.mDataByteSize)) }
        }
        return noErr
    }
    let preferredInputSampleRate = 48_000.0
    let preferredInputIOBufferDuration: TimeInterval = 0.01
    let preferredOutputSampleRate = 48_000.0
    let preferredOutputIOBufferDuration: TimeInterval = 0.01

    func notifyAudioInputParametersChange() {}
    func notifyAudioOutputParametersChange() {}
    func notifyAudioInputInterrupted() {}
    func notifyAudioOutputInterrupted() {}
    func dispatchAsync(_ block: @escaping () -> Void) { block() }
    func dispatchSync(_ block: @escaping () -> Void) { block() }
}

/// The preview's audio device must play without ever opening the microphone (#52).
@Suite(.serialized)
struct PlaybackOnlyAudioDeviceTests {
    @Test func turnsDownEveryRequestToRecord() {
        let device = PlaybackOnlyAudioDevice()
        #expect(device.initialize(with: SilentDelegate()))

        #expect(!device.initializeRecording())
        #expect(!device.startRecording())
        #expect(!device.isRecordingInitialized)
        #expect(!device.isRecording)
        #expect(device.terminateDevice())
    }

    @Test func playsInThePlaybackCategoryWithItsInputOff() {
        let device = PlaybackOnlyAudioDevice()
        #expect(device.initialize(with: SilentDelegate()))

        #expect(device.initializePlayout())

        let session = AVAudioSession.sharedInstance()
        #expect(session.category == .playback)
        #expect(session.mode == .default)
        #expect(session.categoryOptions.contains(.mixWithOthers))
        #expect(!device.isInputEnabled)
        #expect(device.terminateDevice())
    }

    @Test func playsAgainAfterAStopWithoutAnotherInitialization() {
        let device = PlaybackOnlyAudioDevice()
        #expect(device.initialize(with: SilentDelegate()))
        #expect(device.initializePlayout())

        #expect(device.startPlayout())
        #expect(device.stopPlayout())
        // WebRTC's module starts the device again without initializing playout a second time.
        #expect(device.startPlayout())

        #expect(device.isPlaying)
        #expect(device.terminateDevice())
        #expect(!device.isPlaying)
    }
}
