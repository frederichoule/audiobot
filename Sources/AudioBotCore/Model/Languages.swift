import Foundation

/// The languages offered in Settings, by code, with their English names.
public enum Languages {
    public static let english = "en"

    /// What the speech service can be told to listen for: ISO 639-1 codes, as ElevenLabs takes them.
    public static let spoken = ["ar", "cs", "da", "de", "el", "en", "es", "fi", "fr", "he", "hi", "id", "it", "ja",
                                "ko", "nl", "pl", "pt", "ru", "sv", "th", "tr", "uk", "vi", "zh"]

    /// What a summary can be written in: the same, plus a few regional variants.
    public static let written = spoken + ["en-GB", "fr-CA", "pt-BR", "zh-Hant"]

    /// "fr" -> "French", "fr-CA" -> "French (Canada)". The code itself when unknown.
    public static func name(_ code: String) -> String {
        Locale(identifier: "en").localizedString(forIdentifier: code) ?? code
    }

    /// The codes in the order of their names.
    public static func byName(_ codes: [String]) -> [String] {
        codes.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }
    }
}
