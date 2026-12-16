import AppKit
import AudioBotCore
import CoreServices
import Foundation

/// The meeting list, the selected meeting, and the window's tab and list state.
@MainActor
@Observable
final class LibraryModel {
    enum Tab: String, CaseIterable, Identifiable {
        case meeting = "Meeting"
        case transcript = "Transcription"
        case summary = "Summary"

        var id: String { rawValue }
        /// For `--tab`.
        var argument: String {
            switch self {
            case .meeting: "meeting"
            case .transcript: "transcript"
            case .summary: "summary"
            }
        }
    }

    private(set) var rows: [MeetingRow] = []
    private(set) var selection: String?
    var tab: Tab = .meeting
    /// The meeting list on the left. Showing it widens the window by its width.
    var showList = false {
        didSet { if showList != oldValue { AppController.shared.listVisibilityChanged(showList) } }
    }
    /// The selected meeting.
    private(set) var open: OpenMeeting?

    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var pendingReload: Task<Void, Never>?

    init() {
        let root = MeetingFolder.defaultRoot
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        watcher = FolderWatcher(url: root) { [weak self] paths in self?.filesChanged(paths) }
        Task { await reload() }
    }

    /// The rows to show: the scanned ones, with the meeting being recorded first even before its
    /// meta.json exists.
    var displayRows: [MeetingRow] {
        guard let session = AppController.shared.recorder.session, !rows.contains(where: { $0.uid == session.uid }) else {
            return rows
        }
        let live = MeetingRow(uid: session.uid, url: session.folder.url, title: nil, startedAt: session.startedAt,
                              duration: nil, participants: [], ended: false, importedFrom: nil,
                              transcribed: false, named: false, summarized: false)
        return [live] + rows
    }

    // MARK: - Selection

    func select(_ uid: String) {
        guard uid != selection || open == nil else { return }
        open?.flush()
        selection = uid
        let app = AppController.shared
        if let session = app.recorder.session, session.uid == uid {
            open = OpenMeeting(live: session)
            tab = .meeting
            app.player.unload()
        } else if let row = rows.first(where: { $0.uid == uid }) {
            let meeting = OpenMeeting(row: row)
            open = meeting
            app.player.load(uid: uid, folder: row.folder)
            Task { await meeting.loadContent() }
        } else {
            open = nil
        }
    }

    /// The recording ended: `folder` is where it was saved (renamed after its title), or nil when it
    /// failed to start.
    func liveEnded(uid: String, folder: MeetingFolder?) {
        Task {
            await reload()
            guard let open, open.uid == uid else { return }
            if let folder {
                open.becameRecorded(folder: folder)
                AppController.shared.player.load(uid: uid, folder: folder)
                await open.loadContent()
            } else {
                self.open = nil
                selection = nil
            }
        }
    }

    // MARK: - Loading

    func reload() async {
        let root = MeetingFolder.defaultRoot
        let scanned = await Task.detached { MeetingLibrary.scan(root: root) }.value
        rows = scanned
        if let open, !open.isLive, let row = scanned.first(where: { $0.uid == open.uid }) {
            open.update(row: row)
        }
    }

    /// A job finished, or files changed on disk: refresh the list and the open meeting's
    /// transcript and summary. Typed fields (title, people, notes) are left as they are.
    func refresh(uid: String? = nil) async {
        await reload()
        if let open, !open.isLive, uid == nil || uid == open.uid {
            await open.loadContent()
        }
    }

    /// Files changed in the meetings folder (from the command-line tool, or our own saves). The
    /// meeting being recorded, screenshots and caches are ignored.
    private func filesChanged(_ paths: [String]) {
        let live = AppController.shared.recorder.session?.folder.url.path
        let relevant = paths.contains { path in
            if let live, path.hasPrefix(live) { return false }
            return !path.contains("/frames/") && !path.contains("/analysis/") && !path.hasSuffix(".caf")
        }
        guard relevant else { return }
        pendingReload?.cancel()
        pendingReload = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    // MARK: - Actions

    func reveal(_ uid: String) {
        guard let row = displayRows.first(where: { $0.uid == uid }) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([row.url])
    }

    /// Exports the meeting as one Markdown file in the export folder. Asks for the folder the first
    /// time, and before replacing a file that was changed since AudioBot wrote it.
    func export(_ uid: String) {
        let app = AppController.shared
        guard uid != app.recorder.liveUID, let row = rows.first(where: { $0.uid == uid }) else { return }
        let isOpen = open?.uid == uid
        if isOpen { open?.flush() }
        // The open meeting's folder can be newer than the row's (renamed after its title).
        let folder = isOpen ? open?.folder ?? row.folder : row.folder
        guard let directory = app.recorder.settings.exportFolderURL ?? Self.chooseExportFolder() else { return }
        let settings = app.recorder.settings
        Task {
            do {
                let content = try await Task.detached { try MeetingContent.load(folder, settings: settings) }.value
                if let edited = MarkdownExporter.editedFile(content, in: directory), !confirmReplacing(edited) { return }
                _ = try await Task.detached { try MarkdownExporter.export(content, to: directory) }.value
            } catch {
                NSAlert(error: error).runModal()
            }
            await refresh(uid: uid)
        }
    }

    func revealExport(_ uid: String) {
        guard let row = rows.first(where: { $0.uid == uid }), let record = ExportRecord.load(row.folder),
              record.fileExists else { return }
        NSWorkspace.shared.activateFileViewerSelecting([record.url])
    }

    /// Asks for the export folder and saves it in the settings. Nil when cancelled.
    static func chooseExportFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Exported meetings are saved here, one Markdown file each."
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        let recorder = AppController.shared.recorder
        recorder.settings.exportFolder = url.path
        return recorder.settings.exportFolderURL
    }

