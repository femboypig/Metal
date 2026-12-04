#if canImport(Lyrics)
import Lyrics
#endif
#if canImport(Match)
import Match
#endif
import Foundation
import NaturalLanguage

struct VibeLanguageEvidence: Codable {
    let language: Language?
    let containsLyrics: Bool

    static func classify(_ document: LyricsDocument?) -> Self {
        guard let document else { return Self(language: nil, containsLyrics: false) }
        if document.instrumental { return Self(language: .wordless, containsLyrics: false) }
        var unique = Set<String>()
        let lines = document.lines.lazy.filter { $0.background != true }.prefix(180)
        let text = lines.compactMap { line -> String? in
            let value = String(line.text.prefix(300)).trimmingCharacters(in: .whitespacesAndNewlines)
            return unique.insert(value).inserted ? value : nil
        }.joined(separator: "\n")
        let letters = text.unicodeScalars.reduce(0) { $0 + (CharacterSet.letters.contains($1) ? 1 : 0) }
        guard letters >= 24 else { return Self(language: nil, containsLyrics: letters > 0) }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        let guesses = recognizer.languageHypotheses(withMaximum: 2).sorted { $0.value > $1.value }
        guard let first = guesses.first, first.key != .undetermined, first.value >= 0.75,
              first.value - (guesses.dropFirst().first?.value ?? 0) >= 0.25 else {
            return Self(language: nil, containsLyrics: true)
        }
        return Self(language: first.key == .russian ? .russian : .foreign, containsLyrics: true)
    }
}
