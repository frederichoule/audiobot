import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Saves a JPEG of one display about once per second, named by its offset from the session start.
///
/// Saves a screenshot at most every `interval` seconds, and only when `shouldSave` agrees (the
/// recording asks for screenshots only while others in the meeting talk: they are only used to see
/// who is speaking). ScreenCaptureKit only delivers a frame when the screen changed, so while
/// screenshots are being taken, the newest one at or before a moment is what the screen showed.
public final class ScreenSampler: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let framesDir: URL
    public let maxLongEdge: Int
    /// The least time between two saved screenshots, in seconds.
    public let interval: Double

    private let sessionStart: Double
    private let queue = DispatchQueue(label: "audiobot.screen", qos: .utility)
    private let ciContext = CIContext()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var stream: SCStream?
    private let lock = NSLock()
    private var _frameCount = 0
    private var lastSaved: Double = -.infinity
    private let shouldSave: (@Sendable (_ shownAt: Double) -> Bool)?

    /// `shouldSave` gets the host time (seconds) a frame was shown; nil saves every frame.
    public init(framesDir: URL, sessionStartSeconds: Double, maxLongEdge: Int = 1920, interval: Double = 1,
                shouldSave: (@Sendable (_ shownAt: Double) -> Bool)? = nil) {
        self.framesDir = framesDir
        self.sessionStart = sessionStartSeconds
        self.maxLongEdge = maxLongEdge
        self.interval = interval
        self.shouldSave = shouldSave
    }

    public var frameCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _frameCount
    }

    /// Starts capturing. Display choice: `displayID` if given, else the display showing the biggest
    /// window of an app matching `preferBundlePrefix`, else the main display.
    public func start(displayID: CGDirectDisplayID?, preferBundlePrefix: String?) async throws -> DisplayInfo {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = Self.chooseDisplay(content: content, displayID: displayID, preferBundlePrefix: preferBundlePrefix) else {
            throw AudioBotError("No display available to capture")
        }
        // AudioBot's own windows (the meeting window) stay out of the screenshots. What they cover
        // is still captured.
        let filter: SCContentFilter
        if let own = await Self.ownApplication(in: content) {
            filter = SCContentFilter(display: display, excludingApplications: [own], exceptingWindows: [])
        } else {
            filter = SCContentFilter(display: display, excludingWindows: [])
        }
        let config = SCStreamConfiguration()
        let aspect = Double(display.height) / Double(max(display.width, 1))
        if display.width >= display.height {
            config.width = min(maxLongEdge, display.width * 2)
            config.height = Int((Double(config.width) * aspect).rounded())
        } else {
            config.height = min(maxLongEdge, display.height * 2)
            config.width = Int((Double(config.height) / aspect).rounded())
        }
        config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.showsCursor = false
        config.queueDepth = 3
        config.capturesAudio = false

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
        try await stream.startCapture()
        self.stream = stream
        return DisplayInfo(displayID: display.displayID, widthPoints: display.width, heightPoints: display.height,
                           frameWidth: config.width, frameHeight: config.height)
    }

    public func stop() async {
        guard let stream else { return }
        try? await stream.stopCapture()
        self.stream = nil
    }

    /// This process as ScreenCaptureKit lists it, if it has any window (the command-line tool has none).
    static func ownApplication(in content: SCShareableContent) async -> SCRunningApplication? {
        let pid = ProcessInfo.processInfo.processIdentifier
        if let app = content.applications.first(where: { $0.processID == pid }) { return app }
        // Not in the on-screen list while none of its windows is visible.
        let all = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        return all?.applications.first(where: { $0.processID == pid })
    }

    static func chooseDisplay(content: SCShareableContent, displayID: CGDirectDisplayID?,
                              preferBundlePrefix: String?) -> SCDisplay? {
        if let displayID, let match = content.displays.first(where: { $0.displayID == displayID }) {
            return match
        }
        if let prefix = preferBundlePrefix {
            let windows = content.windows.filter { w in
                guard let id = w.owningApplication?.bundleIdentifier, w.isOnScreen else { return false }
                return id == prefix || id.hasPrefix(prefix + ".")
            }
            if let biggest = windows.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) {
                let center = CGPoint(x: biggest.frame.midX, y: biggest.frame.midY)
                if let display = content.displays.first(where: { $0.frame.contains(center) }) {
                    return display
                }
            }
        }
        let main = CGMainDisplayID()
        return content.displays.first(where: { $0.displayID == main }) ?? content.displays.first
    }

    // MARK: - SCStreamOutput

    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid,
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let info = attachments.first,
              let rawStatus = info[.status] as? Int,
              SCFrameStatus(rawValue: rawStatus) == .complete,
              let pixelBuffer = sampleBuffer.imageBuffer else { return }

        let captured: Double
        if let displayTime = info[.displayTime] as? UInt64 {
            captured = HostClock.seconds(displayTime)
        } else {
            captured = HostClock.nowSeconds()
        }
        let offset = captured - sessionStart
        guard offset >= 0 else { return }
        if let shouldSave, !shouldSave(captured) { return }

        lock.lock()
        let tooSoon = offset - lastSaved < interval - 0.1
        if !tooSoon { lastSaved = offset }
        lock.unlock()
        guard !tooSoon else { return }

        let url = framesDir.appendingPathComponent(FrameRef.fileName(offset: offset))
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        do {
            try ciContext.writeJPEGRepresentation(
                of: image, to: url, colorSpace: colorSpace,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.65])
            lock.lock()
            _frameCount += 1
            lock.unlock()
        } catch {
            Log.warn("Could not save frame: \(error.localizedDescription)")
        }
    }

    // MARK: - SCStreamDelegate

    public func stream(_ stream: SCStream, didStopWithError error: any Error) {
        Log.warn("Screen capture stopped: \(error.localizedDescription)")
    }
}

/// Displays and on-screen windows, as text, for checking what a meeting window looks like.
public enum ScreenContent {
    public struct Listing: Sendable {
        public let displays: [String]
        public let windows: [String]
    }

    public static func load() async throws -> Listing {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let main = CGMainDisplayID()
        let displays = content.displays.map { d in
            "id \(d.displayID)  \(d.width)x\(d.height) pt at (\(Int(d.frame.minX)), \(Int(d.frame.minY)))\(d.displayID == main ? "  [main]" : "")"
        }
        let windows = content.windows
            .filter { $0.windowLayer == 0 && $0.owningApplication != nil }
            .map { w in
                let app = w.owningApplication?.bundleIdentifier ?? "?"
                return "\(app)  \"\(w.title ?? "")\"  \(Int(w.frame.width))x\(Int(w.frame.height))"
            }
        return Listing(displays: displays, windows: windows)
    }
}
