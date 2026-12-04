import Foundation
import CryptoKit

package enum LyricsParser {
    package static func parse(_ input: String, source: String) -> LyricsDocument {
        let regex = try! NSRegularExpression(pattern: #"\[(\d{1,3}):(\d{2})(?:[.:](\d{1,3}))?\]"#)
        let offsetRE = try! NSRegularExpression(pattern: #"(?i)\[offset:([+-]?\d+)\]"#)
        var timed: [LyricLine] = [], plain: [LyricLine] = [], offset = 0.0
        var lastBatchStart = 0
        for raw in input.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n") {
            let ns = raw as NSString, range = NSRange(location: 0, length: ns.length)
            if let m = offsetRE.firstMatch(in: raw, range: range) { offset = (Double(ns.substring(with: m.range(at: 1))) ?? 0) / 1000; continue }
            let matches = regex.matches(in: raw, range: range)
            if let last = matches.last {
                lastBatchStart = timed.count
                let text = ns.substring(from: NSMaxRange(last.range)).trimmingCharacters(in: .whitespaces)
                for m in matches {
                    let seconds = Double(ns.substring(with: m.range(at: 2))) ?? 60
                    guard seconds < 60 else { continue }
                    let fraction = m.range(at: 3).location == NSNotFound ? "" : ns.substring(with: m.range(at: 3))
                    let time = (Double(ns.substring(with: m.range(at: 1))) ?? 0) * 60 + seconds + (Double("0." + fraction) ?? 0)
                    timed.append(LyricLine(time: max(0, time), text: text))
                }
            } else if !raw.trimmingCharacters(in: .whitespaces).isEmpty && !raw.hasPrefix("[") {
                plain.append(LyricLine(time: nil, text: raw))
                if !timed.isEmpty { for index in lastBatchStart..<timed.count { timed[index].text += "\n" + raw } }
            }
        }
        timed.sort { $0.time! < $1.time! }
        var grouped: [LyricLine] = []
        for line in timed {
            if grouped.last?.time == line.time { grouped[grouped.count - 1].text += "\n" + line.text }
            else { grouped.append(line) }
        }
        return LyricsDocument(lines: timed.isEmpty ? plain : grouped, source: source, offset: -offset)
    }
}
