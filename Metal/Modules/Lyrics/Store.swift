import Foundation
import CryptoKit

package struct LyricsSearchMetadata: Codable, Equatable {
    package init(
        title: String, artist: String
    ) {
        self.title = title
        self.artist = artist
    }

    package var title: String
    package var artist: String
}

package actor LyricsInFlight<Value> {
    private struct Request {
        let task: Task<Value, Error>
        var clients: Set<UUID>
    }

    private var requests: [String: Request] = [:]

    package func run(_ key: String, operation: @escaping () async throws -> Value) async throws -> Value {
        try Task.checkCancellation()
        let client = UUID()
        if requests[key] == nil {
            requests[key] = Request(task: Task { try await operation() }, clients: [])
        }
        guard let task = requests[key]?.task else { throw CancellationError() }
        requests[key]?.clients.insert(client)
        defer { leave(key, client: client) }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            Task { await self.leave(key, client: client) }
        }
    }

    package func cancel(_ key: String) {
        requests.removeValue(forKey: key)?.task.cancel()
    }

    private func leave(_ key: String, client: UUID) {
        guard var request = requests[key], request.clients.remove(client) != nil else { return }
        if request.clients.isEmpty { cancel(key) }
        else { requests[key] = request }
    }
}

package actor LyricsStore {
    package struct Entry: Codable {
        package var cached: LyricsDocument?
        package var imported: LyricsDocument?
        package var checked: Date?
        package var adjustment: Double = 0
        package var results: [String: LyricsDocument]?
        package var selected: String?
        package var offsets: [String: Double]?
        package var lookupSignature: String?
        package var searchOverride: LyricsSearchMetadata?
        package var syncAttempt: LyricsSyncAttempt?
    }
    package let directory: URL
    private var unreadableEntries = Set<String>()
    package init(directory: URL) { self.directory = directory; try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
    package func read(_ id: String) -> Entry {
        var entry: Entry
        do {
            let data = try Data(contentsOf: directory.appendingPathComponent(id + ".json"))
            entry = try JSONDecoder().decode(Entry.self, from: data)
            unreadableEntries.remove(id)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            unreadableEntries.remove(id)
            return Entry()
        } catch {
            if unreadableEntries.insert(id).inserted { print("Metal preserved an unreadable Lyrics record: \(error)") }
            return Entry()
        }
        if entry.offsets == nil && entry.adjustment != 0 {
            let key = entry.imported != nil ? "imported" : entry.cached?.resultKey ?? "legacy"
            entry.offsets = [key: entry.adjustment]; entry.adjustment = 0
        }
        return entry
    }
    private func retainingTiming(_ incoming: LyricsDocument?, from old: LyricsDocument?) -> LyricsDocument? {
        guard let incoming, !incoming.synchronized, let old, old.onDeviceTiming != nil,
              incoming.lines.map(\.text) == old.lines.map(\.text) else { return incoming }
        return old
    }
    package func cache(_ doc: LyricsDocument?, id: String, lookupSignature: String? = nil) throws {
        var entry = read(id)
        let existing = (doc?.resultKey).flatMap { entry.results?[$0] }
        let value = retainingTiming(doc, from: existing)
        entry.cached = value
        if let value, let key = value.resultKey { if entry.results == nil { entry.results = [:] }; entry.results?[key] = value }
        entry.checked = Date(); entry.lookupSignature = lookupSignature; try write(entry, id: id)
    }
    package func commitLookup(_ selected: LyricsDocument?, alternatives: [LyricsDocument], id: String,
                      searchOverride: LyricsSearchMetadata?, signature: String) throws {
        try Task.checkCancellation()
        var entry = read(id)
        guard entry.searchOverride == searchOverride else { return }
        for doc in alternatives {
            guard let key = doc.resultKey else { continue }
            let previous = entry.results?[key]
            if entry.results == nil { entry.results = [:] }
            entry.results?[key] = retainingTiming(doc, from: previous)
        }
        if let selected {
            let key = selected.resultKey
            let cached = key.flatMap { entry.results?[$0] }
            entry.cached = retainingTiming(selected, from: cached ?? entry.cached)
            if let key {
                if entry.results == nil { entry.results = [:] }
                entry.results?[key] = entry.cached
            }
        }
        entry.checked = Date()
        entry.lookupSignature = signature
        try write(entry, id: id)
    }
    package func syncAttempt(_ fingerprint: String?, id: String) throws {
        var entry = read(id)
        entry.syncAttempt = fingerprint.map { LyricsSyncAttempt(fingerprint: $0, date: Date(), revision: 4) }
        try write(entry, id: id)
    }
    package func saveOnDeviceTiming(_ proposed: LyricsDocument, id: String, sourceKey: String, fingerprint: String, replacingGenerated: Bool = false) throws -> Bool {
        try Task.checkCancellation()
        var entry = read(id)
        guard let base = entry.imported ?? entry.selected.flatMap({ entry.results?[$0] }) ?? entry.cached else { return false }
        let currentKey = entry.imported != nil ? "imported" : base.resultKey ?? "legacy"
        guard currentKey == sourceKey, LyricsAlignment.fingerprint(base) == fingerprint,
              (!base.synchronized || (replacingGenerated && base.onDeviceTiming != nil)), proposed.onDeviceTiming != nil, proposed.synchronized,
              proposed.lines.map(\.text) == base.lines.map(\.text) else { return false }
        var document = proposed
        document.offset = base.offset
        document.onDeviceTiming?.originalOffset = base.offset
        if let original = base.onDeviceTiming {
            document.onDeviceTiming?.originalLines = original.originalLines
            document.onDeviceTiming?.originalTimingTrusted = original.originalTimingTrusted
        } else {
            document.onDeviceTiming?.originalLines = base.lines
            document.onDeviceTiming?.originalTimingTrusted = base.timingTrusted
        }
        if entry.imported != nil { entry.imported = document }
        else {
            if let key = document.resultKey { if entry.results == nil { entry.results = [:] }; entry.results?[key] = document }
            if entry.selected == nil || entry.cached?.resultKey == base.resultKey { entry.cached = document }
        }
        entry.syncAttempt = LyricsSyncAttempt(fingerprint: fingerprint, date: Date(), revision: 4)
        try write(entry, id: id); return true
    }
    /// Edit a draft row without touching source audio or other source preferences.
    package func correctOnDeviceLine(id: String, sourceKey: String, fingerprint: String, row: Int, time: Double?) throws -> Bool {
        var entry = read(id)
        guard var document = entry.imported ?? entry.selected.flatMap({ entry.results?[$0] }) ?? entry.cached,
              document.onDeviceTiming != nil, document.lines.indices.contains(row),
              LyricsAlignment.fingerprint(document) == fingerprint,
              (entry.imported != nil ? "imported" : document.resultKey ?? "legacy") == sourceKey else { return false }
        if let time {
            guard time.isFinite, time >= 0 else { return false }
            let before = document.lines[..<row].compactMap(\.time).last
            let after = document.lines.dropFirst(row + 1).compactMap(\.time).first
            guard before.map({ time > $0 }) ?? true, after.map({ time < $0 }) ?? true else { return false }
        }
        document.lines[row].time = time; document.lines[row].end = nil; document.lines[row].words = nil
        document.onDeviceTiming?.anchoredLineStarts?.removeAll { $0 == row }
        document.onDeviceTiming?.lineCoverage = Double(document.lines.filter { $0.time != nil }.count) / Double(max(1, document.lines.count))
        if entry.imported != nil { entry.imported = document }
        else {
            if let key = document.resultKey { entry.results?[key] = document }
            if entry.selected == nil || entry.cached?.resultKey == document.resultKey { entry.cached = document }
        }
        try write(entry, id: id); return true
    }
    package func removeOnDeviceTiming(id: String) throws {
        var entry = read(id)
        guard var document = entry.imported ?? entry.selected.flatMap({ entry.results?[$0] }) ?? entry.cached,
              let generated = document.onDeviceTiming else { return }
        document.lines = generated.originalLines; document.offset = generated.originalOffset
        document.timingTrusted = generated.originalTimingTrusted; document.onDeviceTiming = nil
        if entry.imported != nil { entry.imported = document }
        else {
            if let key = document.resultKey { entry.results?[key] = document }
            if entry.selected == nil || entry.cached?.resultKey == document.resultKey { entry.cached = document }
        }
        entry.syncAttempt = LyricsSyncAttempt(fingerprint: LyricsAlignment.fingerprint(document), date: Date(), revision: 4)
        try write(entry, id: id)
    }
    package func searchMetadata(_ metadata: LyricsSearchMetadata?, id: String) throws {
        var entry = read(id); entry.searchOverride = metadata; entry.checked = nil; entry.lookupSignature = nil
        try write(entry, id: id)
    }
    package func install(_ doc: LyricsDocument?, id: String) throws { var entry = read(id); entry.imported = doc; try write(entry, id: id) }
    package func adjust(_ value: Double, id: String, sourceKey: String? = nil) throws { var entry = read(id); let key = sourceKey ?? entry.imported?.resultKey ?? entry.imported.map { _ in "imported" } ?? entry.selected ?? entry.cached?.resultKey ?? "legacy"
        if entry.offsets == nil { entry.offsets = [:] }; entry.offsets?[key] = value
        entry.adjustment = 0; try write(entry, id: id) }
    package func select(_ incoming: LyricsDocument?, id: String) throws { var entry = read(id); let doc = retainingTiming(incoming, from: (incoming?.resultKey).flatMap { entry.results?[$0] }); entry.selected = doc?.resultKey; if let doc, let key = doc.resultKey { if entry.results == nil { entry.results = [:] }; entry.results?[key] = doc }; try write(entry, id: id) }
    package func resolved(_ id: String) -> LyricsDocument? {
        let entry = read(id)
        var doc = entry.imported ?? entry.selected.flatMap { entry.results?[$0] } ?? entry.cached
        let key = entry.imported != nil ? "imported" : doc?.resultKey ?? "legacy"
        doc?.offset += entry.offsets?[key] ?? entry.adjustment
        return doc
    }
    package func write(_ entry: Entry, id: String) throws {
        guard !unreadableEntries.contains(id) else { throw CocoaError(.fileWriteNoPermission) }
        try JSONEncoder().encode(entry).write(to: directory.appendingPathComponent(id + ".json"), options: .atomic)
    }
}
