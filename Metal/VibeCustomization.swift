import Lyrics
import Match
import Library
import Core
import SwiftUI

/// A local cache keyed by file signature. Opening or importing Lyrics updates it
/// independently of audio indexing and of the lyric embedding model.
actor VibeLanguageIndex {
    static let shared = VibeLanguageIndex()
    private struct Entry: Codable {
        let bytes: Int
        let date: Double
        let evidence: VibeLanguageEvidence
        func matches(_ signature: (fileSize: Int, modificationDate: Double)) -> Bool {
            bytes == signature.fileSize && date == signature.modificationDate
        }
    }

    private let file = LyricsService.defaultDirectory.appendingPathComponent("vibe-languages-v1.json")
    private lazy var entries: [String: Entry] = {
        if case let .found(value) = LocalStateFiles.read([String: Entry].self, at: file) { return value }
        return [:]
    }()

    func record(_ document: LyricsDocument, at url: URL) -> VibeLanguageEvidence {
        let evidence = VibeLanguageEvidence.classify(document)
        let signature = Track.fileSignature(for: url)
        if signature.fileSize >= 0 {
            entries[url.lastPathComponent] = Entry(bytes: signature.fileSize, date: signature.modificationDate, evidence: evidence)
            LocalStateFiles.save(entries, at: file)
        }
        return evidence
    }

    func catalog(_ urls: [URL]) async throws -> [String: VibeLanguageEvidence] {
        let store = LyricsService.shared.store
        let hasSavedLyrics = (try? FileManager.default.contentsOfDirectory(atPath: store.directory.path))?
            .contains { $0.count == 69 && $0.hasSuffix(".json") } == true
        var results: [String: VibeLanguageEvidence] = [:]
        var changed = false
        defer { if changed { LocalStateFiles.save(entries, at: file) } }
        for url in urls {
            try Task.checkCancellation()
            let signature = Track.fileSignature(for: url)
            guard signature.fileSize >= 0 else { continue }
            let name = url.lastPathComponent
            if let cached = entries[name], cached.matches(signature) {
                results[name] = cached.evidence
                continue
            }
            let document: LyricsDocument?
            if hasSavedLyrics, let id = try? LyricsService.identity(url), let saved = await store.resolved(id) {
                document = saved
            } else {
                try Task.checkCancellation()
                document = LyricsService.embeddedDocument(url)
            }
            try Task.checkCancellation()
            let evidence = entries[name].flatMap { $0.matches(signature) ? $0.evidence : nil }
                ?? VibeLanguageEvidence.classify(document)
            entries[name] = Entry(bytes: signature.fileSize, date: signature.modificationDate, evidence: evidence)
            results[name] = evidence
            changed = true
        }
        return results
    }
}
