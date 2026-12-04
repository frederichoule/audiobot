import AudioToolbox
import CoreAudio
import Foundation

/// A process that Core Audio knows about (it has used audio input or output).
public struct AudioProcess: Sendable, Equatable {
    public let objectID: AudioObjectID
    public let pid: pid_t
    public let bundleID: String?
    public let isRunningInput: Bool
    public let isRunningOutput: Bool
}

public enum AudioProcesses {
    public static func all() throws -> [AudioProcess] {
        let ids = try CoreAudioProperty.array(AudioObjectID(kAudioObjectSystemObject),
                                              kAudioHardwarePropertyProcessObjectList, of: AudioObjectID.self)
        return ids.compactMap { id in
            guard let pid = try? CoreAudioProperty.scalar(id, kAudioProcessPropertyPID, initial: pid_t(0)) else { return nil }
            let bundle = try? CoreAudioProperty.string(id, kAudioProcessPropertyBundleID)
            let input = (try? CoreAudioProperty.scalar(id, kAudioProcessPropertyIsRunningInput, initial: UInt32(0))) ?? 0
            let output = (try? CoreAudioProperty.scalar(id, kAudioProcessPropertyIsRunningOutput, initial: UInt32(0))) ?? 0
            return AudioProcess(objectID: id, pid: pid, bundleID: bundle ?? nil,
                                isRunningInput: input != 0, isRunningOutput: output != 0)
        }
    }

    /// Processes whose bundle ID is `prefix` or starts with `prefix.`.
    /// Browsers play audio from helper processes (com.google.Chrome.helper, ...), which this catches.
    public static func matching(bundlePrefix prefix: String) throws -> [AudioProcess] {
        try all().filter { p in
            guard let id = p.bundleID else { return false }
            return id == prefix || id.hasPrefix(prefix + ".")
        }
    }

    public static func defaultOutputDeviceUID() throws -> String {
        let device = try CoreAudioProperty.scalar(AudioObjectID(kAudioObjectSystemObject),
                                                  kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                  initial: AudioObjectID(kAudioObjectUnknown))
        guard let uid = try CoreAudioProperty.string(device, kAudioDevicePropertyDeviceUID) else {
            throw AudioBotError("Default output device has no UID")
        }
        return uid
    }
}

enum CoreAudioProperty {
    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func array<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, of _: T.Type) throws -> [T] {
        var addr = address(selector)
        var size: UInt32 = 0
        try checkOSStatus(AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size), "property size")
        let count = Int(size) / MemoryLayout<T>.stride
        guard count > 0 else { return [] }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        try checkOSStatus(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, raw), "property data")
        let typed = raw.bindMemory(to: T.self, capacity: count)
        return Array(UnsafeBufferPointer(start: typed, count: Int(size) / MemoryLayout<T>.stride))
    }

    static func scalar<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, initial: T) throws -> T {
        var addr = address(selector)
        var value = initial
        var size = UInt32(MemoryLayout<T>.size)
        let status = withUnsafeMutableBytes(of: &value) { raw in
            AudioObjectGetPropertyData(object, &addr, 0, nil, &size, raw.baseAddress!)
        }
        try checkOSStatus(status, "property value")
        return value
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String? {
        var addr = address(selector)
        var ref: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try checkOSStatus(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ref), "property string")
        return ref?.takeRetainedValue() as String?
    }
}
