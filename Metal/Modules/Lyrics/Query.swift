import Foundation
import CryptoKit

package struct LyricsQuery: Sendable {
    package init(title: String, artist: String, album: String, duration: Double) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
    }

    package var title: String
    package var artist: String
    package var album: String
    package var duration: Double
    package var cacheKey: String { [title, artist, album, String(duration)].joined(separator: "\n") }
    package var hasArtist: Bool { !Self.normalized(artist).isEmpty && Self.normalized(artist) != "unknown artist" }
    private var titleParts: [String] {
        // Treat separator dashes consistently without splitting hyphenated artist names.
        title.replacingOccurrences(of: #"\s*(?:-{2,}|[–—−])\s*|\s+-\s+"#, with: "\u{001f}", options: .regularExpression)
            .components(separatedBy: "\u{001f}").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    package var searchArtist: String {
        if !hasArtist, titleParts.count > 1 { return titleParts[0] }
        return artist.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    package var searchTitle: String {
        let parts = titleParts
        var value = title
        if parts.count > 1 {
            if !hasArtist || Self.normalized(parts[0]) == Self.normalized(artist) { value = parts.dropFirst().joined(separator: " - ") }
            else if Self.normalized(parts.last!) == Self.normalized(artist) { value = parts.dropLast().joined(separator: " - ") }
        }
        return value.replacingOccurrences(of: #"(?i)\s*[\[(](?:official audio|official video|lyric video|lyrics|hd|hq)[\])]\s*$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    package var altered: Bool { searchTitle.range(of: #"(?i)\b(?:slowed|sped[ -]+up|remix|instrumental|edit|nightcore|reverb|speed[ -]+up|unofficial)\b"#, options: .regularExpression) != nil }
    package var lookupTitle: String {
        guard altered else { return searchTitle }
        let pattern = #"(?i)\s*[\[(].*(?:slowed|sped up|remix|instrumental|edit|nightcore|reverb|speed up|unofficial).*?[\])]"#
        let base = searchTitle.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        return base.replacingOccurrences(of: #"(?i)\s*[-–]?\s*(?:slowed|sped up|remix|instrumental|edit|nightcore|reverb|speed up|unofficial).*$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    package static func normalized(_ s: String) -> String { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX")).components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ") }
}
package struct LyricsCandidate: Codable {
    package var id: Int; package var trackName: String; package var artistName: String; package var albumName: String?; package var duration: Double
    package var instrumental: Bool; package var plainLyrics: String?; package var syncedLyrics: String?
    package var providerID: String?; package var nativeDocument: LyricsDocument?
    package var key: String { nativeDocument?.resultKey ?? "\(providerID ?? "LRCLIB"):\(id):\(nativeDocument?.format ?? "lrc")" }
    package static func artists(_ text: String) -> Set<String> { Set(text.components(separatedBy: CharacterSet(charactersIn: ",&、")).map { LyricsQuery.normalized($0) }.filter { !$0.isEmpty }) }
    package func matchesMetadata(_ q: LyricsQuery) -> Bool {
        if !q.hasArtist {
            // Untagged filenames occur in both orders. Require the full artist/title
            // pair rather than assuming the first component is always the artist.
            let filenames = Set([LyricsQuery.normalized(q.title), LyricsQuery.normalized(q.searchArtist + " " + q.lookupTitle)])
            return !trackName.isEmpty && !artistName.isEmpty &&
                (filenames.contains(LyricsQuery.normalized(trackName + " " + artistName)) || filenames.contains(LyricsQuery.normalized(artistName + " " + trackName)))
        }
        return [LyricsQuery.normalized(q.title), LyricsQuery.normalized(q.searchTitle), LyricsQuery.normalized(q.lookupTitle)].contains(LyricsQuery.normalized(trackName)) && Self.artists(artistName) == Self.artists(q.searchArtist)
    }
    package func score(_ q: LyricsQuery) -> Double {
        guard matchesMetadata(q) else { return 0 }
        let knownDuration = duration.isFinite && q.duration.isFinite && duration > 0 && q.duration > 0
        return 100 - (q.altered || !knownDuration ? 0 : min(90, abs(duration - q.duration) * 4)) + (LyricsQuery.normalized(albumName ?? "") == LyricsQuery.normalized(q.album) && !q.album.isEmpty ? 10 : 0)
    }
    package func document(_ q: LyricsQuery) -> LyricsDocument {
        let safe = !q.altered && matchesMetadata(q) && duration > 0 && q.duration > 0 && abs(duration - q.duration) <= 2
        var doc = nativeDocument ?? LyricsFormats.parse(syncedLyrics ?? plainLyrics ?? "", format: "lrc", source: "\(providerID ?? "LRCLIB") #\(id)")
        doc.resultKey = key
        doc.provenance = LyricsProvenance(provider: providerID ?? "LRCLIB", identifier: String(id), title: trackName, artist: artistName, album: albumName, duration: duration)
        if doc.attribution == nil { doc.attribution = providerID == "AMLL" ? "https://github.com/amll-dev/amll-ttml-db" : "https://lrclib.net" }
        if !safe && doc.onDeviceTiming == nil { doc.timingTrusted = false }
        doc.instrumental = instrumental
        return doc
    }
}
