import Foundation
import AVFoundation
import CryptoKit

package enum LyricsLookupState: Equatable { case ready, missing, unavailable, unreadable }

package actor LyricsService {
    package static let shared = LyricsService()
    package static var defaultDirectory: URL { FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MetalLyrics") }
    package let store: LyricsStore
    package let provider: any LyricsProvider
    private let manager: LyricsProviderManager?
    package init(manager: LyricsProviderManager = LyricsProviderManager(), directory: URL = LyricsService.defaultDirectory) {
        self.manager = manager; self.provider = manager; self.store = LyricsStore(directory: directory)
    }
    package init(provider: LyricsProviderManager, directory: URL = LyricsService.defaultDirectory) {
        self.manager = provider; self.provider = provider; self.store = LyricsStore(directory: directory)
    }
    package init(provider: any LyricsProvider, directory: URL = LyricsService.defaultDirectory) {
        self.manager = nil; self.provider = provider; self.store = LyricsStore(directory: directory)
    }
    private func search(_ query: LyricsQuery) async throws -> [LyricsCandidate] {
        if let manager { return try await manager.search(query) }
        return try await provider.search(query)
    }
    private let requests = LyricsInFlight<(LyricsDocument?, LyricsLookupState)>()
    private struct FileIdentity {
        let size: Int
        let modified: Date
        let value: String
    }
    private var identities: [URL: FileIdentity] = [:]

    package static func identity(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        while let data = try handle.read(upToCount: 262_144), !data.isEmpty {
            try Task.checkCancellation()
            hash.update(data: data)
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func cachedIdentity(_ url: URL) throws -> String {
        let file = URL(fileURLWithPath: url.path)
        let values = try file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        if let match = identities[url], match.size == values.fileSize, match.modified == values.contentModificationDate {
            return match.value
        }
        let value = try Self.identity(url)
        if let size = values.fileSize, let modified = values.contentModificationDate {
            if identities.count >= 256 { identities.removeAll(keepingCapacity: true) }
            identities[url] = FileIdentity(size: size, modified: modified, value: value)
        }
        return value
    }

    package func identifier(url: URL) -> String { (try? cachedIdentity(url)) ?? "" }
    package func effectiveQuery(url: URL, fallback: LyricsQuery, id: String) async -> LyricsQuery {
        var query = fallback
        let asset = AVURLAsset(url: url)
        for item in asset.commonMetadata {
            guard let value = item.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { continue }
            if item.commonKey == .commonKeyTitle { query.title = value }
            if item.commonKey == .commonKeyArtist { query.artist = value }
            if item.commonKey == .commonKeyAlbumName { query.album = value }
        }
        if query.duration <= 0 {
            let duration = CMTimeGetSeconds(asset.duration)
            if duration.isFinite && duration > 0 { query.duration = duration }
        }
        let entry = await store.read(id)
        if let override = entry.searchOverride { query.title = override.title; query.artist = override.artist; query.album = "" }
        return query
    }
    package func updateSearch(_ metadata: LyricsSearchMetadata?, id: String) async {
        try? await store.searchMetadata(metadata, id: id)
        await requests.cancel(id)
    }
    package func sourceCatalog(url: URL, query: LyricsQuery) async -> (String, LyricsQuery, [LyricsCandidate], [LyricsProviderAttempt], String?) {
        let id = identifier(url: url)
        guard !id.isEmpty else { return ("", query, [], [], "Audio file unavailable") }
        let effective = await effectiveQuery(url: url, fallback: query, id: id)
        let cached = await cachedCandidates(id: id)
        var candidates = cached.1
        var attempts: [LyricsProviderAttempt] = []
        var failure: String?
        do {
            if let manager {
                let result = try await manager.searchDetailed(effective)
                attempts = result.attempts
                let keys = Set(result.candidates.map(\.key))
                candidates = LyricsResultIdentity.deduplicate(result.candidates + cached.1.filter { !keys.contains($0.key) }, query: effective, preferredKey: cached.0)
                if result.hasFailures && candidates.isEmpty { failure = "Lyrics providers unavailable" }
            } else {
                candidates = try await alternatives(effective, id: id)
                if candidates.isEmpty { failure = "No online lyrics coordinator configured" }
            }
        } catch { let error = error as NSError; failure = "\(error.domain) (\(error.code))" }
        return (id, effective, candidates, attempts, failure)
    }
    private func cachedCandidates(id: String?) async -> (String?, [LyricsCandidate]) {
        guard let id else { return (nil, []) }
        let entry = await store.read(id)
        let candidates = (entry.results ?? [:]).values.compactMap { doc -> LyricsCandidate? in
            guard let p = doc.provenance, let sourceID = Int(p.identifier) else { return nil }
            return LyricsCandidate(id: sourceID, trackName: p.title, artistName: p.artist, albumName: p.album,
                duration: p.duration, instrumental: doc.instrumental, plainLyrics: doc.lines.map(\.text).joined(separator: "\n"),
                syncedLyrics: nil, providerID: p.provider, nativeDocument: doc)
        }
        return (entry.selected, candidates)
    }
    package func alternatives(_ query: LyricsQuery, id: String? = nil) async throws -> [LyricsCandidate] {
        let (selectedKey, cached) = await cachedCandidates(id: id)
        do {
            let online = try await search(query)
            let keys = Set(online.map(\.key))
            return LyricsResultIdentity.deduplicate(online + cached.filter { !keys.contains($0.key) }, query: query, preferredKey: selectedKey)
        } catch {
            if !cached.isEmpty { return cached }; throw error
        }
    }
    package func choose(_ candidate: LyricsCandidate, query: LyricsQuery, id: String) async {
        var document = candidate.document(query)
        // Manual selection is an explicit recording confirmation for metadata-matched, unmodified audio.
        let titleConfirmed = !query.hasArtist && LyricsQuery.normalized(candidate.trackName) == LyricsQuery.normalized(query.searchTitle)
        if !query.altered && (candidate.score(query) > 0 || titleConfirmed) { document.timingTrusted = true }
        try? await store.select(document, id: id)
    }
    package func load(url: URL, query: LyricsQuery, force: Bool = false) async -> (String, LyricsDocument?, LyricsLookupState) {
        guard let id = try? cachedIdentity(url) else { return ("", nil, .unreadable) }
        let entry = await store.read(id)
        if let doc = await store.resolved(id), (!doc.lines.isEmpty || doc.instrumental), !force || entry.imported != nil {
            return (id, doc, .ready)
        }
        let q = await effectiveQuery(url: url, fallback: query, id: id)
        let signature = "lyrics-search-v6:" + q.cacheKey
        if !force, entry.lookupSignature == signature, let date = entry.checked, Date().timeIntervalSince(date) < 1800 {
            return (id, nil, .missing)
        }
        do {
            let result = try await requests.run(id) {
                try Task.checkCancellation()
                if let doc = Self.embeddedDocument(url) {
                    try await self.store.commitLookup(doc, alternatives: [], id: id,
                                                      searchOverride: entry.searchOverride, signature: signature)
                    return (await self.store.resolved(id), .ready)
                }
                let results = try await self.search(q)
                let selected = LyricsCandidateMatcher.best(results, query: q)
                try await self.store.commitLookup(selected, alternatives: results.prefix(8).map { $0.document(q) },
                                                  id: id, searchOverride: entry.searchOverride, signature: signature)
                let resolved = await self.store.resolved(id)
                return (resolved, resolved == nil ? .missing : .ready)
            }
            return (id, result.0, result.1)
        } catch {
            let resolved = await store.resolved(id)
            return (id, resolved, resolved == nil ? .unavailable : .ready)
        }
    }
    package static func embeddedDocument(_ url: URL) -> LyricsDocument? {
        let asset = AVURLAsset(url: url)
        let metadata = asset.metadata + asset.availableMetadataFormats.flatMap { asset.metadata(forFormat: $0) }
        for item in metadata {
            let identifier = item.identifier?.rawValue.lowercased() ?? ""
            if ["lyrics", "uslt", "©lyr"].contains(where: { identifier.contains($0) }),
               let value = item.stringValue, !value.isEmpty {
                let doc = LyricsParser.parse(value, source: "Embedded")
                if !doc.lines.isEmpty { return doc }
            }
        }
        return nil
    }

    package func automatic(id: String) async { try? await store.select(nil, id: id) }
    package func imported(_ doc: LyricsDocument?, id: String) async { try? await store.install(doc, id: id) }
    package func adjustment(id: String, key: String) async -> Double { let entry = await store.read(id); return entry.offsets?[key] ?? entry.adjustment }
    package func adjust(_ seconds: Double, id: String, key: String? = nil) async { try? await store.adjust(seconds, id: id, sourceKey: key) }
}