    private func confirmReplacing(_ file: URL) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Replace “\(file.lastPathComponent)”?"
        alert.informativeText = "This file in the export folder was changed since AudioBot wrote it. Exporting replaces it, and those changes are lost."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Moves a meeting to the Trash, after asking. Not the one being recorded.
    func moveToTrash(_ uid: String) {
        let app = AppController.shared
        guard uid != app.recorder.liveUID, let row = rows.first(where: { $0.uid == uid }) else { return }
        let alert = NSAlert()
        alert.messageText = "Move “\(row.title ?? "Untitled meeting")” to the Trash?"
        alert.informativeText = "Its recording, transcript and summary go to the Trash. A Markdown file already exported stays."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            await app.jobs.cancel(uid)
            if selection == uid {
                app.player.unload()
                open = nil
                selection = nil
            }
            do {
                try FileManager.default.trashItem(at: row.url, resultingItemURL: nil)
            } catch {
                let failed = NSAlert(error: error)
                failed.runModal()
            }
            await reload()
        }
    }
}

/// The selected meeting: its typed fields (saved as you type), and its transcript and summary.
/// While it records, changes go through its `RecordingSession`, which owns meta.json until Stop.
@MainActor
@Observable
final class OpenMeeting {
    let uid: String
    private(set) var folder: MeetingFolder
    private(set) var isLive: Bool
    private(set) var meta: MeetingMeta?

    var title: String {
        didSet { if title != oldValue { titleDirty = true; scheduleSave() } }
    }
    var notes: String {
        didSet { if notes != oldValue { notesDirty = true; scheduleSave() } }
    }
    /// Who was in the meeting, as saved in meta.json (may include you, for imported meetings).
    private(set) var participants: [String]
    /// Nil until loaded; then the transcript, names and summary on disk.
    private(set) var content: MeetingContent?
    private(set) var transcript: NamedTranscript?
    private(set) var error: String?

    @ObservationIgnored private var session: RecordingSession?
    @ObservationIgnored private var titleDirty = false
    @ObservationIgnored private var notesDirty = false
    @ObservationIgnored private var peopleDirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(live session: RecordingSession) {
        uid = session.uid
        folder = session.folder
        isLive = true
        self.session = session
        title = session.currentTitle ?? ""
        notes = session.folder.readNotes()
        participants = session.currentParticipants
    }

    init(row: MeetingRow) {
        uid = row.uid
        folder = row.folder
        isLive = false
        let meta = try? JSONFiles.read(MeetingMeta.self, from: row.folder.meta)
        self.meta = meta
        title = meta?.title ?? ""
        notes = row.folder.readNotes()
        participants = meta?.participants ?? []
    }

    // MARK: - Loading

    func loadContent() async {
        guard !isLive else { return }
        let folder = self.folder
        let settings = AppController.shared.recorder.settings
        do {
            let loaded = try await Task.detached { try MeetingContent.load(folder, settings: settings) }.value
            guard loaded.folder.url == self.folder.url else { return }
            content = loaded
            meta = loaded.meta
            transcript = loaded.transcript
            error = nil
            AppController.shared.player.setBlocks(transcript?.blocks ?? [], uid: uid)
        } catch {
            self.error = "Could not read this meeting: \(error.localizedDescription)"
        }
    }

    func becameRecorded(folder: MeetingFolder) {
        session = nil
        isLive = false
        self.folder = folder
        meta = try? JSONFiles.read(MeetingMeta.self, from: folder.meta)
    }

    /// The list found the meeting elsewhere (its folder was renamed).
    func update(row: MeetingRow) {
        if row.url != folder.url { folder = row.folder }
    }

