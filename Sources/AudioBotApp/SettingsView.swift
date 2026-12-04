import AppKit
import AudioBotCore
import SwiftUI

/// Settings in four tabs: the people (you, and the people you meet), the languages, the export
/// folder, the API keys. Saved to ~/Library/Application Support/AudioBot/settings.json and the Keychain, shared with
/// the command-line tool.
struct SettingsView: View {
    let recorder: RecorderModel
    let library: LibraryModel
    @AppStorage(SettingsTab.defaultsKey) private var tab = SettingsTab.people

    var body: some View {
        TabView(selection: $tab) {
            PeoplePane(recorder: recorder, library: library)
                .tabItem { Label("People", systemImage: "person.2") }
                .tag(SettingsTab.people)
            LanguagesPane(recorder: recorder)
                .tabItem { Label("Languages", systemImage: "globe") }
                .tag(SettingsTab.languages)
            ExportPane(recorder: recorder)
                .tabItem { Label("Export", systemImage: "square.and.arrow.up") }
                .tag(SettingsTab.export)
            KeysPane()
                .tabItem { Label("API Keys", systemImage: "key") }
                .tag(SettingsTab.keys)
        }
    }
}

enum SettingsTab: String {
    case people, languages, export, keys

    static let defaultsKey = "settingsTab"

    /// Opens Settings on this tab, through the app menu's Settings… item: SwiftUI's
    /// `openSettings` only works from inside a view.
    @MainActor func show() {
        UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey)
        guard let menu = NSApp.mainMenu?.items.first?.submenu,
              let item = menu.items.firstIndex(where: { $0.keyEquivalent == "," }) else {
            appLog.error("No Settings item in the app menu")
            return
        }
        menu.performActionForItem(at: item)
        NSApp.activate()
    }
}

private let paneWidth: CGFloat = 640

// MARK: - People

