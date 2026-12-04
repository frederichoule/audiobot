import AVFoundation

public enum AudioEncoder {
    /// Converts a PCM recording to AAC in an .m4a file (about 15 MB per hour at 32 kbps).
    public static func encodeAAC(input: URL, output: URL, bitRate: Int = 32_000) throws {
        let source = try AVAudioFile(forReading: input)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: source.fileFormat.sampleRate,
            AVNumberOfChannelsKey: source.fileFormat.channelCount,
            AVEncoderBitRateKey: bitRate,
        ]
        try? FileManager.default.removeItem(at: output)
        let destination = try AVAudioFile(forWriting: output, settings: settings,
                                          commonFormat: .pcmFormatFloat32, interleaved: false)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: source.processingFormat, frameCapacity: 32_768) else {
            throw AudioBotError("Could not allocate audio buffer")
        }
        while source.framePosition < source.length {
            try source.read(into: buffer)
            if buffer.frameLength == 0 { break }
            try destination.write(from: buffer)
        }
        destination.close()
    }
}
