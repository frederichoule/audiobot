import AppKit
import AudioBotCore
import SwiftUI

/// AudioBot's one window: compact while recording (the meeting only), with the meeting list on the
/// left when asked. AudioBot shows in the Dock while it's open.
///
/// It stays out of AudioBot's own screenshots (`ScreenSampler` leaves this app's windows out).
/// While recording, it also asks macOS to keep it out of screen sharing (your notes are private);
/// the rest of the time it can be captured like any window, screenshots included.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let app: AppController
    private let window: NSWindow
    static let listWidth: CGFloat = 250

    init(app: AppController) {
        self.app = app
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 620),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()

        let hosting = NSHostingController(rootView: MainView(app: app))
        hosting.sizingOptions = []
        hosting.sceneBridgingOptions = [.toolbars, .title]
        window.contentViewController = hosting
        window.title = "AudioBot"
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 360, height: 420)
        window.delegate = self
        window.setContentSize(NSSize(width: 400, height: 620))
        if !window.setFrameUsingName(Self.frameName) {
            placeInTopRightCorner()
        }
        window.setFrameAutosaveName(Self.frameName)
        listShownInFrame = UserDefaults.standard.bool(forKey: Self.listKey)
        applyLevel()
    }

    private static let frameName = "MainWindow"
    private static let listKey = "MainWindowListShown"
    /// Whether the saved frame's width includes the list.
    private var listShownInFrame = false {
        didSet { UserDefaults.standard.set(listShownInFrame, forKey: Self.listKey) }
    }

    var isVisible: Bool { window.isVisible }

    func show() {
        NSApp.setActivationPolicy(.regular)
        fitWidthToList()
        applyLevel()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    /// While recording: on top of other windows, on every desktop (unless unpinned), and out of
    /// screen sharing. `--capturable-window` keeps it capturable, for checks.
    func applyLevel() {
        let recording = app.recorder.session != nil
        let capturable = !recording || CommandLine.arguments.contains("--capturable-window")
        window.sharingType = capturable ? .readOnly : .none
        let floats = recording && app.recorder.windowFloats
        window.level = floats ? .floating : .normal
        window.collectionBehavior = floats ? [.canJoinAllSpaces, .fullScreenAuxiliary] : [.fullScreenAuxiliary]
    }

    /// The list was shown or hidden: the window takes the matching width. Shown, right away, so the
    /// window is wide enough before the list slides in (else the list first pushes the window's
    /// right edge out to its minimum width). Hidden, once the list has slid away (its animation
    /// lasts about 0.25 s): until then it holds the window at that minimum width.
    func listVisibilityChanged(_ shown: Bool) {
        if shown {
            fitWidthToList()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                MainActor.assumeIsolated { self.fitWidthToList() }
            }
        }
    }

    /// Switches between the compact width (the meeting only) and the wide one (with the list).
    /// Each width is remembered, so resizing in one mode doesn't change the other. The right edge
    /// stays put: the window grows and shrinks on its left.
    private func fitWidthToList() {
        let shown = app.library.showList
        guard shown != listShownInFrame else { return }
        rememberWidth()
        listShownInFrame = shown
        var frame = window.frame
        let width = max(window.minSize.width, shown ? Self.storedWidth(Self.fullWidthKey, 960) : Self.storedWidth(Self.compactWidthKey, 400))
        frame.origin.x += frame.width - width
        frame.size.width = width
        if let screen = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame {
            frame.origin.x = min(max(frame.origin.x, screen.minX), screen.maxX - frame.width)
        }
        // Outside any SwiftUI animation: a window resized while the list changes in an animated
        // transaction has SwiftUI animate the window's size too, against AppKit's own animation.
        // The two then set the frame in turn on every layout pass, until AppKit stops the app ("more
        // Layout Window passes than there are views in the window").
        let before = window.frame.width
        withTransaction(Transaction(animation: nil)) {
            window.setFrame(frame, display: true, animate: window.isVisible)
        }
        appLog.notice("list shown: \(shown, privacy: .public), window width \(Int(before), privacy: .public) → \(Int(self.window.frame.width), privacy: .public)")
    }

    private static let compactWidthKey = "MainWindowCompactWidth"
    private static let fullWidthKey = "MainWindowFullWidth"

    private static func storedWidth(_ key: String, _ fallback: CGFloat) -> CGFloat {
        let value = UserDefaults.standard.double(forKey: key)
        return value > 0 ? value : fallback
    }

    private func rememberWidth() {
        UserDefaults.standard.set(Double(window.frame.width), forKey: listShownInFrame ? Self.fullWidthKey : Self.compactWidthKey)
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        rememberWidth()
    }

    private func placeInTopRightCorner() {
        guard let screen = NSScreen.main?.visibleFrame else { return }
        let size = window.frame.size
        window.setFrameOrigin(NSPoint(x: screen.maxX - size.width - 20, y: screen.maxY - size.height - 20))
    }

    func windowDidBecomeKey(_ notification: Notification) {
        Task { await app.library.reload() }
    }

    func windowWillClose(_ notification: Notification) {
        app.library.open?.flush()
        app.player.unload()
        // Next turn of the run loop: changing the policy while the window closes makes it flicker.
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                if !self.window.isVisible { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
}

struct MainView: View {
    let app: AppController
    @Bindable private var library: LibraryModel

    init(app: AppController) {
        self.app = app
        library = app.library
    }

    var body: some View {
        NavigationSplitView(columnVisibility: listVisibility) {
            MeetingList(app: app)
                .navigationSplitViewColumnWidth(min: 200, ideal: MainWindowController.listWidth, max: 340)
        } detail: {
            DetailView(app: app)
        }
        .toolbar {
            if app.recorder.state == .idle {
                ToolbarItem(placement: .navigation) {
                    RecordButton(recorder: app.recorder)
                }
            }
            if let open = library.open, !open.isLive {
                ToolbarItem(placement: .principal) {
                    Picker("View", selection: $library.tab) {
                        ForEach(LibraryModel.Tab.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                ToolbarItem(placement: .primaryAction) {
                    ExportButton(app: app, open: open)
                }
            }
        }
        .navigationTitle(library.open.map { $0.title.isEmpty ? "Untitled meeting" : $0.title } ?? "AudioBot")
    }

    private var listVisibility: Binding<NavigationSplitViewVisibility> {
        Binding(get: { library.showList ? .all : .detailOnly },
                set: { library.showList = $0 != .detailOnly })
    }
}

/// The meetings, newest first, grouped by day.
struct MeetingList: View {
    let app: AppController

    var body: some View {
        let library = app.library
        List(selection: Binding(get: { library.selection }, set: { if let uid = $0 { library.select(uid) } })) {
            ForEach(days(library.displayRows), id: \.title) { day in
                Section(day.title) {
                    ForEach(day.rows) { row in
                        MeetingRowView(row: row, app: app)
                            .tag(row.uid)
                            .contextMenu {
                                Button(row.exported ? "Export Again" : "Export") { library.export(row.uid) }
                                    .disabled(row.uid == app.recorder.liveUID)
                                if row.exportFile != nil {
                                    Button("Show Export in Finder") { library.revealExport(row.uid) }
                                }
                                Divider()
                                Button("Show in Finder") { library.reveal(row.uid) }
                                Divider()
                                Button("Move to Trash…") { library.moveToTrash(row.uid) }
                                    .disabled(row.uid == app.recorder.liveUID)
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if library.displayRows.isEmpty {
                ContentUnavailableView("No meetings yet", systemImage: "waveform",
                                       description: Text("Press Record to record one."))
            }
        }
    }

    private func days(_ rows: [MeetingRow]) -> [(title: String, rows: [MeetingRow])] {
        let calendar = Calendar.current
        var result: [(title: String, rows: [MeetingRow])] = []
        for row in rows {
            let title: String
            if calendar.isDateInToday(row.startedAt) {
                title = "Today"
            } else if calendar.isDateInYesterday(row.startedAt) {
                title = "Yesterday"
            } else {
                title = row.startedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
            }
            if result.last?.title == title { result[result.count - 1].rows.append(row) } else { result.append((title, [row])) }
        }
        return result
    }
}

struct MeetingRowView: View {
    let row: MeetingRow
    let app: AppController

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title).lineLimit(1)
                if row.exported {
                    Spacer(minLength: 4)
                    Circle().fill(.green).frame(width: 7, height: 7)
                        .help(row.exportFile == nil ? "Exported as a Markdown file, since moved from the export folder"
                                                    : "Exported as a Markdown file")
                        .accessibilityLabel("Exported")
                }
            }
            HStack(spacing: 6) {
                Text(row.startedAt.formatted(date: .omitted, time: .shortened))
                if let duration = row.duration { Text("· \(Int((duration / 60).rounded())) min") }
                Spacer(minLength: 4)
                status
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }

    private var title: String {
        if row.uid == app.library.open?.uid, let open = app.library.open, !open.title.isEmpty { return open.title }
        return row.title ?? "Untitled meeting"
    }

    @ViewBuilder private var status: some View {
        if row.uid == app.recorder.liveUID {
            Label("Recording", systemImage: "record.circle.fill").foregroundStyle(.red)
        } else if let job = app.jobs.running[row.uid] {
            HStack(spacing: 3) {
                ProgressView().controlSize(.mini)
                Text(job.kind == .summarize ? "Summarizing" : "Transcribing")
            }
        } else if !row.ended {
            Text("Interrupted").foregroundStyle(.orange)
        } else if row.summarized {
            Text("Summary")
        } else if row.transcribed {
            Text("Transcribed")
        } else {
            Text("Not transcribed")
        }
    }
}

/// Starts a new meeting, like Record in the menu. Shown only while nothing is being recorded: the
/// recording's own bar has Stop. Icon only: with its title, it fell into the toolbar's overflow menu in
/// the compact window.
struct RecordButton: View {
    let recorder: RecorderModel

    var body: some View {
        Button { recorder.start() } label: {
            Label { Text("Record") } icon: { Image(systemName: "record.circle").foregroundStyle(.red) }
        }
        .labelStyle(.iconOnly)
        .keyboardShortcut("r")
        .help("Record a new meeting (⌘R)")
    }
}

/// Exports the open meeting in one click. Once exported it says so (click: show the file, while it
/// is still in the export folder), and offers to update the file when the meeting changed since.
struct ExportButton: View {
    let app: AppController
    let open: OpenMeeting

    var body: some View {
        Group {
            switch open.currentContent?.exportState ?? .notExported {
            case .notExported:
                Button { app.library.export(open.uid) } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .help(app.recorder.settings.exportFolderURL.map { "Save this meeting as a Markdown file in \($0.lastPathComponent)" }
                      ?? "Choose a folder, and save this meeting there as a Markdown file")
            case .current(let file):
                let there = FileManager.default.fileExists(atPath: file.path)
                Button { NSWorkspace.shared.activateFileViewerSelecting([file]) } label: {
                    Label { Text("Exported") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                }
                .disabled(!there)
                .help(there ? "Exported to \(file.lastPathComponent). Click to show it in Finder."
                            : "Exported to \(file.lastPathComponent). The file has since been moved from the export folder.")
            case .changed(let file):
                Button { app.library.export(open.uid) } label: {
                    Label("Update Export", systemImage: "arrow.triangle.2.circlepath")
                }
                .help(FileManager.default.fileExists(atPath: file.path)
                      ? "The meeting changed since it was exported. Click to update \(file.lastPathComponent)."
                      : "The meeting changed since it was exported. Click to export it again.")
            }
        }
        .labelStyle(.titleAndIcon)
        .disabled(open.content == nil)
    }
}

/// The selected meeting: a recording strip when another meeting is being recorded, the tab, and
/// the player.
struct DetailView: View {
    let app: AppController

    var body: some View {
        let library = app.library
        VStack(spacing: 0) {
            if let live = app.recorder.liveUID, library.selection != live {
                RecordingStrip(app: app)
            }
            if let open = library.open {
                Group {
                    if open.isLive {
                        MeetingTab(app: app, open: open)
                    } else {
                        switch library.tab {
                        case .meeting: MeetingTab(app: app, open: open)
                        case .transcript: TranscriptTab(app: app, open: open)
                        case .summary: SummaryTab(app: app, open: open)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !open.isLive {
                    Divider()
                    PlayerBar(player: app.player)
                }
            } else {
                ContentUnavailableView("No meeting selected", systemImage: "list.bullet",
                                       description: Text("Pick one in the list."))
            }
        }
    }
}

/// Shown while browsing another meeting during a recording.
struct RecordingStrip: View {
    let app: AppController

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(.red).frame(width: 8, height: 8)
            Text("Recording · \(clockText(app.recorder.elapsed))").monospacedDigit()
            Spacer()
            Button("Back to the Meeting") {
                if let uid = app.recorder.liveUID { app.library.select(uid) }
            }
            .buttonStyle(.link)
            Button("Stop") { Task { await app.recorder.stop() } }
                .tint(.red)
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.red.opacity(0.1))
    }
}

/// The status of the recording: red dot, timer, live level, pin, Stop.
struct LiveStatusBar: View {
    let app: AppController

    var body: some View {
        let recorder = app.recorder
        HStack(spacing: 10) {
            switch recorder.state {
            case .starting:
                ProgressView().controlSize(.small)
                Text("Starting…")
                Spacer()
            case .recording:
                Circle().fill(.red).frame(width: 10, height: 10)
                Text(clockText(recorder.elapsed))
                    .monospacedDigit()
                    .frame(minWidth: 38, alignment: .leading)
                LevelGraph(history: recorder.levels)
                    .frame(height: 24)
                    .frame(maxWidth: .infinity)
            case .stopping:
                ProgressView().controlSize(.small)
                Text("Saving…")
                Spacer()
            case .idle:
                Spacer()
            }
            Button {
                recorder.windowFloats.toggle()
            } label: {
                Image(systemName: recorder.windowFloats ? "pin.fill" : "pin")
            }
            .buttonStyle(.borderless)
            .help(recorder.windowFloats ? "Stop keeping this window on top while recording" : "Keep this window on top while recording")
            if recorder.isRecording {
                Button("Stop") { Task { await recorder.stop() } }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
            }
        }
        .font(.headline)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.6)))
    }
}

/// Play, back 10 s, position, speed.
struct PlayerBar: View {
    let player: PlayerModel
    @State private var scrubbing: Double?

    var body: some View {
        HStack(spacing: 10) {
            Button {
                player.toggle()
            } label: {
                Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 16)
            }
            .help(player.isPlaying ? "Pause" : "Play")
            Button {
                player.skip(-10)
            } label: {
                Image(systemName: "gobackward.10")
            }
            .help("Back 10 seconds")
            Slider(value: Binding(get: { scrubbing ?? player.time }, set: { scrubbing = $0 }),
                   in: 0...max(player.duration, 1)) { editing in
                if !editing, let target = scrubbing {
                    player.seek(to: target)
                    scrubbing = nil
                }
            }
            Text("\(clockText(scrubbing ?? player.time)) / \(clockText(player.duration))")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .fixedSize()
            Menu("\(speedText(player.rate))×") {
                ForEach([1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                    Button("\(speedText(Float(rate)))×") { player.rate = Float(rate) }
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .buttonStyle(.borderless)
        .disabled(!player.ready)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func speedText(_ rate: Float) -> String {
        rate == rate.rounded() ? String(Int(rate)) : String(format: "%g", rate)
    }
}
