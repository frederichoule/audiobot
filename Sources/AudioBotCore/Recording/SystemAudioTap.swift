import AudioToolbox
import AVFoundation
import CoreAudio

/// Records what other apps play, using a Core Audio process tap (macOS 14.2+).
///
/// The tap is either on chosen processes (the browser running the meeting) or global. It goes into
/// a private aggregate device, and an IO proc on that device hands the buffers to the writer.
public final class SystemAudioTap: @unchecked Sendable {
    public enum Target: Sendable {
        case global
        case processes([AudioObjectID])
    }

    private let target: Target
    private let writer: AlignedAudioWriter
    private let queue = DispatchQueue(label: "audiobot.system-audio", qos: .userInteractive)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?

    /// Also put the default output device in the aggregate, as its clock. Off by default: on
    /// macOS 27 that aggregate goes silent as soon as mic echo cancellation is on, while an
    /// aggregate holding only the tap records in both cases.
    private let withOutputDevice: Bool

    public init(target: Target, writer: AlignedAudioWriter, withOutputDevice: Bool = false) {
        self.target = target
        self.writer = writer
        self.withOutputDevice = withOutputDevice
    }

    public func start() throws {
        let description: CATapDescription
        switch target {
        case .global:
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        case .processes(let ids):
            description = CATapDescription(stereoMixdownOfProcesses: ids)
        }
        description.uuid = UUID()
        description.name = "AudioBot meeting tap"
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        try checkOSStatus(AudioHardwareCreateProcessTap(description, &tap), "Create process tap")
        tapID = tap

        var asbd = try CoreAudioProperty.scalar(tapID, kAudioTapPropertyFormat, initial: AudioStreamBasicDescription())
        guard let format = AVAudioFormat(streamDescription: &asbd) else {
            throw AudioBotError("Unsupported tap format")
        }

        var aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "AudioBot Tap",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        if withOutputDevice {
            let outputUID = try AudioProcesses.defaultOutputDeviceUID()
            aggregate[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggregate[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
        }
        var aggregateDevice = AudioObjectID(kAudioObjectUnknown)
        try checkOSStatus(AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &aggregateDevice),
                          "Create aggregate device")
        aggregateID = aggregateDevice

        let writer = self.writer
        try checkOSStatus(AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { _, inputData, inputTime, _, _ in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: inputData, deallocator: nil) else { return }
            let time = inputTime.pointee
            let hostValid = time.mFlags.contains(.hostTimeValid)
            writer.write(buffer, hostTime: hostValid ? time.mHostTime : nil, channelMode: .average)
        }, "Create IO proc")
        try checkOSStatus(AudioDeviceStart(aggregateID, procID), "Start aggregate device")
    }

    public func stop() {
        if aggregateID != kAudioObjectUnknown {
            AudioDeviceStop(aggregateID, procID)
            if let procID { AudioDeviceDestroyIOProcID(aggregateID, procID) }
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
            procID = nil
        }
        if tapID != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tapID)
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    deinit { stop() }
}
