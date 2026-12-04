import Foundation

/// A person: the name used in invites, plus the other names people use for them.
public struct Person: Codable, Sendable, Equatable, Hashable {
    /// Full name as it appears in invites, e.g. "Marie Tremblay".
    public var name: String
    /// Other names people use, e.g. ["Fred"].
    public var aliases: [String]

    public init(name: String, aliases: [String] = []) {
        self.name = name
        self.aliases = aliases
    }

    /// True when `candidate` names this person: the full name, an alias, or the same first name
    /// (or a short form of it: "Fred" for "Frédéric"). A matching last name alone does not count.
    public func matches(_ candidate: String) -> Bool {
        let tokens = TextFold.tokens(candidate)
        guard let first = tokens.first else { return false }
        let key = tokens.joined(separator: " ")
        if key == TextFold.key(name) { return true }
        if aliases.contains(where: { TextFold.key($0) == key || TextFold.key($0) == first }) { return true }
        guard let myFirst = TextFold.tokens(name).first else { return false }
        if first == myFirst { return true }
        // Short forms: one first name is the start of the other, at least 3 letters.
        let (short, long) = first.count <= myFirst.count ? (first, myFirst) : (myFirst, first)
        return short.count >= 3 && long.hasPrefix(short)
    }

    /// True when `candidate` is exactly this person's name or one of their aliases (no short forms).
    public func isNamed(_ candidate: String) -> Bool {
        let key = TextFold.key(candidate)
        return !key.isEmpty && (key == TextFold.key(name) || aliases.contains { TextFold.key($0) == key })
    }
}

/// Settings shared by the app and the command-line tool:
/// ~/Library/Application Support/AudioBot/settings.json
public struct AppSettings: Codable, Sendable, Equatable {
    /// You: the person recording. Your voice is always the "Me" track.
    public var me: Person?
    /// People you meet, to pick from when listing who is in a meeting. Their aliases also help
    /// name speakers ("Jo" for Jonathan Pelletier).
    public var people: [Person]
    /// Where each generated summary is also saved as a Markdown file (with the transcript). Nil:
    /// not saved.
    public var exportFolder: String?
    /// The languages spoken in your meetings, main one first, as codes ("fr", "en"). Empty: the
    /// speech service detects them (the default).
    public var spokenLanguages: [String]
    /// The language summaries are written in ("fr", "pt-BR"). Nil: English.
    public var summaryLanguage: String?

    public init(me: Person? = nil, people: [Person] = [], exportFolder: String? = nil,
                spokenLanguages: [String] = [], summaryLanguage: String? = nil) {
        self.me = me
        self.people = people
        self.exportFolder = exportFolder
        self.spokenLanguages = spokenLanguages
        self.summaryLanguage = summaryLanguage
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        me = try c.decodeIfPresent(Person.self, forKey: .me)
        people = try c.decodeIfPresent([Person].self, forKey: .people) ?? []
        exportFolder = try c.decodeIfPresent(String.self, forKey: .exportFolder)
        spokenLanguages = try c.decodeIfPresent([String].self, forKey: .spokenLanguages) ?? []
        summaryLanguage = try c.decodeIfPresent(String.self, forKey: .summaryLanguage)
    }

    /// The summary language's code: English unless another was picked.
    public var summaryLanguageCode: String {
        guard let code = summaryLanguage?.trimmingCharacters(in: .whitespaces), !code.isEmpty else {
            return Languages.english
        }
        return code
    }

    /// The speech service's settings: the spoken languages as hints, or none so it detects them.
    public var providerSettings: ProviderSettings {
        var settings = ProviderSettings()
        settings.languages = spokenLanguages.isEmpty ? nil : spokenLanguages
        return settings
    }

    /// The export folder as a URL, with `~` expanded.
    public var exportFolderURL: URL? {
        guard let path = exportFolder?.trimmingCharacters(in: .whitespaces), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
    }

    /// You, as set in the settings; otherwise the full name of this Mac's user account.
    public var resolvedMe: Person? {
        if let me, !me.name.trimmingCharacters(in: .whitespaces).isEmpty { return me }
        let account = NSFullUserName().trimmingCharacters(in: .whitespaces)
        return account.isEmpty ? nil : Person(name: account)
    }

    /// The known person with this exact name or alias.
    public func person(named name: String) -> Person? {
        people.first { $0.isNamed(name) }
    }

    /// Adds a person, or adds aliases to the one already known by that name.
    public mutating func remember(_ person: Person) {
        if let i = people.firstIndex(where: { TextFold.key($0.name) == TextFold.key(person.name) }) {
            for alias in person.aliases where !people[i].isNamed(alias) {
                people[i].aliases.append(alias)
            }
        } else {
            people.append(person)
        }
    }

    public mutating func forget(_ name: String) {
        people.removeAll { TextFold.key($0.name) == TextFold.key(name) }
    }

    /// Known aliases for each of these names, for the speaker resolver.
    public func aliases(for names: [String]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for name in names {
            if let p = people.first(where: { TextFold.key($0.name) == TextFold.key(name) }), !p.aliases.isEmpty {
                result[name] = p.aliases
            }
        }
        return result
    }

    public static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AudioBot/settings.json")
    }

    public static func load() -> AppSettings {
        (try? JSONFiles.read(AppSettings.self, from: url)) ?? AppSettings()
    }

    public func save() throws {
        try FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONFiles.write(self, to: Self.url)
    }
}

/// The list of people in a meeting, as typed by the user.
public enum ParticipantList {
    /// Adds `typed` to `list`: the known person's full name when it matches a name or alias, nothing
    /// when it is you or already listed. Returns the name added, if any.
    public static func add(_ typed: String, to list: inout [String], settings: AppSettings) -> String? {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let me = settings.resolvedMe, me.isNamed(trimmed) { return nil }
        let name = settings.person(named: trimmed)?.name ?? trimmed
        guard !list.contains(where: { TextFold.key($0) == TextFold.key(name) }) else { return nil }
        list.append(name)
        return name
    }

    /// Known people whose name or alias starts with `text`, not yet in `list`.
    public static func suggestions(for text: String, excluding list: [String], settings: AppSettings,
                                   limit: Int = 6) -> [Person] {
        let typed = TextFold.key(text)
        let listed = Set(list.map(TextFold.key))
        return settings.people.filter { p in
            guard !listed.contains(TextFold.key(p.name)) else { return false }
            guard !typed.isEmpty else { return true }
            return ([p.name] + p.aliases).contains { candidate in
                let key = TextFold.key(candidate)
                return key.hasPrefix(typed) || key.split(separator: " ").contains { $0.hasPrefix(typed) }
            }
        }.prefix(limit).map { $0 }
    }
}
