import Foundation
import CryptoKit

package enum LyricsFollowPolicy {
    package static func intentionallyMoved(_ distance: Double) -> Bool { abs(distance) >= 12 }
    package static func awayFromCurrent(distance: Double, viewport: Double) -> Bool { abs(distance) > max(24, viewport * 0.25) }
}

package struct LyricsSyncEngine {
    package let starts: [Double]
    package let ends: [Double?]
    package let lineIndices: [Int]
    package let offset: Double
    package let onDevice: Bool
    package init?(document: LyricsDocument) {
        guard document.synchronized else { return nil }
        let timed = document.lines.enumerated().filter { $0.element.time != nil }
        starts = timed.map { $0.element.time! }; ends = timed.map { $0.element.end }
        lineIndices = timed.map(\.offset); offset = document.offset; onDevice = document.onDeviceTiming != nil
    }
    private func position(at time: Double) -> Int? {
        var low = 0, high = starts.count
        while low < high {
            let mid = (low + high) / 2
            if starts[mid] + offset <= time { low = mid + 1 } else { high = mid }
        }
        guard low > 0 else { return nil }
        let index = low - 1
        return index
    }
    package func active(at time: Double) -> Int? {
        guard let index = position(at: time) else { return nil }
        if let end = ends[index], time > end + offset {
            // Avoid a blank highlight between two confirmed neighboring rows.
            // Never carry it through an unknown row or an instrumental break.
            let next = index + 1
            guard onDevice, next < starts.count, lineIndices[next] == lineIndices[index] + 1,
                  starts[next] - end <= 2.5 else { return nil }
        }
        return lineIndices[index]
    }
    /// Keep the last confirmed row as the viewport focus during acoustic gaps.
    /// This does not highlight untimed rows or invent timestamps for them.
    package func focus(at time: Double) -> Int? { position(at: time).map { lineIndices[$0] } }

}

// Exact normalized payload identity includes native word windows.
// Different recordings or timing precision must never be collapsed into one result.
package enum LyricsResultIdentity {
    package static func digest(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }
    package static func content(_ doc: LyricsDocument) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = .sortedKeys
        let lines = (try? encoder.encode(doc.lines)) ?? Data()
        return digest(String(decoding: lines, as: UTF8.self) + "|\(doc.offset)|\(doc.instrumental)")
    }
    package static func deduplicate(_ candidates: [LyricsCandidate], query: LyricsQuery, preferredKey: String? = nil) -> [LyricsCandidate] {
        var results: [LyricsCandidate] = [], positions: [String: [Int]] = [:]
        for candidate in candidates {
            let doc = candidate.document(query)
            let identity = [LyricsQuery.normalized(candidate.trackName), LyricsCandidate.artists(candidate.artistName).sorted().joined(separator: ","), content(doc)].joined(separator: "|")
            // Missing metadata is not a different lyric payload; conflicting known
            // recording durations still remain independent selectable results.
            if let index = positions[identity]?.first(where: {
                candidate.duration <= 0 || results[$0].duration <= 0 || abs(candidate.duration - results[$0].duration) <= 2
            }) {
                let old = results[index]
                var winner = candidate.key == preferredKey ? candidate : old
                var merged = winner.document(query)
                merged.sourceAttributions = Array(Set((old.document(query).sourceAttributions ?? [old.document(query).attribution ?? old.providerID ?? "LRCLIB"]) + (doc.sourceAttributions ?? [doc.attribution ?? candidate.providerID ?? "LRCLIB"]))).sorted()
                merged.attribution = merged.sourceAttributions?.joined(separator: " · ")
                winner.nativeDocument = merged; results[index] = winner
            } else {
                positions[identity, default: []].append(results.count); results.append(candidate)
            }
        }
        return results
    }
}