    /// The content as it would be summarized now: what's on disk, with the fields typed here.
    var currentContent: MeetingContent? {
        guard var c = content else { return nil }
        c.notes = notes
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        c.meta.title = clean.isEmpty ? nil : clean
        c.meta.participants = participants.isEmpty ? nil : participants
        return c
    }

    // MARK: - Typed fields

    func addParticipant(_ typed: String) {
        let recorder = AppController.shared.recorder
        guard let added = ParticipantList.add(typed, to: &participants, settings: recorder.settings) else { return }
        recorder.remember(added)
        peopleDirty = true
        flush()
    }

    func removeParticipant(_ name: String) {
        participants.removeAll { $0 == name }
        peopleDirty = true
        flush()
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// Saves what was typed and isn't saved yet.
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        let clean = title.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let session {
                if titleDirty { session.setTitle(clean) }
                if peopleDirty { session.setParticipants(participants) }
            } else if titleDirty || peopleDirty {
                let people = participants
                meta = try folder.updateMeta { m in
                    m.title = clean.isEmpty ? nil : clean
                    m.participants = people.isEmpty ? nil : people
                }
            }
            if notesDirty { try folder.writeNotes(notes) }
            titleDirty = false
            notesDirty = false
            peopleDirty = false
        } catch {
            self.error = "Could not save: \(error.localizedDescription)"
        }
    }

    /// The title field lost focus: save, and rename the folder after the title, unless the meeting
    /// is recording or busy (a job working in the folder). The rename then happens later.
    func commitTitle() {
        flush()
        let app = AppController.shared
        guard !isLive, !app.jobs.isRunning(uid), let startedAt = meta?.startedAt else { return }
        do {
            let moved = try folder.retitled(title, startedAt: startedAt)
            if moved.url != folder.url {
                folder = moved
                app.player.load(uid: uid, folder: moved, force: true)
                Task { await app.library.refresh(uid: uid) }
            }
        } catch {
            self.error = "Could not rename the folder: \(error.localizedDescription)"
        }
    }

    // MARK: - In person

    /// Whether the mic track is split by voice when transcribed: others spoke in the room.
    var splitsMic: Bool { meta?.splitsMic ?? false }

    /// The user's answer to "others spoke in the room". Takes effect at the next transcription.
    func setInPerson(_ inPerson: Bool) {
        guard !isLive else { return }
        do {
            let updated = try folder.updateMeta { $0.inPerson = inPerson }
            meta = updated
            content?.meta = updated
        } catch {
            self.error = "Could not save: \(error.localizedDescription)"
        }
    }

    // MARK: - Speaker names

    /// Names a whole voice. nil: back to the automatic name; "": unknown.
    func setVoiceName(_ label: String, to name: String?) {
        guard var c = content, label != SpeakerLabel.me else { return }
        c.edits.voices[label] = name
        saveEdits(c, newName: name)
    }

    /// Names one block. nil: back to its voice's name; "": unknown.
    func setBlockName(_ key: String, to name: String?) {
        guard var c = content else { return }
        c.edits.blocks[key] = name
        saveEdits(c, newName: name)
    }

    private func saveEdits(_ updated: MeetingContent, newName: String?) {
        content = updated
        transcript = updated.transcript
        do {
            try updated.edits.save(folder, provider: updated.provider)
        } catch {
            self.error = "Could not save the names: \(error.localizedDescription)"
        }
        AppController.shared.player.setBlocks(transcript?.blocks ?? [], uid: uid)
        // Someone named in the transcript is in the meeting.
        if let newName, !newName.isEmpty, !participants.contains(where: { TextFold.key($0) == TextFold.key(newName) }) {
            addParticipant(newName)
        }
    }

    /// The people to offer when naming a speaker: this meeting's first, then your other people.
    var nameChoices: (meeting: [String], others: [String]) {
        let recorder = AppController.shared.recorder
        let me = recorder.me
        let inMeeting = participants.filter { !(me?.isNamed($0) ?? false) }
        let keys = Set(inMeeting.map(TextFold.key))
        let others = recorder.settings.people.map(\.name).filter { !keys.contains(TextFold.key($0)) }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        return (inMeeting, others)
    }

    /// The people changed since the speakers were last named.
    var peopleChangedSinceNaming: Bool {
        guard let used = content?.resolver?.participants else { return false }
        return Set(used.map(TextFold.key)) != Set(participants.map(TextFold.key))
    }
}

/// Calls back on the main queue when files change under a folder (FSEvents).
final class FolderWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor ([String]) -> Void

    init(url: URL, onChange: @escaping @MainActor ([String]) -> Void) {
        self.onChange = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            MainActor.assumeIsolated { watcher.onChange(Array(list.prefix(count))) }
        }
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents)
        guard let stream = FSEventStreamCreate(nil, callback, &context, [url.path] as CFArray,
                                               FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.5, flags) else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
