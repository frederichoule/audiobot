import Testing
@testable import AudioBotCore

@Suite struct NameMatchTests {
    let me = Person(name: "Frederic Gagnon", aliases: ["Fred"])

    @Test func shortFormsStillMatch() {
        #expect(me.matches("Fred"))
        #expect(me.matches("Frédéric"))
        #expect(me.matches("Frederic Gagnon"))
    }

    @Test func aLongerDifferentFirstNameIsSomeoneElse() {
        // "Frédérique" starts with "Frederic", but she is another person.
        #expect(!me.matches("Frédérique Morin"))
    }
}
