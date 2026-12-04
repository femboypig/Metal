import Core
import Foundation

/// A local cache keyed by file signature. Opening or importing Lyrics updates it
/// independently of audio indexing and of the lyric embedding model.
package actor LanguageIndex {
    package static let shared = LanguageIndex()
    private struct Entry: Codable {
        let bytes: Int
        let date: Double
        let evidence: LanguageEvidence
        func matches(_ signature: (fileSize: Int, modificationDate: Double)) -> Bool {
            bytes == signature.fileSize && date == signature.modificationDate
        }
    }

    private let file = LyricsService.defaultDirectory.appendingPathComponent("vibe-languages-v1.json")
    private lazy var entries: [String: Entry] = {
        if case let .found(value) = LocalStateFiles.read([String: Entry].self, at: file) { return value }
        return [:]
    }()

    package func record(_ document: LyricsDocument, at url: URL) -> LanguageEvidence {
        let evidence = LanguageEvidence.classify(document)
        let signature = LocalAudioFiles.signature(for: url)
        if signature.fileSize >= 0 {
            entries[url.lastPathComponent] = Entry(bytes: signature.fileSize, date: signature.modificationDate, evidence: evidence)
            LocalStateFiles.save(entries, at: file)
        }
        return evidence
    }

    package func scan(_ urls: [URL], matching language: TrackLanguage, receive: @MainActor @Sendable ([String: LanguageEvidence]) -> Void) async throws {
        let store = LyricsService.shared.store
        let hasSavedLyrics = (try? FileManager.default.contentsOfDirectory(atPath: store.directory.path))?
            .contains { $0.count == 69 && $0.hasSuffix(".json") } == true
        var batch: [String: LanguageEvidence] = [:]
        var changed = false
        var reportedMatch = false
        defer { if changed { LocalStateFiles.save(entries, at: file) } }
        for url in urls {
            try Task.checkCancellation()
            let signature = LocalAudioFiles.signature(for: url)
            guard signature.fileSize >= 0 else { continue }
            let name = url.lastPathComponent
            if let cached = entries[name], cached.matches(signature) {
                batch[name] = cached.evidence
            } else {
                let document: LyricsDocument?
                if hasSavedLyrics, let id = try? LyricsService.identity(url), let saved = await store.resolved(id) {
                    document = saved
                } else {
                    try Task.checkCancellation()
                    document = LyricsService.embeddedDocument(url)
                }
                try Task.checkCancellation()
                let evidence = entries[name].flatMap { $0.matches(signature) ? $0.evidence : nil }
                    ?? LanguageEvidence.classify(document)
                entries[name] = Entry(bytes: signature.fileSize, date: signature.modificationDate, evidence: evidence)
                batch[name] = evidence
                changed = true
            }
            let firstMatch = !reportedMatch && batch[name]?.language == language
            if firstMatch || batch.count >= 12 {
                reportedMatch = reportedMatch || firstMatch
                await receive(batch)
                batch.removeAll(keepingCapacity: true)
            }
        }
        try Task.checkCancellation()
        if !batch.isEmpty { await receive(batch) }
    }
}
