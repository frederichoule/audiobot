import AVFoundation

/// Records the microphone. With voice processing on, macOS cancels the echo of whatever is
/// playing through the speakers, so remote voices don't leak into "your" track.
public final class MicRecorder: @unchecked Sendable {
    private var engine = AVAudioEngine()
    private let writer: AlignedAudioWriter
    private let wantsVoiceProcessing: Bool
    /// Whether echo cancellation is actually running (it is turned off if it fails to start).
    public private(set) var voiceProcessingActive = false

    public init(writer: AlignedAudioWriter, voiceProcessing: Bool) {
        self.writer = writer
        self.wantsVoiceProcessing = voiceProcessing
    }

    public func start() throws {
        if wantsVoiceProcessing {
            do {
                try start(voiceProcessing: true)
                voiceProcessingActive = true
                return
            } catch {
                Log.warn("Echo cancellation failed to start (\(error.localizedDescription)). Recording the mic without it.")
                engine.inputNode.removeTap(onBus: 0)
                engine.stop()
                engine = AVAudioEngine()
            }
        }
        try start(voiceProcessing: false)
    }

    private func start(voiceProcessing: Bool) throws {
        let input = engine.inputNode
        if voiceProcessing {
            // The output node must be switched first: enabling it on the input alone makes the
            // engine fail to initialize its output (-10875) on macOS 27.
            try engine.outputNode.setVoiceProcessingEnabled(true)
            try input.setVoiceProcessingEnabled(true)
            // Don't turn down the meeting audio while we record.
            input.voiceProcessingOtherAudioDuckingConfiguration =
                AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        }
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioBotError("No microphone input available (format \(format))")
        }
        let writer = self.writer
        // With voice processing the input has several channels; the cleaned voice is channel 0.
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, when in
            writer.write(buffer, hostTime: when.isHostTimeValid ? when.hostTime : nil, channelMode: .first)
        }
        engine.prepare()
        try engine.start()
    }

    public func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
