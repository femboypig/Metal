import Foundation

package struct AMLLProvider: LyricsProvider {
    package struct Item: Decodable { var id: Int; var musicNames: [String]; var artistNames: [String]; var albumNames: [String]; var lyrics: String? }
    package struct Page: Decodable { struct DataPage: Decodable { var items: [Item] }; var data: DataPage }
    package struct Result: Decodable { var data: Item }
    package func get(_ path: String, query: [URLQueryItem]) async throws -> Data {
        var url = URLComponents(string: "https://api.amll.dev/v1/lyrics/" + path)!
        url.queryItems = query
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Metal v1.0 (https://github.com/femboypig/Metal)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw LyricsHTTPError(retryAfter: 60, statusCode: (response as? HTTPURLResponse)?.statusCode) }
        return data
    }
    package func search(_ q: LyricsQuery) async throws -> [LyricsCandidate] {
        let page = try JSONDecoder().decode(Page.self, from: await get("search", query: [URLQueryItem(name: "musicName", value: q.lookupTitle), URLQueryItem(name: "artistName", value: q.searchArtist), URLQueryItem(name: "pageSize", value: "8")]))
        var candidates: [LyricsCandidate] = []
        for item in page.data.items.prefix(3) {
            guard item.musicNames.contains(where: { LyricsQuery.normalized($0) == LyricsQuery.normalized(q.lookupTitle) }), LyricsCandidate.artists(item.artistNames.joined(separator: ",")) == LyricsCandidate.artists(q.searchArtist) else { continue }
            let record = try JSONDecoder().decode(Result.self, from: await get("get", query: [URLQueryItem(name: "id", value: String(item.id))]))
            guard let text = record.data.lyrics else { continue }
            var doc = LyricsFormats.parse(text, format: "ttml", source: "AMLL #\(item.id)")
            doc.attribution = "https://github.com/amll-dev/amll-ttml-db"
            candidates.append(LyricsCandidate(id: item.id, trackName: item.musicNames.first(where: { LyricsQuery.normalized($0) == LyricsQuery.normalized(q.lookupTitle) }) ?? q.title, artistName: item.artistNames.joined(separator: ","), albumName: item.albumNames.first, duration: 0, instrumental: false, plainLyrics: doc.lines.map(\.text).joined(separator: "\n"), syncedLyrics: nil, providerID: "AMLL", nativeDocument: doc))
        }
        return candidates
    }
}
// Public cache reads only. Fresh Better Lyrics fetches require a key reserved for
// their extension; Metal never supplies that key or retries through a private proxy.
package struct BetterLyricsProvider: LyricsProvider {
    package var session: URLSession = .shared
    package struct Response: Decodable { var ttml: String }
    package func search(_ query: LyricsQuery) async throws -> [LyricsCandidate] {
        let exact = try await request(query)
        guard exact.isEmpty, query.lookupTitle != query.searchTitle else { return exact }
        var normalized = query; normalized.title = query.lookupTitle; normalized.artist = query.searchArtist
        return try await request(normalized)
    }
    private func request(_ query: LyricsQuery) async throws -> [LyricsCandidate] {
        let data = try await LyricsProviderHTTP.get("https://api.betterlyrics.org/getLyrics", items: [
            URLQueryItem(name: "s", value: query.searchTitle), URLQueryItem(name: "a", value: query.searchArtist),
            URLQueryItem(name: "al", value: query.album), URLQueryItem(name: "d", value: String(Int(max(0, query.duration).rounded())))
        ], session: session, unavailable: [404])
        guard let data else { return [] }
        return try Self.candidates(data, query: query)
    }
    package static func candidates(_ data: Data, query: LyricsQuery) throws -> [LyricsCandidate] {
        let response = try JSONDecoder().decode(Response.self, from: data)
        var doc = LyricsFormats.parse(response.ttml, format: "ttml", source: "Better Lyrics")
        guard !doc.lines.isEmpty else { return [] }
        // The public response contains no recording metadata. Do not present the
        // request's duration as a verified source duration. Manual selection can confirm it.
        doc.timingTrusted = false
        doc.attribution = "https://betterlyrics.org"
        doc.resultKey = "BetterLyrics:" + LyricsResultIdentity.digest(response.ttml) + ":ttml"
        return [LyricsCandidate(id: 0, trackName: query.searchTitle, artistName: query.searchArtist,
            albumName: query.album, duration: 0, instrumental: false, plainLyrics: nil, syncedLyrics: nil,
            providerID: "Better Lyrics", nativeDocument: doc)]
    }
}

package struct LiriQoProvider: LyricsProvider {
    package var session: URLSession = .shared
    package struct Duration: Decodable {
        var seconds: Double?
        package init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let number = try? value.decode(Double.self) { seconds = number.isFinite && number > 0 ? number : nil }
            else if let text = try? value.decode(String.self) { seconds = LyricsFormats.time(text) }
        }
    }
    package struct Metadata: Decodable { var title: String?; var artist: String?; var album: String?; var duration: Duration? }
    package struct Word: Decodable { var text: String; var start: Double; var end: Double? }
    package struct Line: Decodable {
        var text: String; var start: Double?; var end: Double?; var words: [Word]?
        var isInstrumental: Bool?
    }
    package struct Track: Decodable {
        var provider: String; var title: String?; var artist: String?; var album: String?; var duration: Duration?
        var upstreamProvider: String?; var lyricsSource: String?; var plain: String?; var timed: [Line]?
        var nativeWordTiming: Bool?; var syncLevel: String?
    }
    package struct TrackEntry: Decodable {
        var track: Track?
        package init(from decoder: Decoder) throws { track = try? Track(from: decoder) }
    }
    package struct Response: Decodable { var metadata: Metadata?; var tracks: [TrackEntry]?; var error: String? }
    package func search(_ query: LyricsQuery) async throws -> [LyricsCandidate] {
        let exact = try await request(query)
        guard exact.isEmpty, query.lookupTitle != query.searchTitle else { return exact }
        var normalized = query; normalized.title = query.lookupTitle; normalized.artist = query.searchArtist
        return try await request(normalized)
    }
    private func request(_ query: LyricsQuery) async throws -> [LyricsCandidate] {
        var items = [URLQueryItem(name: "title", value: query.searchTitle), URLQueryItem(name: "artist", value: query.searchArtist)]
        if !query.album.isEmpty { items.append(URLQueryItem(name: "album", value: query.album)) }
        if query.duration > 0 { items.append(URLQueryItem(name: "duration", value: String(query.duration))) }
        let data = try await LyricsProviderHTTP.get("https://api.liriqo-alfarrizi.my.id/v1/lyrics", items: items, session: session, unavailable: [404])
        guard let data else { return [] }
        return try Self.candidates(data, query: query)
    }
    package static func candidates(_ data: Data, query: LyricsQuery) throws -> [LyricsCandidate] {
        let response = try JSONDecoder().decode(Response.self, from: data)
        guard response.error == nil, let tracks = response.tracks else { throw URLError(.badServerResponse) }
        guard tracks.isEmpty || tracks.contains(where: { $0.track != nil }) else { throw URLError(.cannotParseResponse) }
        return tracks.compactMap { entry in
            guard let track = entry.track else { return nil }
            // Metadata belongs to the returned recording, never copied from the local query.
            guard let title = track.title ?? response.metadata?.title,
                  let artist = track.artist ?? response.metadata?.artist else { return nil }
            var lines: [LyricLine] = []
            for line in track.timed ?? [] {
                guard !line.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let start = line.start.flatMap { $0.isFinite && $0 >= 0 ? $0 / 1000 : nil }
                let end = line.end.flatMap { value in start.flatMap { value.isFinite && value / 1000 >= $0 ? value / 1000 : nil } }
                // Trust only native timing evidence; never synthesize word windows.
                let words: [LyricWord]? = track.nativeWordTiming == true ? line.words?.compactMap { word in
                    guard word.start.isFinite, word.start >= 0, !word.text.isEmpty else { return nil }
                    let end = word.end.flatMap { $0.isFinite && $0 >= word.start ? $0 / 1000 : nil }
                    return LyricWord(start: word.start / 1000, end: end, text: word.text)
                } : nil
                lines.append(LyricLine(time: start, text: line.text, end: end, words: words?.isEmpty == false ? words : nil))
            }
            if lines.isEmpty { lines = LyricsParser.parse(track.plain ?? "", source: "LiriQo").lines }
            guard !lines.isEmpty else { return nil }
            lines.sort { ($0.time ?? .greatestFiniteMagnitude) < ($1.time ?? .greatestFiniteMagnitude) }
            let source = track.upstreamProvider ?? track.provider
            var doc = LyricsDocument(lines: lines, source: "LiriQo · " + source, format: "liriqo-json")
            doc.attribution = "https://github.com/AlFarrizi-Studio/LiriQo — " + source + (track.lyricsSource.map { " / " + $0 } ?? "")
            let duration = track.duration?.seconds ?? 0 // envelope duration may be only a metadata lookup, not this provider's recording
            let identity = [track.provider, title, artist, track.album ?? "", String(duration), LyricsResultIdentity.content(doc)].joined(separator: "\n")
            doc.resultKey = "LiriQo:" + LyricsResultIdentity.digest(identity) + ":json"
            return LyricsCandidate(id: 0, trackName: title, artistName: artist, albumName: track.album ?? response.metadata?.album,
                duration: duration, instrumental: false, plainLyrics: track.plain, syncedLyrics: nil,
                providerID: "LiriQo", nativeDocument: doc)
        }
    }
}

