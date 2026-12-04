import CryptoKit
import Foundation

/// Speaker names the user chose, on top of the resolver's. Saved in `speaker-edits-<provider>.json`;
/// the pipeline never writes this file, so running the resolver again keeps the user's choices.
public struct SpeakerEdits: Codable, Sendable, Equatable {
    /// Which transcription these edits belong to (a hash of the transcript files). Voice labels
    /// mean nothing after a new transcription.
    public var basis: String?
    /// Voice label -> the name for every block of that voice. "" means "unknown" (the resolver's
    /// name is not used). Never holds "ME": the mic is always the recorder.
    public var voices: [String: String]
    /// Block key (`NamedBlock.key`) -> the name for that block only. "" means "unknown".
    public var blocks: [String: String]

    public init(basis: String? = nil, voices: [String: String] = [:], blocks: [String: String] = [:]) {
        self.basis = basis
        self.voices = voices
        self.blocks = blocks
    }

    public var isEmpty: Bool { voices.isEmpty && blocks.isEmpty }

    /// The edits saved for the folder's current transcription. Edits made for an earlier
    /// transcription are ignored.
    public static func load(_ folder: MeetingFolder, provider: String) -> SpeakerEdits {
        let current = basis(folder, provider: provider)
        guard let saved = try? JSONFiles.read(SpeakerEdits.self, from: folder.speakerEdits(provider: provider)),
              saved.basis == nil || saved.basis == current else {
            return SpeakerEdits(basis: current)
        }
        return saved
    }

    public func save(_ folder: MeetingFolder, provider: String) throws {
        var edits = self
        edits.basis = Self.basis(folder, provider: provider)
        try JSONFiles.write(edits, to: folder.speakerEdits(provider: provider))
    }

    /// A hash of the folder's transcript files, or nil when there is none.
    public static func basis(_ folder: MeetingFolder, provider: String) -> String? {
        var hasher = SHA256()
        var found = false
        for track in Track.allCases {
            if let data = try? Data(contentsOf: folder.transcript(provider: provider, track: track)) {
                hasher.update(data: data)
                found = true
            }
        }
        return found ? Hashing.hex(hasher.finalize()) : nil
    }

    /// Voice names the user chose (not "unknown"), for the resolver to take as facts.
    public var confirmedVoices: [String: String] {
        voices.filter { !$0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

/// Who said each block: the user's choices first, then the resolver's names.
public struct SpeakerNaming: Sendable {
    public var me: Person?
    /// The resolver's names by voice label (`ResolverReport.names`).
    public var resolved: [String: String]
    public var edits: SpeakerEdits

    public init(me: Person?, resolved: [String: String], edits: SpeakerEdits = SpeakerEdits()) {
        self.me = me
        self.resolved = resolved
        self.edits = edits
    }

    /// The name of a whole voice, or nil when unknown.
    /// Order: the user's name for the voice; then the resolver's, unless the user gave that name to
    /// another voice.
    public func voiceName(_ label: String) -> String? {
        if label == SpeakerLabel.me { return me?.name }
        if let chosen = edits.voices[label] {
            return chosen.isEmpty ? nil : chosen
        }
        guard let name = resolved[label] else { return nil }
        let takenElsewhere = edits.voices.contains { other, chosen in
            other != label && TextFold.key(chosen) == TextFold.key(name)
        }
        return takenElsewhere ? nil : name
    }

    /// The name for one block, or nil when unknown. The block's own name wins over its voice's.
    public func name(label: String, key: String) -> String? {
        if let chosen = edits.blocks[key] {
            return chosen.isEmpty ? nil : chosen
        }
        return voiceName(label)
    }

    /// What to show for a voice with no name: "Me" or "Speaker A".
    public static func placeholder(_ label: String) -> String {
        label == SpeakerLabel.me ? "Me" : "Speaker \(label)"
    }
}

/// One block of the transcript, with the name of who said it.
public struct NamedBlock: Sendable, Equatable, Identifiable {
    /// Stable while the transcription stays the same: "<label>@<start in ms>".
    public var key: String
    public var label: String
    /// Nil when unknown.
    public var name: String?
    public var start: Double
    public var end: Double
    public var text: String
    /// True when this block's name was chosen for it alone.
    public var hasOwnName: Bool

    public var id: String { key }
    public var isMe: Bool { label == SpeakerLabel.me }
    public var displayName: String { name ?? SpeakerNaming.placeholder(label) }
}

/// The merged transcript with a name on every block. Used by the app, the summary and the export.
public struct NamedTranscript: Sendable {
    public var blocks: [NamedBlock]

    public init(merged: MergedTranscript, naming: SpeakerNaming) {
        var seen: [String: Int] = [:]
        blocks = merged.utterances.map { u in
            var key = "\(u.speaker)@\(Int((u.start * 1000).rounded()))"
            if let n = seen[key] {  // two blocks of one voice starting at the same millisecond
                seen[key] = n + 1
                key += "#\(n + 1)"
            } else {
                seen[key] = 1
            }
            return NamedBlock(key: key, label: u.speaker, name: naming.name(label: u.speaker, key: key),
                              start: u.start, end: u.end, text: u.text,
                              hasOwnName: naming.edits.blocks[key] != nil)
        }
    }

    /// Voice labels in order of first appearance.
    public var labels: [String] {
        var seen = Set<String>()
        return blocks.compactMap { seen.insert($0.label).inserted ? $0.label : nil }
    }

    /// People who speak, by name, in order of first appearance (unknown voices left out).
    public var speakers: [String] {
        var seen = Set<String>()
        return blocks.compactMap { b in
            guard let name = b.name, seen.insert(TextFold.key(name)).inserted else { return nil }
            return name
        }
    }

    /// "[00:12:31] Name: text" lines.
    public func render() -> String {
        blocks.map { "[\(TimeFormat.hms($0.start))] \($0.displayName): \($0.text)" }.joined(separator: "\n")
    }
}

public enum Hashing {
    public static func sha256(_ data: Data) -> String {
        hex(SHA256.hash(data: data))
    }

    public static func sha256(_ text: String) -> String {
        sha256(Data(text.utf8))
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
