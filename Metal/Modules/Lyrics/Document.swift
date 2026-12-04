import Foundation
import CryptoKit

package struct LyricLine: Codable, Equatable {
    package init(
        time: Double? = nil, text: String, end: Double? = nil, words: [LyricWord]? = nil,
        translation: String? = nil, background: Bool? = nil
    ) {
        self.time = time
        self.text = text
        self.end = end
        self.words = words
        self.translation = translation
        self.background = background
    }

    package var time: Double?
    package var text: String
    package var end: Double?
    package var words: [LyricWord]?
    package var translation: String?
    package var background: Bool?
}
package struct LyricsProvenance: Codable { var provider: String; var identifier: String; var title: String; var artist: String; var album: String?; var duration: Double }
package struct LyricsDocument: Codable {
    package init(
        lines: [LyricLine], source: String, offset: Double = 0,
        provenance: LyricsProvenance? = nil, timingTrusted: Bool? = nil, format: String? = nil,
        resultKey: String? = nil, attribution: String? = nil, sourceAttributions: [String]? = nil,
        onDeviceTiming: LyricsOnDeviceTiming? = nil
    ) {
        self.lines = lines
        self.source = source
        self.offset = offset
        self.provenance = provenance
        self.timingTrusted = timingTrusted
        self.format = format
        self.resultKey = resultKey
        self.attribution = attribution
        self.sourceAttributions = sourceAttributions
        self.onDeviceTiming = onDeviceTiming
    }

    package var version = 1
    package var lines: [LyricLine]
    package var instrumental = false
    package var source: String
    package var offset: Double = 0
    package var provenance: LyricsProvenance?
    package var timingTrusted: Bool?
    package var format: String?
    package var resultKey: String?
    package var attribution: String?
    package var sourceAttributions: [String]?
    package var onDeviceTiming: LyricsOnDeviceTiming?
    package var synchronizationLevel: String {
        if !synchronized { return "Plain" }
        if let timing = onDeviceTiming { return timing.lineCoverage >= 1 && timing.wordCoverage >= 1 && (timing.anchoredLineStarts?.isEmpty ?? true) ? "On-device sync" : "Partial on-device sync" }
        return lines.contains { !($0.words?.isEmpty ?? true) } ? "Word synced" : "Line synced"
    }
    package var synchronized: Bool {
        !lines.isEmpty && (onDeviceTiming != nil ? lines.contains { $0.time != nil } :
            timingTrusted != false && lines.allSatisfy { $0.time != nil })
    }
    package func active(at time: Double) -> Int? { LyricsSyncEngine(document: self)?.active(at: time) }

}