package enum LyricsProviderHTTP {
    package static func get(_ base: String, items: [URLQueryItem], session: URLSession, unavailable: Set<Int>) async throws -> Data? {
        try Task.checkCancellation()
        var url = URLComponents(string: base)!; url.queryItems = items
        var request = URLRequest(url: url.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 25)
        request.setValue("Metal v1.0 (https://github.com/femboypig/Metal)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if unavailable.contains(http.statusCode) { return nil }
        guard http.statusCode == 200 else {
            throw LyricsHTTPError(retryAfter: max(60, Double(http.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60), statusCode: http.statusCode)
        }
        guard data.count <= 8 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
        return data
    }
}

private enum LyricsProviderResponse {
    case found(name: String, candidates: [LyricsCandidate])
    case failed(name: String, retryAfter: Double, statusCode: Int?)
    case canceled
}

package actor LyricsProviderManager: LyricsProvider {
    package let providers: [(String, any LyricsProvider)]
    package var blockedUntil: [String: Date] = [:]
    package var blockedStatus: [String: Int] = [:]
    package var reports: [String: [LyricsProviderAttempt]] = [:]
    package func report(_ query: LyricsQuery) async -> [LyricsProviderAttempt] { reports[query.cacheKey] ?? [] }
    private let requests = LyricsInFlight<LyricsSearchOutcome>()
    private var activeProviders = 0
    private var waitingProviders: [CheckedContinuation<Void, Never>] = []
    package init() { providers = [("LRCLIB", LRCLIBProvider()), ("AMLL", AMLLProvider()), ("Better Lyrics", BetterLyricsProvider()), ("LiriQo", LiriQoProvider())] }
    package init(providers: [(String, any LyricsProvider)]) { self.providers = providers }
    package func search(_ query: LyricsQuery) async throws -> [LyricsCandidate] {
        let result = try await searchDetailed(query)
        if result.candidates.isEmpty && result.hasFailures { throw URLError(.resourceUnavailable) }
        return result.candidates
    }
    package func searchDetailed(_ query: LyricsQuery) async throws -> LyricsSearchOutcome {
        try Task.checkCancellation()
        guard !providers.isEmpty else { throw LyricsProviderConfigurationError.noProviders }
        return try await requests.run(query.cacheKey) { try await self.performSearch(query) }
    }

    private func searchProvider(_ provider: any LyricsProvider, name: String, query: LyricsQuery) async -> LyricsProviderResponse {
        if Task.isCancelled { return .canceled }
        if activeProviders == 2 {
            await withCheckedContinuation { waitingProviders.append($0) }
        } else {
            activeProviders += 1
        }
        defer {
            if waitingProviders.isEmpty { activeProviders -= 1 }
            else { waitingProviders.removeFirst().resume() }
        }
        do {
            try Task.checkCancellation()
            let candidates = try await provider.search(query)
            try Task.checkCancellation()
            return .found(name: name, candidates: candidates)
        } catch {
            if Task.isCancelled || error is CancellationError { return .canceled }
            let response = error as? LyricsHTTPError
            return .failed(name: name, retryAfter: response?.retryAfter ?? 60, statusCode: response?.statusCode)
        }
    }
    private func performSearch(_ query: LyricsQuery) async throws -> LyricsSearchOutcome {
        // Two providers maximum in flight, with provider-specific backoff and partial-failure tolerance.
        let online = providers
        let available = online.filter { Date() >= (blockedUntil[$0.0] ?? .distantPast) }
        var results: [LyricsCandidate] = []
        var attempts = online.filter { Date() < (blockedUntil[$0.0] ?? .distantPast) }.map {
            LyricsProviderAttempt(name: $0.0, resultCount: 0, matchCount: 0, failed: true, statusCode: blockedStatus[$0.0])
        }
        for batch in stride(from: 0, to: available.count, by: 2) {
            try Task.checkCancellation()
            // Keep child tasks independent. Collect immutable responses first;
            // update accumulator arrays and actor state only after leaving the group.
            let responses = await withTaskGroup(of: LyricsProviderResponse.self, returning: [LyricsProviderResponse].self) { group in
                for (name, provider) in available[batch..<min(batch + 2, available.count)] {
                    group.addTask { await self.searchProvider(provider, name: name, query: query) }
                }
                var collected: [LyricsProviderResponse] = []
                for await response in group { collected.append(response) }
                return collected
            }
            for response in responses {
                switch response {
                case .canceled: break
                case let .found(name, found):
                    results.append(contentsOf: found)
                    attempts.append(LyricsProviderAttempt(name: name, resultCount: found.count,
                        matchCount: found.filter { $0.matchesMetadata(query) && (!$0.document(query).lines.isEmpty || $0.instrumental) }.count))
                case let .failed(name, retry, statusCode):
                    attempts.append(LyricsProviderAttempt(name: name, resultCount: 0, matchCount: 0, failed: true, statusCode: statusCode))
                    if !(name == "Better Lyrics" && statusCode == 401) {
                        blockedUntil[name] = Date().addingTimeInterval(retry)
                        blockedStatus[name] = statusCode
                    }
                }
            }
        }
        try Task.checkCancellation()
        if reports.count >= 16 { reports.removeValue(forKey: reports.keys.sorted().first!) }
        let orderedAttempts = online.compactMap { entry in attempts.first { $0.name == entry.0 } }
        reports[query.cacheKey] = orderedAttempts
        let sorted = results.sorted { lhs, rhs in
            let a = LyricsCandidateMatcher.score(lhs, query), b = LyricsCandidateMatcher.score(rhs, query)
            return a == b ? lhs.key < rhs.key : a > b
        }
        return LyricsSearchOutcome(candidates: LyricsResultIdentity.deduplicate(sorted, query: query), attempts: orderedAttempts)
    }
}
package enum LyricsCandidateMatcher {
    package static func best(_ candidates: [LyricsCandidate], query: LyricsQuery) -> LyricsDocument? {
        // Recording confidence controls timing, not whether matched text is visible.
        // Provider completion order and an empty first result must not hide good lyrics.
        let valid = candidates.filter { candidate in
            guard candidate.matchesMetadata(query) else { return false }
            let document = candidate.document(query)
            return document.instrumental || document.lines.contains { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
        if let matched = valid.max(by: { score($0, query) < score($1, query) }) { return matched.document(query) }
        // Untagged title-only files: a unique artist at the actual recording duration
        // can supply readable text, but not verified timing until the user confirms it.
        guard !query.hasArtist, query.duration > 0 else { return nil }
        let plausible = candidates.filter {
            LyricsQuery.normalized($0.trackName) == LyricsQuery.normalized(query.searchTitle) && $0.duration > 0 && abs($0.duration - query.duration) <= 2 && !$0.document(query).lines.isEmpty
        }
        guard Set(plausible.map { LyricsCandidate.artists($0.artistName) }).count == 1,
              let candidate = plausible.min(by: { abs($0.duration - query.duration) < abs($1.duration - query.duration) }) else { return nil }
        var document = candidate.document(query); document.timingTrusted = false
        return document
    }
    package static func score(_ candidate: LyricsCandidate, _ query: LyricsQuery) -> Double {
        let base = candidate.score(query)
        guard base > 0 else { return 0 }
        // Unknown recording duration cannot beat a verified recording on word timing alone.
        if candidate.duration <= 0 || query.duration <= 0 { return 75 + (query.album.isEmpty ? 0 : (LyricsQuery.normalized(query.album) == LyricsQuery.normalized(candidate.albumName ?? "") ? 4 : 0)) }
        return base + (candidate.document(query).synchronized ? 2 : 0)
    }
}
