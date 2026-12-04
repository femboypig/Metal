import Foundation
import CryptoKit

package struct LRCLIBProvider: LyricsProvider {
    package var session: URLSession = .shared
    // Missing durations occur in real LRCLIB search results. A single incomplete
    // record must not invalidate every other lyric in the response.
    private struct Record: Decodable {
        var id: Int; var trackName: String; var artistName: String; var albumName: String?
        var duration: Double?; var instrumental: Bool?; var plainLyrics: String?; var syncedLyrics: String?
    }
    private struct SearchRecord: Decodable {
        var value: Record?
        init(from decoder: Decoder) throws { value = try? Record(from: decoder) }
    }
    package static func candidates(_ data: Data) throws -> [LyricsCandidate] {
        let records = try JSONDecoder().decode([SearchRecord].self, from: data)
        guard records.isEmpty || records.contains(where: { $0.value != nil }) else { throw URLError(.cannotParseResponse) }
        return records.compactMap { item in
            guard let record = item.value, !record.trackName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  record.instrumental == true || !(record.syncedLyrics ?? "").isEmpty || !(record.plainLyrics ?? "").isEmpty else { return nil }
            return LyricsCandidate(id: record.id, trackName: record.trackName, artistName: record.artistName,
                albumName: record.albumName, duration: record.duration.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0,
                instrumental: record.instrumental ?? false, plainLyrics: record.plainLyrics,
                syncedLyrics: record.syncedLyrics?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? record.syncedLyrics : nil)
        }
    }
    package func search(_ q: LyricsQuery) async throws -> [LyricsCandidate] {
        if !q.hasArtist {
            let term = LyricsQuery.normalized(q.searchArtist) == "unknown artist" || q.searchArtist.isEmpty ? q.lookupTitle : q.searchArtist + " " + q.lookupTitle
            return try await request(q, title: term, album: "", freeform: true)
        }
        var results: [LyricsCandidate] = [], searched: Set<String> = []
        for (title, album) in [(q.title, q.album), (q.searchTitle, ""), (q.lookupTitle, "")] {
            guard searched.insert(title + "\n" + album).inserted else { continue }
            let found = try await request(q, title: title, album: album)
            let existing = Set(results.map(\.key))
            results += found.filter { !existing.contains($0.key) }
            if found.contains(where: { $0.matchesMetadata(q) }) { break }
        }
        if !results.contains(where: { $0.matchesMetadata(q) }) {
            let found = try await request(q, title: q.searchTitle + " " + q.searchArtist, album: "", freeform: true)
            let existing = Set(results.map(\.key)); results += found.filter { !existing.contains($0.key) }
        }
        return results.sorted { LyricsCandidateMatcher.score($0, q) > LyricsCandidateMatcher.score($1, q) }
    }
    private func request(_ q: LyricsQuery, title: String, album: String, freeform: Bool = false) async throws -> [LyricsCandidate] {
        var components = URLComponents(string: "https://lrclib.net/api/search")!
        components.queryItems = freeform ? [URLQueryItem(name: "q", value: title)] : [URLQueryItem(name: "track_name", value: title), URLQueryItem(name: "artist_name", value: q.searchArtist)]
        if !album.isEmpty { components.queryItems?.append(URLQueryItem(name: "album_name", value: album)) }
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Metal v1.0 (https://github.com/femboypig/Metal)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 else { throw LyricsHTTPError(retryAfter: max(60, Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60), statusCode: http.statusCode) }
        return try Self.candidates(data).sorted { $0.score(q) > $1.score(q) }
    }
}