/// You, then the people you meet as a table: name, nicknames, and the meetings that list them.
/// Every cell is edited in place; the table is sorted when it opens and when a header is clicked,
/// never while typing.
private struct PeoplePane: View {
    @Bindable var recorder: RecorderModel
    let library: LibraryModel
    @State private var rows: [PersonRow] = []
    /// The people as this pane last saved them, to tell its own changes from changes made elsewhere
    /// (a name added while listing who is in a meeting).
    @State private var saved: [Person] = []
    @State private var index = MeetingIndex([])
    @State private var selection = Set<PersonRow.ID>()
    @State private var sortOrder = [KeyPathComparator(\PersonRow.name, comparator: .localizedStandard)]
    @State private var search = ""
    @FocusState private var focused: PersonRow.ID?
    /// The table has the focus when Settings opens, rather than your name, selected and one key away
    /// from being replaced.
    @FocusState private var tableFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            YouCard(recorder: recorder)

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("People you meet").font(.headline)
                    Spacer()
                    SearchField(text: $search, prompt: "Name or nickname")
                        .frame(width: 190)
                }
                VStack(spacing: 0) {
                    table
                    Divider()
                    bar
                }
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                Text("They're suggested when you list who is in a meeting. Nicknames, separated by commas, help name speakers: \"Jo\" for Jonathan.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(20)
        .frame(width: paneWidth, height: 620)
        .onAppear {
            load()
            Task { tableFocused = true }
        }
        .onChange(of: recorder.settings.people) { _, people in
            if people != saved { load() }
        }
        .onChange(of: library.rows) { _, meetings in
            index = MeetingIndex(meetings)
            for i in rows.indices { rows[i].count(in: index) }
        }
        .onChange(of: sortOrder) { _, order in rows.sort(using: order) }
    }

    private var table: some View {
        Table(visibleRows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn("Name", value: \.name, comparator: .localizedStandard) { row in
                HStack(spacing: 8) {
                    Monogram(name: row.name, size: 20)
                    TextField("Name", text: field(row.id, \.name), prompt: Text("Full name"))
                        .focused($focused, equals: row.id)
                }
            }
            .width(min: 160)
            TableColumn("Also called", value: \.nicknames, comparator: .localizedStandard) { row in
                TextField("", text: field(row.id, \.nicknames))
                    .accessibilityLabel("Also called")
            }
            .width(min: 100)
            TableColumn("Meetings", value: \.meetings) { row in
                Text(row.meetings, format: .number)
                    .monospacedDigit()
                    .foregroundStyle(row.meetings == 0 ? .tertiary : .secondary)
            }
            .width(64)
            TableColumn("Last", value: \.lastMeeting) { row in
                Text(Self.dateText(row.lastMeeting)).foregroundStyle(.secondary)
            }
            .width(72)
        }
        .focused($tableFocused)
        .textFieldStyle(.plain)
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .contextMenu(forSelectionType: PersonRow.ID.self) { ids in
            if !ids.isEmpty {
                Button(ids.count == 1 ? "Remove" : "Remove \(ids.count) People") { remove(ids) }
            }
        }
        .onDeleteCommand { remove(selection) }
        .overlay {
            if visibleRows.isEmpty {
                Text(rows.isEmpty ? "No one yet. People you list in a meeting are added here." : "No one matches.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Add and remove, and the count, under the table.
    private var bar: some View {
        HStack(spacing: 0) {
            Button(action: add) {
                Image(systemName: "plus").frame(width: 26, height: 22).contentShape(Rectangle())
            }
            .help("Add a person")
            Divider().frame(height: 14)
            Button { remove(selection) } label: {
                Image(systemName: "minus").frame(width: 26, height: 22).contentShape(Rectangle())
            }
            .disabled(selection.isEmpty)
            .help("Remove the selected people")
            Spacer()
            Text(countText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.trailing, 8)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 2)
        .padding(.vertical, 2)
        .background(.background)
    }

    private var visibleRows: [PersonRow] {
        let typed = TextFold.key(search)
        guard !typed.isEmpty else { return rows }
        return rows.filter { row in
            ([row.name] + row.person.aliases).contains { TextFold.key($0).contains(typed) }
        }
    }

    private var countText: String {
        let total = rows.count == 1 ? "1 person" : "\(rows.count) people"
        return search.isEmpty ? total : "\(visibleRows.count) of \(total)"
    }

    private func field(_ id: PersonRow.ID, _ key: WritableKeyPath<PersonRow, String>) -> Binding<String> {
        Binding(
            get: { rows.first { $0.id == id }?[keyPath: key] ?? "" },
            set: { value in
                guard let i = rows.firstIndex(where: { $0.id == id }) else { return }
                rows[i][keyPath: key] = value
                rows[i].count(in: index)
                save()
            })
    }

    private func load() {
        index = MeetingIndex(library.rows)
        rows = recorder.settings.people.map { person in
            var row = PersonRow(person)
            row.count(in: index)
            return row
        }
        rows.sort(using: sortOrder)
        saved = recorder.settings.people
        selection = []
    }

    /// Saves the people in the table's order. A row without a name isn't saved: it's dropped when
    /// Settings closes.
    private func save() {
        let people = rows.map(\.person).filter { !$0.name.isEmpty }
        saved = people
        recorder.settings.people = people
    }

    /// A new row at the top, ready for typing.
    private func add() {
        search = ""
        let row = PersonRow(Person(name: ""))
        rows.insert(row, at: 0)
        selection = [row.id]
        Task { focused = row.id }
    }

    private func remove(_ ids: Set<PersonRow.ID>) {
        guard !ids.isEmpty else { return }
        rows.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
        save()
    }

    /// "Today", "Nov 28", "Mar 2025", or nothing for never.
    private static func dateText(_ date: Date) -> String {
        guard date > .distantPast else { return "" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "Today" }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(.dateTime.month(.abbreviated).year())
    }
}

/// One row of the people table: what's typed, and the meetings that list the person.
private struct PersonRow: Identifiable {
    let id = UUID()
    var name: String
    /// The nicknames as typed, comma-separated (a trailing comma stays while typing).
    var nicknames: String
    var meetings = 0
    /// `.distantPast` when no meeting lists them, so the column sorts.
    var lastMeeting = Date.distantPast

    init(_ person: Person) {
        name = person.name
        nicknames = person.aliases.joined(separator: ", ")
    }

    var person: Person {
        Person(
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            aliases: nicknames.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty })
    }

    mutating func count(in index: MeetingIndex) {
        (meetings, lastMeeting) = index.meetings(listing: person)
    }
}

/// The meetings that list each name, by folded name.
private struct MeetingIndex {
    private var byName: [String: [(uid: String, date: Date)]] = [:]

    init(_ meetings: [MeetingRow]) {
        for meeting in meetings {
            for name in meeting.participants {
                byName[TextFold.key(name), default: []].append((meeting.uid, meeting.startedAt))
            }
        }
    }

    /// How many meetings list this person by name or nickname, and the latest one.
    func meetings(listing person: Person) -> (count: Int, last: Date) {
        var seen = Set<String>()
        var last = Date.distantPast
        for key in ([person.name] + person.aliases).map(TextFold.key) where !key.isEmpty {
            for meeting in byName[key] ?? [] where seen.insert(meeting.uid).inserted {
                last = max(last, meeting.date)
            }
        }
        return (seen.count, last)
    }
}

/// You: your name and nicknames beside your initials, in the color your lines have in transcripts.
private struct YouCard: View {
    @Bindable var recorder: RecorderModel
    @State private var nicknames = ""

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Monogram(name: recorder.me?.name ?? "", label: SpeakerLabel.me, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                TextField("Your name", text: name, prompt: Text(NSFullUserName().isEmpty ? "Your name" : NSFullUserName()))
                    .font(.title2.weight(.semibold))
                HStack(spacing: 5) {
                    Text("Also called").foregroundStyle(.secondary)
                    TextField("Also called", text: $nicknames, prompt: Text("Nicknames, separated by commas"))
                }
                Text("Your microphone is always you, and your name is never given to anyone else.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .textFieldStyle(.plain)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quinary, in: RoundedRectangle(cornerRadius: 12))
        .onAppear { nicknames = recorder.settings.me?.aliases.joined(separator: ", ") ?? "" }
        .onChange(of: nicknames) { _, typed in
            let aliases = typed.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var me = recorder.settings.me ?? Person(name: recorder.me?.name ?? "")
            guard me.aliases != aliases else { return }
            me.aliases = aliases
            recorder.settings.me = me
        }
    }

    private var name: Binding<String> {
        Binding(
            get: { recorder.settings.me?.name ?? "" },
            set: { name in
                var me = recorder.settings.me ?? Person(name: "")
                me.name = name
                recorder.settings.me = me
            })
    }
}

/// A person's initials on their speaker color: the color their lines have in transcripts.
private struct Monogram: View {
    let name: String
    /// The speaker label that goes with the name ("ME" for you), for the color.
    var label = ""
    var size: CGFloat

    var body: some View {
        let initials = Self.initials(name)
        ZStack {
            if initials.isEmpty {
                Circle().fill(.quaternary)
                Image(systemName: "person.fill")
                    .font(.system(size: size * 0.45))
                    .foregroundStyle(.secondary)
            } else {
                Circle().fill(SpeakerColor.color(name: name, label: label).gradient)
                Text(initials)
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .minimumScaleFactor(0.5)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// "Marie-Ève Caron" -> "MC", "Jonathan" -> "J".
    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace).filter { $0.first?.isLetter ?? false }
        guard let first = words.first?.first else { return "" }
        guard words.count > 1, let last = words.last?.first else { return String(first).uppercased() }
        return (String(first) + String(last)).uppercased()
    }
}

/// The Mac search field, for filtering a list in place.
private struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeNSView(context: Context) -> NSSearchField {
        let field = NSSearchField()
        field.placeholderString = prompt
        field.delegate = context.coordinator
        field.target = context.coordinator
        field.action = #selector(Coordinator.changed(_:))
        return field
    }

    func updateNSView(_ field: NSSearchField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSSearchField { text.wrappedValue = field.stringValue }
        }

        /// The clear button sends the action, not a text change.
        @objc func changed(_ sender: NSSearchField) { text.wrappedValue = sender.stringValue }
    }
}

// MARK: - Languages

/// The languages spoken in meetings, as hints for the transcription, and the summary's language.
private struct LanguagesPane: View {
    @Bindable var recorder: RecorderModel

    var body: some View {
        Form {
            Section {
                Picker("Main language", selection: mainLanguage) {
                    Text("Detect automatically").tag(String?.none)
                    Divider()
                    ForEach(Languages.byName(Languages.spoken), id: \.self) { code in
                        Text(Languages.name(code)).tag(String?.some(code))
                    }
                }
                // The speech service takes other languages only with a main one.
                if !spoken.isEmpty {
                    LabeledContent("Other languages") {
                        HStack(spacing: 6) {
                            ForEach(spoken.dropFirst(), id: \.self) { code in
                                PersonChip(name: Languages.name(code)) {
                                    recorder.settings.spokenLanguages.removeAll { $0 == code }
                                }
                            }
                            Menu {
                                ForEach(Languages.byName(Languages.spoken.filter { !spoken.contains($0) }), id: \.self) { code in
                                    Button(Languages.name(code)) { recorder.settings.spokenLanguages.append(code) }
                                }
                            } label: {
                                Image(systemName: "plus")
                            }
                            .menuStyle(.borderlessButton)
                            .menuIndicator(.hidden)
                            .fixedSize()
                            .help("Add a language")
                        }
                    }
                }
            } header: {
                Text("Transcription")
            } footer: {
                footnote("Detection handles most meetings, mixed ones too. Name the languages if one is often misheard. Applies to meetings transcribed from now on.")
            }

            Section {
                Picker("Write summaries in", selection: summaryLanguage) {
                    Text(Languages.name(Languages.english)).tag(Languages.english)
                    Divider()
                    ForEach(summaryChoices, id: \.self) { code in
                        Text(Languages.name(code)).tag(code)
                    }
                }
            } header: {
                Text("Summary")
            } footer: {
                footnote("Applies to summaries written from now on. To change one already written, open it and click Regenerate. The headings in exported files stay in English.")
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: paneWidth, height: 330)
    }

    private var spoken: [String] { recorder.settings.spokenLanguages }

    /// Picking a main language keeps the others; detecting drops them all.
    private var mainLanguage: Binding<String?> {
        Binding(
            get: { recorder.settings.spokenLanguages.first },
            set: { code in
                guard let code else {
                    recorder.settings.spokenLanguages = []
                    return
                }
                recorder.settings.spokenLanguages = [code] + spoken.dropFirst().filter { $0 != code }
            })
    }

    private var summaryLanguage: Binding<String> {
        Binding(
            get: { recorder.settings.summaryLanguageCode },
            set: { recorder.settings.summaryLanguage = $0 == Languages.english ? nil : $0 })
    }

    /// Every language but English (first in the menu), plus the saved one if it isn't in the list.
    private var summaryChoices: [String] {
        let saved = recorder.settings.summaryLanguageCode
        let codes = Languages.written.contains(saved) ? Languages.written : Languages.written + [saved]
        return Languages.byName(codes.filter { $0 != Languages.english })
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Export

private struct ExportPane: View {
    @Bindable var recorder: RecorderModel

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    if let folder = recorder.settings.exportFolderURL {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
                            .resizable()
                            .frame(width: 36, height: 36)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.lastPathComponent)
                            Text((folder.path as NSString).abbreviatingWithTildeInPath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button("Show in Finder") { NSWorkspace.shared.open(folder) }
                        Button("Change…") { _ = LibraryModel.chooseExportFolder() }
                    } else {
                        Image(systemName: "folder.badge.questionmark")
                            .font(.title)
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                        Text("No folder chosen").foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose…") { _ = LibraryModel.chooseExportFolder() }
                    }
                }
            } footer: {
                Text("Each exported meeting is saved here as one Markdown file: title, date, people, summary, notes, and the transcript with names. Export with the Export button, or by right-clicking a meeting. An Obsidian vault works well.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: paneWidth, height: 150)
    }
}

// MARK: - API keys

private struct KeysPane: View {
    var body: some View {
        Form {
            Section {
                KeyRow(name: .elevenlabs, label: "ElevenLabs", purpose: "Transcribes the audio")
                KeyRow(name: .anthropic, label: "Anthropic", purpose: "Names the speakers and writes the summary")
            } footer: {
                Text("Saved in your Keychain, shared with the command-line tool. The first time AudioBot uses a key saved by the command-line tool, macOS asks for access: choose Always Allow.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
        .scrollDisabled(true)
        .frame(width: paneWidth, height: 185)
    }
}

/// One API key: saved or missing, and a field to paste one. Checking doesn't read the key, so it
/// never makes macOS ask for Keychain access.
private struct KeyRow: View {
    let name: SecretName
    let label: String
    let purpose: String
    @State private var isSet: Bool?
    @State private var replacing = false
    @State private var value = ""
    @State private var error: String?
    @FocusState private var fieldFocused: Bool

    var body: some View {
        LabeledContent {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 8) {
                    switch isSet {
                    case true? where !replacing:
                        Label("Saved", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Button("Replace…") {
                            replacing = true
                            fieldFocused = true
                        }
                    case nil:
                        ProgressView().controlSize(.small)
                    default:
                        if isSet == false {
                            Label("Missing", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                        SecureField("Key", text: $value, prompt: Text("Paste the key"))
                            .labelsHidden()
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 170)
                            .focused($fieldFocused)
                            .onSubmit(save)
                        if replacing {
                            Button("Cancel") {
                                replacing = false
                                value = ""
                                error = nil
                            }
                        }
                        Button("Save", action: save)
                            .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
                if let error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
        } label: {
            Text(label)
            Text(purpose)
        }
        .task { await refresh() }
    }

    private func refresh() async {
        let name = self.name
        isSet = await Task.detached { Secrets.isSet(name) }.value
    }

    private func save() {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let name = self.name
        Task {
            do {
                try await Task.detached { try Secrets.set(name, value: key) }.value
                value = ""
                error = nil
                replacing = false
            } catch {
                self.error = "Could not save the key: \(error.localizedDescription)"
            }
            await refresh()
        }
    }
}
