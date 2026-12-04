import Foundation
import Testing
@testable import AudioBotCore

private let me = Person(name: "Frederic Gagnon", aliases: ["Fred"])

private func utterance(_ speaker: String, _ start: Double, _ text: String) -> Utterance {
    Utterance(speaker: speaker, start: start, end: start + 2, text: text)
}

private let merged = MergedTranscript(provider: "elevenlabs", utterances: [
    utterance("A", 1, "Salut tout le monde."),
    utterance("ME", 3.5, "Salut Julie."),
    utterance("B", 6, "Hey, ça va?"),
    utterance("A", 9, "On commence?"),
], droppedEchoes: [])

@Suite struct SpeakerNamingTests {
    @Test func userChoicesComeFirstThenTheResolver() {
        var edits = SpeakerEdits()
        edits.voices["B"] = "Julie Fortin"
        let naming = SpeakerNaming(me: me, resolved: ["A": "Richard Saint-Pierre", "B": "Someone Else"], edits: edits)
        let t = NamedTranscript(merged: merged, naming: naming)
        #expect(t.blocks.map(\.displayName) == ["Richard Saint-Pierre", "Frederic Gagnon", "Julie Fortin", "Richard Saint-Pierre"])
        #expect(t.speakers == ["Richard Saint-Pierre", "Frederic Gagnon", "Julie Fortin"])
    }

    @Test func aBlockCanHaveItsOwnName() {
        var edits = SpeakerEdits()
        edits.blocks["A@9000"] = "Julie Fortin"  // the service mixed two people into voice A
        edits.blocks["ME@3500"] = "Marc Tremblay"   // someone in the room spoke into the mic
        let naming = SpeakerNaming(me: me, resolved: ["A": "Richard Saint-Pierre"], edits: edits)
        let t = NamedTranscript(merged: merged, naming: naming)
        #expect(t.blocks.map(\.displayName) == ["Richard Saint-Pierre", "Marc Tremblay", "Speaker B", "Julie Fortin"])
        #expect(t.blocks.map(\.hasOwnName) == [false, true, false, true])
    }

    @Test func aNameTheUserGaveElsewhereIsTakenOffTheResolversVoice() {
        var edits = SpeakerEdits()
        edits.voices["B"] = "Richard Saint-Pierre"
        let naming = SpeakerNaming(me: me, resolved: ["A": "Richard Saint-Pierre"], edits: edits)
        #expect(naming.voiceName("A") == nil)
        #expect(naming.voiceName("B") == "Richard Saint-Pierre")
    }

    @Test func emptyMeansUnknown() {
        var edits = SpeakerEdits()
        edits.voices["A"] = ""
        let naming = SpeakerNaming(me: me, resolved: ["A": "Richard Saint-Pierre"], edits: edits)
        #expect(naming.voiceName("A") == nil)
        #expect(NamedTranscript(merged: merged, naming: naming).blocks[0].displayName == "Speaker A")
    }

    @Test func blockKeysAreStableAndUnique() {
        let twice = MergedTranscript(provider: "elevenlabs", utterances: [utterance("A", 1, "x"), utterance("A", 1, "y")],
                                     droppedEchoes: [])
        let naming = SpeakerNaming(me: me, resolved: [:])
        let keys = NamedTranscript(merged: twice, naming: naming).blocks.map(\.key)
        #expect(keys == ["A@1000", "A@1000#2"])
        #expect(NamedTranscript(merged: twice, naming: naming).blocks.map(\.key) == keys)
    }

    @Test func theResolverKeepsTheUsersNames() {
        var names = ["A": "Julie Fortin", "B": "Richard Saint-Pierre"]
        var warnings: [String] = []
        SpeakerResolver.applyConfirmed(["B": "Julie Fortin"], labels: ["A", "B", "ME"], to: &names, warnings: &warnings)
        #expect(names == ["B": "Julie Fortin"])
        #expect(warnings.count == 2)
    }
}

@Suite struct LibraryAndSummaryTests {
    private let startedAt = Date(timeIntervalSince1970: 1_796_000_000)

    private func makeMeeting(title: String? = nil, uid: String? = nil) throws -> MeetingFolder {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-tests-\(UUID().uuidString)")
        let folder = try MeetingFolder.create(root: root, startedAt: startedAt, title: title)
        let meta = MeetingMeta(id: folder.id, title: title, startedAt: startedAt, endedAt: startedAt.addingTimeInterval(600),
                               audioSource: "global", tappedProcesses: [], voiceProcessing: false, tracks: [],
                               display: nil, frameCount: 0, participants: ["Frederic Gagnon", "Julie Fortin"], uid: uid)
        try JSONFiles.write(meta, to: folder.meta)
        try JSONFiles.write(merged, to: folder.merged(provider: "elevenlabs"))
        return folder
    }

