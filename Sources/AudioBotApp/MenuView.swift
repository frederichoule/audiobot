import AppKit
import AudioBotCore
import SwiftUI

/// The menu under the menu bar icon. Everything about a meeting is in the window.
struct MenuView: View {
    let app: AppController
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        let recorder = app.recorder
        if let error = recorder.lastError {
            Text(error)
            Divider()
        }

        switch recorder.state {
        case .idle:
            Button("Record") { recorder.start() }
                .keyboardShortcut("r")
        case .starting:
            Button("Starting…") {}.disabled(true)
        case .recording:
            Button("Stop Recording") { Task { await recorder.stop() } }
                .keyboardShortcut("r")
        case .stopping:
            Button("Saving…") {}.disabled(true)
        }
        if let live = recorder.liveUID {
            Button("Show Meeting") { Task { app.showWindow(selecting: live) } }
        }

        Divider()
        Button("Meetings") { Task { app.showWindow(list: true) } }
        if let last = recorder.lastMeeting, recorder.session == nil {
            Button("Last Meeting") {
                Task {
                    await app.library.reload()
                    let uid = app.library.rows.first { $0.url.standardizedFileURL == last.standardizedFileURL }?.uid
                    app.showWindow(selecting: uid)
                }
            }
        }

        Divider()
        Button("Settings…") {
            openSettings()
            NSApp.activate()
        }
        .keyboardShortcut(",")
        Button(recorder.isRecording ? "Save & Quit" : "Quit") { NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }
}

struct MenuBarLabel: View {
    let recorder: RecorderModel

    var body: some View {
        switch recorder.state {
        case .recording:
            HStack(spacing: 4) {
                Image(nsImage: Self.recordingDot)
                Text(clockText(recorder.elapsed)).monospacedDigit()
            }
        case .starting, .stopping:
            Image(nsImage: Self.busyGlyph)
        case .idle:
            Image(nsImage: Self.glyph)
        }
    }

    @MainActor static let glyph = makeGlyph(alpha: 1)
    /// Faded while a recording starts or is being saved.
    @MainActor static let busyGlyph = makeGlyph(alpha: 0.45)

    /// The app icon's mark as a menu bar template: three waveform bars, then four lines of text.
    /// Drawn on a 20-unit grid into 18 pt (Assets/AppIcon.svg is the same mark at 1024).
    private static func makeGlyph(alpha: CGFloat) -> NSImage {
        let bars: [NSRect] = [
            NSRect(x: 1.5, y: 6, width: 2.6, height: 8),
            NSRect(x: 5.3, y: 2.5, width: 2.6, height: 15),
            NSRect(x: 9.1, y: 4.5, width: 2.6, height: 11),
        ]
        let lines: [NSRect] = [
            NSRect(x: 13, y: 3, width: 5.5, height: 2.2),
            NSRect(x: 13, y: 7.2, width: 4.5, height: 2.2),
            NSRect(x: 13, y: 11.4, width: 5.5, height: 2.2),
            NSRect(x: 13, y: 15.6, width: 3.2, height: 2.2),
        ]
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { rect in
            let scale = rect.width / 20
            NSColor.black.withAlphaComponent(alpha).setFill()
            for shape in bars + lines {
                let r = NSRect(x: shape.minX * scale, y: shape.minY * scale,
                               width: shape.width * scale, height: shape.height * scale)
                let radius = min(r.width, r.height) / 2
                NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "AudioBot"
        return image
    }

    /// Menu bar images are drawn as monochrome templates; this one keeps its red.
    @MainActor static let recordingDot: NSImage = {
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.systemRed]))
        let image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")?
            .withSymbolConfiguration(config) ?? NSImage()
        image.isTemplate = false
        return image
    }()
}
