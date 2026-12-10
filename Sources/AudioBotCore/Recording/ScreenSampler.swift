import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

/// Saves JPEGs of every screen, named by their offset from the session start and the screen's number.
///
/// Saves a screenshot of each screen at most every `interval` seconds, and only when `shouldSave`
/// agrees (the recording asks for screenshots only while others in the meeting talk: they are only
/// used to see who is speaking). ScreenCaptureKit only delivers a frame when the screen changed, so
/// while screenshots are being taken, a screen's newest one at or before a moment is what it showed.
public final class ScreenSampler: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    public let framesDir: URL
    public let maxLongEdge: Int
    /// The least time between two saved screenshots of one screen, in seconds.
    public let interval: Double

    /// One screen being captured.
    private struct Capture {
        let screen: Int
        var lastSaved = -Double.infinity
    }

    private let sessionStart: Double
    private let queue = DispatchQueue(label: "audiobot.screen", qos: .utility)
    private let ciContext = CIContext()
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var streams: [SCStream] = []
    private let lock = NSLock()
    private var captures: [ObjectIdentifier: Capture] = [:]
    private var _frameCount = 0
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

    /// Screenshots saved so far, all screens together.
    public var frameCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _frameCount
    }

    /// Starts capturing every screen, or only `displayID` if given. Returns the screens captured, in
    /// the order of their number (`FrameRef.screen`): the main screen first. Throws only when no
    /// screen could be captured.
    public func start(displayID: CGDirectDisplayID?) async throws -> [DisplayInfo] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displays = Self.screens(content: content, displayID: displayID)
        guard !displays.isEmpty else { throw AudioBotError("No display available to capture") }
        // AudioBot's own windows (the meeting window) stay out of the screenshots. What they cover
        // is still captured.
        let own = await Self.ownApplication(in: content)
        var captured: [DisplayInfo] = []
        var lastError: (any Error)?
        for display in displays {
            let screen = captured.count + 1
            do {
                captured.append(try await start(display: display, screen: screen, excluding: own))
            } catch {
                Log.warn("Could not capture display \(display.displayID): \(error.localizedDescription)")
                lastError = error
            }
        }
        if captured.isEmpty { throw lastError ?? AudioBotError("No display available to capture") }
        return captured
    }

    private func start(display: SCDisplay, screen: Int, excluding own: SCRunningApplication?) async throws -> DisplayInfo {
        let filter: SCContentFilter
        if let own {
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
        setCapture(Capture(screen: screen), for: stream)
        do {
            try await stream.startCapture()
        } catch {
            setCapture(nil, for: stream)
            throw error
        }
        streams.append(stream)
        return DisplayInfo(displayID: display.displayID, widthPoints: display.width, heightPoints: display.height,
                           frameWidth: config.width, frameHeight: config.height)
    }

    private func setCapture(_ capture: Capture?, for stream: SCStream) {
        lock.lock()
        captures[ObjectIdentifier(stream)] = capture
        lock.unlock()
    }

    public func stop() async {
        let streams = self.streams
        self.streams = []
        for stream in streams {
            try? await stream.stopCapture()
        }
    }

    /// This process as ScreenCaptureKit lists it, if it has any window (the command-line tool has none).
    static func ownApplication(in content: SCShareableContent) async -> SCRunningApplication? {
        let pid = ProcessInfo.processInfo.processIdentifier
        if let app = content.applications.first(where: { $0.processID == pid }) { return app }
        // Not in the on-screen list while none of its windows is visible.
        let all = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        return all?.applications.first(where: { $0.processID == pid })
    }

    /// The screens to capture, in the order of their number: `displayID` alone if it is connected,
    /// else every screen, the main one first, then from left to right.
    static func screens(content: SCShareableContent, displayID: CGDirectDisplayID?) -> [SCDisplay] {
        if let displayID, let match = content.displays.first(where: { $0.displayID == displayID }) {
            return [match]
        }
        let main = CGMainDisplayID()
        return content.displays.sorted { a, b in
            if (a.displayID == main) != (b.displayID == main) { return a.displayID == main }
            return (a.frame.minX, a.frame.minY) < (b.frame.minX, b.frame.minY)
        }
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

        let id = ObjectIdentifier(stream)
        lock.lock()
        guard var capture = captures[id] else {
            lock.unlock()
            return
        }
        let tooSoon = offset - capture.lastSaved < interval - 0.1
        if !tooSoon {
            capture.lastSaved = offset
            captures[id] = capture
        }
        lock.unlock()
        guard !tooSoon else { return }

        let url = framesDir.appendingPathComponent(FrameRef.fileName(offset: offset, screen: capture.screen))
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
        lock.lock()
        let screen = captures[ObjectIdentifier(stream)]?.screen
        lock.unlock()
        Log.warn("Screen capture stopped\(screen.map { " (screen \($0))" } ?? ""): \(error.localizedDescription)")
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
