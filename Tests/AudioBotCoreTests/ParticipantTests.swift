import Foundation
import Testing
@testable import AudioBotCore

@Suite struct SettingsTests {
    let settings = AppSettings(
        me: Person(name: "Frederic Gagnon", aliases: ["Fred"]),
        people: [Person(name: "Jonathan Pelletier", aliases: ["Jo", "Joe"]),
                 Person(name: "Alexandre Ouellet", aliases: ["Sacha"]),
                 Person(name: "Marie-Ève Caron")])

    @Test func readsAnOlderFileWithoutPeople() throws {
        let old = #"{"me":{"name":"Frederic Gagnon","aliases":["Fred"]}}"#
        let decoded = try JSONFiles.decoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(decoded.me?.name == "Frederic Gagnon")
        #expect(decoded.people.isEmpty)
    }

    @Test func languagesDefaultToDetectingAndEnglish() throws {
        let old = #"{"me":{"name":"Frederic Gagnon","aliases":["Fred"]}}"#
        let decoded = try JSONFiles.decoder().decode(AppSettings.self, from: Data(old.utf8))
        #expect(decoded.spokenLanguages.isEmpty)
        #expect(decoded.providerSettings.languages == nil)
        #expect(decoded.summaryLanguageCode == "en")
        #expect(AppSettings(summaryLanguage: " ").summaryLanguageCode == "en")
    }

    @Test func spokenLanguagesAreTheTranscriptionHints() throws {
        let s = AppSettings(spokenLanguages: ["fr", "en"], summaryLanguage: "fr-CA")
        #expect(s.providerSettings.languages == ["fr", "en"])
        let saved = try JSONFiles.decoder().decode(AppSettings.self, from: JSONFiles.encoder().encode(s))
        #expect(saved.spokenLanguages == ["fr", "en"])
        #expect(saved.summaryLanguageCode == "fr-CA")
    }

    @Test func everyOfferedLanguageHasAName() {
        for code in Languages.written { #expect(Languages.name(code) != code, "no name for \(code)") }
        #expect(Languages.name("fr") == "French")
        #expect(Languages.byName(["fr", "de", "en"]) == ["en", "fr", "de"])
    }

    @Test func meFallsBackToTheMacAccountName() {
        #expect(AppSettings().resolvedMe?.name == NSFullUserName())
        #expect(AppSettings(me: Person(name: "  ")).resolvedMe?.name == NSFullUserName())
        #expect(settings.resolvedMe?.name == "Frederic Gagnon")
    }

    @Test func remembersForgetsAndFindsByAlias() {
        var s = settings
        s.remember(Person(name: "jonathan pelletier", aliases: ["Johnny", "jo"]))
        #expect(s.people.count == 3)
        #expect(s.person(named: "Johnny")?.name == "Jonathan Pelletier")
        #expect(s.person(named: "JOE")?.name == "Jonathan Pelletier")
        #expect(s.person(named: "Jon") == nil)  // exact names and aliases only
        s.forget("Alexandre Ouellet")
        #expect(s.person(named: "Sacha") == nil)
        #expect(s.aliases(for: ["Jonathan Pelletier", "Marie-Ève Caron", "Nobody"]) == ["Jonathan Pelletier": ["Jo", "Joe", "Johnny"]])
    }

    @Test func addingParticipantsUsesFullNamesAndSkipsYouAndDuplicates() {
        var list: [String] = []
        #expect(ParticipantList.add("Jo", to: &list, settings: settings) == "Jonathan Pelletier")
        #expect(ParticipantList.add(" jonathan pelletier ", to: &list, settings: settings) == nil)
        #expect(ParticipantList.add("Fred", to: &list, settings: settings) == nil)
        #expect(ParticipantList.add("Frederic Gagnon", to: &list, settings: settings) == nil)
        #expect(ParticipantList.add("Brenda Rivera", to: &list, settings: settings) == "Brenda Rivera")
        #expect(ParticipantList.add("  ", to: &list, settings: settings) == nil)
        #expect(list == ["Jonathan Pelletier", "Brenda Rivera"])
    }

    @Test func suggestsByNameAliasOrLastName() {
        let names = { (text: String, list: [String]) in
            ParticipantList.suggestions(for: text, excluding: list, settings: self.settings).map(\.name)
        }
        #expect(names("sa", []) == ["Alexandre Ouellet"])
        #expect(names("car", []) == ["Marie-Ève Caron"])
        #expect(names("marie eve", []) == ["Marie-Ève Caron"])
        #expect(names("", ["Alexandre Ouellet"]) == ["Jonathan Pelletier", "Marie-Ève Caron"])
        #expect(names("zz", []).isEmpty)
    }
}

@Suite struct ParticipantFlowTests {
    @Test func resolverPromptListsNicknames() {
        let merged = MergedTranscript(provider: "t", utterances: [Utterance(speaker: "A", start: 0, end: 1, text: "Salut")], droppedEchoes: [])
        let input = SpeakerResolver.Input(merged: merged, me: Person(name: "Frederic Gagnon"),
                                          participants: ["Jonathan Pelletier", "Alexandre Ouellet"],
                                          participantAliases: ["Jonathan Pelletier": ["Jo", "Joe"]])
        let prompt = SpeakerResolver.prompt(input, guesses: [:])
        #expect(prompt.contains("Jonathan Pelletier (also called Jo, Joe); Alexandre Ouellet"))
    }

    @Test func participantsAreSavedToTheMeetingAsTheyChange() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("participants-\(UUID().uuidString)")
        var options = RecordingOptions()
        options.participants = ["Alexandre Ouellet"]
        let session = try RecordingSession(root: root, options: options)
        session.setParticipants(["Alexandre Ouellet", "Jonathan Pelletier"])
        let meta = try JSONFiles.read(MeetingMeta.self, from: session.folder.meta)
        #expect(meta.participants == ["Alexandre Ouellet", "Jonathan Pelletier"])
        #expect(session.currentParticipants == ["Alexandre Ouellet", "Jonathan Pelletier"])
    }

    @Test func titleIsSavedToTheMeetingAsItChanges() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("title-\(UUID().uuidString)")
        let session = try RecordingSession(root: root, options: RecordingOptions())
        session.setTitle("  Budget review ")
        #expect(try JSONFiles.read(MeetingMeta.self, from: session.folder.meta).title == "Budget review")
        #expect(session.currentTitle == "Budget review")
        session.setTitle(" ")
        #expect(try JSONFiles.read(MeetingMeta.self, from: session.folder.meta).title == nil)
        #expect(session.currentTitle == nil)
    }
}