    private let summary = MeetingSummary(
        suggestedTitle: "Orbit kickoff", tldr: "We agreed to build Orbit.",
        topics: [.init(title: "Scope", points: ["Push notifications first."])],
        decisions: ["Build a prototype."],
        actionItems: [.init(task: "Find a weather data source", owner: "Frederic Gagnon", due: "Friday (2026-12-05)"),
                      .init(task: "Book the next meeting", owner: nil, due: nil)],
        openQuestions: [])

    @Test func scanGivesOldFoldersAUidOnce() throws {
        let folder = try makeMeeting(title: "Weekly sync")
        let rows = MeetingLibrary.scan(root: folder.url.deletingLastPathComponent())
        let row = try #require(rows.first)
        #expect(row.title == "Weekly sync")
        #expect(row.transcribed && !row.named && !row.summarized && row.ended)
        let saved = try JSONFiles.read(MeetingMeta.self, from: folder.meta).uid
        #expect(saved == row.uid)
        #expect(MeetingLibrary.scan(root: folder.url.deletingLastPathComponent()).first?.uid == row.uid)
    }

    @Test func summaryGoesOutOfDateWithTheReason() throws {
        let folder = try makeMeeting()
        var content = try MeetingContent.load(folder, settings: AppSettings(me: me))
        #expect(content.participants == ["Julie Fortin"])  // the recorder is left out
        let inputs = try #require(content.summaryInputs(model: "m"))
        content.summary = SummaryFile(generatedAt: Date(), inputs: inputs, summary: summary)
        #expect(content.summaryChanges(model: "m").isEmpty)

        content.edits.voices["B"] = "Julie Fortin"
        content.notes = "Ship on Friday"
        #expect(content.summaryChanges(model: "m") == ["The transcript or speaker names changed", "The notes changed"])
    }

    @Test func summaryIsWrittenInTheSettingsLanguageWithoutFlaggingOlderOnes() throws {
        let folder = try makeMeeting()
        let english = try MeetingContent.load(folder, settings: AppSettings(me: me))
        let old = try #require(english.summaryInputs(model: "m"))
        #expect(old.language == "en")

        var french = try MeetingContent.load(folder, settings: AppSettings(me: me, summaryLanguage: "fr"))
        #expect(french.summaryLanguage == "fr")
        #expect(french.summaryInputs(model: "m")?.language == "fr")
        // A summary made before the language could be picked is English, and stays up to date.
        var legacy = old
        legacy.language = nil
        #expect(legacy.languageCode == "en")
        french.summary = SummaryFile(generatedAt: Date(), inputs: legacy, summary: summary)
        #expect(french.summaryChanges(model: "m").isEmpty)
    }

    @Test func summaryPromptNamesTheLanguage() {
        // English: word for word the prompt from before the language could be picked.
        #expect(Summarizer.systemPrompt(language: "en").contains(
            "both mixed within a sentence. Always write in English. Keep people's names exactly as given."))
        #expect(Summarizer.systemPrompt(language: "fr-CA").contains("Always write in French (Canada). Keep"))
    }

    private func headings(_ text: String) -> [String] {
        text.split(separator: "\n").map(String.init).filter { $0.hasPrefix("#") }
    }

    @Test func markdownIsOneWellDefinedFile() throws {
        var content = try MeetingContent.load(try makeMeeting(uid: "U1"), settings: AppSettings(me: me))
        content.summary = SummaryFile(generatedAt: Date(), inputs: try #require(content.summaryInputs(model: "m")), summary: summary)
        content.notes = "Ship on Friday"
        let text = MarkdownExporter.render(content)
        #expect(text.hasPrefix("---\ntitle: \"Orbit kickoff\"\ndate: "))
        #expect(text.contains("\nduration_minutes: 10\npeople:\n  - \"Frederic Gagnon\"\n  - \"Julie Fortin\"\naudiobot_id: \"U1\"\nsource: AudioBot\ntags: [meeting]\n---\n"))
        #expect(headings(text) == ["# Orbit kickoff", "## Summary", "### TL;DR", "### Key points", "#### Scope", "### Decisions",
                                   "### Action items", "### Open questions", "## Notes", "## Transcript"])
        #expect(text.contains("#### Scope\n\n- Push notifications first.\n\n### Decisions"))
        #expect(text.contains("- [ ] Find a weather data source — **Frederic Gagnon** (Friday (2026-12-05))\n- [ ] Book the next meeting\n"))
        #expect(text.contains("### Open questions\n\n_None._\n\n## Notes\n\nShip on Friday\n\n## Transcript"))
        #expect(text.contains("**[00:00:03] Frederic Gagnon:** Salut Julie.\n\n**[00:00:06] Speaker B:** Hey, ça va?"))
        #expect(text.hasSuffix("On commence?\n"))
        #expect(MarkdownExporter.fileName(title: "Q4: budget/plan", startedAt: startedAt).hasSuffix(" Q4 budget plan.md"))
    }

    @Test func aMeetingWithNothingYetKeepsTheSameShape() throws {
        let folder = try makeMeeting()
        try FileManager.default.removeItem(at: folder.merged(provider: "elevenlabs"))
        let content = try MeetingContent.load(folder, settings: AppSettings(me: me))
        let text = MarkdownExporter.render(content)
        #expect(headings(text) == ["# Untitled meeting", "## Summary", "## Notes", "## Transcript"])
        #expect(text.contains("## Summary\n\n_No summary._\n\n## Notes\n\n_No notes._\n\n## Transcript\n\n_Not transcribed._\n"))
        #expect(MarkdownExporter.target(content, in: URL(fileURLWithPath: "/x")).lastPathComponent.range(of: #"^\d{4}-\d\d-\d\d \d{4}\.md$"#, options: .regularExpression) != nil)
    }

    @Test func exportReplacesItsOwnFileButNotAnEditedOne() throws {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-export-\(UUID().uuidString)")
        var content = try MeetingContent.load(try makeMeeting(), settings: AppSettings(me: me))
        content.summary = SummaryFile(generatedAt: Date(), inputs: try #require(content.summaryInputs(model: "m")), summary: summary)
        content.export = try MarkdownExporter.export(content, to: out)
        let first = try #require(content.export?.path)
        #expect(first.hasSuffix("Orbit kickoff.md"))
        let saved = try #require(ExportRecord.load(content.folder))
        #expect(saved.path == first && saved.sha == content.export?.sha)
        #expect(MarkdownExporter.editedFile(content, in: out) == nil)

        // Renamed: the untouched old file goes away.
        content.meta.title = "Orbit"
        content.export = try MarkdownExporter.export(content, to: out)
        #expect(!FileManager.default.fileExists(atPath: first))
        let second = try #require(content.export?.path)

        // The user edits the file: exporting again would replace their edits, so the app asks.
        try Data("my edits".utf8).write(to: URL(fileURLWithPath: second))
        #expect(MarkdownExporter.editedFile(content, in: out)?.path == second)

        // The title changes again: their file stays.
        content.meta.title = "Orbit app"
        content.export = try MarkdownExporter.export(content, to: out)
        #expect(FileManager.default.fileExists(atPath: second))

        // Another export folder: the file in the old one stays too.
        let elsewhere = out.appendingPathComponent("elsewhere")
        let third = try #require(content.export?.path)
        content.export = try MarkdownExporter.export(content, to: elsewhere)
        #expect(FileManager.default.fileExists(atPath: third))
    }

    @Test func theListAndTheMeetingKnowWhetherItIsExported() throws {
        let folder = try makeMeeting(title: "Weekly sync")
        let root = folder.url.deletingLastPathComponent()
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-export-\(UUID().uuidString)")
        var content = try MeetingContent.load(folder, settings: AppSettings(me: me))
        #expect(content.exportState == .notExported)
        #expect(MeetingLibrary.scan(root: root).first?.exported == false)

        let record = try MarkdownExporter.exportSaved(folder, settings: AppSettings(me: me), to: out)
        content = try MeetingContent.load(folder, settings: AppSettings(me: me))
        #expect(content.exportState == .current(record.url))
        #expect(MeetingLibrary.scan(root: root).first?.exported == true)

        content.notes = "Ship on Friday"
        #expect(content.exportState == .changed(record.url))

        #expect(MeetingLibrary.scan(root: root).first?.exportFile == record.url)

        // Another tool picks the file up from the export folder: the meeting is still exported.
        try FileManager.default.removeItem(at: record.url)
        #expect(content.exportState == .changed(record.url))
        content.notes = ""
        #expect(content.exportState == .current(record.url))
        let row = try #require(MeetingLibrary.scan(root: root).first)
        #expect(row.exported && row.exportFile == nil)
    }

    @Test func renamingKeepsTheSummaryUpToDate() throws {
        var content = try MeetingContent.load(try makeMeeting(), settings: AppSettings(me: me))
        content.summary = SummaryFile(generatedAt: Date(), inputs: try #require(content.summaryInputs(model: "m")), summary: summary)
        content.meta.title = "Another title"
        #expect(content.summaryChanges(model: "m").isEmpty)
        content.notes = "Ship on Friday"
        #expect(content.summaryChanges(model: "m") == ["The notes changed"])
    }

    @Test func summaryAnswerDecodes() throws {
        let json = """
        {"suggestedTitle":"T","tldr":"x","topics":[{"title":"a","points":["b"]}],"decisions":[],
         "actionItems":[{"task":"t","owner":null,"due":null}],"openQuestions":["q"]}
        """
        let decoded = try JSONDecoder().decode(MeetingSummary.self, from: Data(json.utf8))
        #expect(decoded.actionItems.first?.owner == nil)
        #expect(Summarizer.schema["required"] as? [String] == ["suggestedTitle", "tldr", "topics", "decisions", "actionItems", "openQuestions"])
    }
}
