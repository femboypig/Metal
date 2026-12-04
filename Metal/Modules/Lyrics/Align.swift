import Foundation

package struct LyricsRecognizedWord: Sendable {
    package var text: String
    package var start: Double
    package var end: Double
}

package struct LyricsOnDeviceTiming: Codable {
    package var language: String
    package var date: Date
    package var wordCoverage: Double
    package var lineCoverage: Double
    package var originalLines: [LyricLine]
    package var originalOffset: Double
    package var originalTimingTrusted: Bool?
    package var anchoredLineStarts: [Int]?
}

package struct LyricsSyncAttempt: Codable {
    package var fingerprint: String
    package var date: Date
    package var revision: Int?
}

package enum LyricsAlignmentError: Error {
    case tooLong, insufficientMatches
}

package enum LyricsAlignment {
    package struct Token {
        var key: String
        var text: String
        var line: Int
    }

    package static func fingerprint(_ document: LyricsDocument) -> String {
        LyricsResultIdentity.digest(document.lines.map(\.text).joined(separator: "\u{001f}"))
    }

    package static func words(_ text: String) -> [String] {
        var words: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { value, _, _, _ in
            if let value { words.append(value) }
        }
        return words
    }

    package static func normalized(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.folding(options: [.caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "ё", with: "е")
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    /// Matches existing text to observed acoustic word windows. No timing is interpolated.
    package static func align(document: LyricsDocument, recognized: [LyricsRecognizedWord], duration: Double,
                      language: String) throws -> LyricsDocument {
        try Task.checkCancellation()
        var tokens: [Token] = []
        var lineTokens: [[Int]] = Array(repeating: [], count: document.lines.count)
        for (index, line) in document.lines.enumerated() {
            for word in words(line.text) {
                let key = normalized(word)
                guard !key.isEmpty else { continue }
                lineTokens[index].append(tokens.count)
                tokens.append(Token(key: key, text: word, line: index))
            }
        }
        // Phrase-level timestamps must not be advertised as individual word timestamps.
        let observed = recognized.filter {
            $0.start.isFinite && $0.end.isFinite && $0.start >= 0 && $0.start < duration && $0.end > $0.start &&
            $0.end <= duration + 0.25 && !words($0.text).isEmpty && !normalized($0.text).isEmpty
        }.sorted { $0.start < $1.start }
        guard tokens.count >= 4, !observed.isEmpty else { throw LyricsAlignmentError.insufficientMatches }
        guard tokens.count <= 3_000, observed.count <= 6_000,
              (tokens.count + 1) * (observed.count + 1) <= 12_000_000 else { throw LyricsAlignmentError.tooLong }

        // Each row proposes its own local acoustic windows. A chronological chain
        // chooses occurrences across rows, so a bad verse cannot reject good rows.
        let keys = observed.map { normalized($0.text) }
        var candidates: [LineCandidate] = []
        var tree = [Int?](repeating: nil, count: observed.count + 2)
        var scores: [Double] = [], previous: [Int?] = []
        func best(_ lhs: Int?, _ rhs: Int?) -> Int? {
            guard let lhs else { return rhs }; guard let rhs else { return lhs }
            return scores[lhs] >= scores[rhs] ? lhs : rhs
        }
        for (row, indices) in lineTokens.enumerated() {
            try Task.checkCancellation()
            let local = try windows(reference: indices.map { tokens[$0].key }, observed: observed, keys: keys)
            let batchStart = candidates.count
            for window in local {
                var cursor = window.pairs.first!.1, predecessor: Int?
                while cursor > 0 { predecessor = best(predecessor, tree[cursor]); cursor -= cursor & -cursor }
                candidates.append(LineCandidate(row: row, pairs: window.pairs.map { (indices[$0.0], $0.1) }))
                scores.append((predecessor.map { scores[$0] } ?? 0) + window.score)
                previous.append(predecessor)
            }
            // Delay insertion until the row is complete: at most one occurrence per row.
            for candidate in batchStart..<candidates.count {
                var cursor = candidates[candidate].pairs.last!.1 + 1
                while cursor < tree.count { tree[cursor] = best(tree[cursor], candidate); cursor += cursor & -cursor }
            }
        }
        var tail: Int?
        for index in candidates.indices { tail = best(tail, index) }
        var matches: [Int: Int] = [:]
        while let index = tail {
            for pair in candidates[index].pairs { matches[pair.0] = pair.1 }
            tail = previous[index]
        }
        let exactCount = matches.filter { tokens[$0.key].key == keys[$0.value] }.count
        let coverage = Double(exactCount) / Double(tokens.count)
        var result = document
        for index in result.lines.indices {
            result.lines[index].time = nil; result.lines[index].end = nil; result.lines[index].words = nil
        }
        var alignedLines = 0
        var anchoredStarts: [Int] = []
        for (index, indices) in lineTokens.enumerated() {
            let matched = indices.filter { matches[$0] != nil }
            guard let first = matched.first, let last = matched.last,
                  let firstWord = matches[first], let lastWord = matches[last] else { continue }
            let start = observed[firstWord].start, end = observed[lastWord].end
            guard end > start else { continue }
            // If the opening word was missed, use the first actual anchor, never
            // extrapolate an invented onset. Keep this distinction for review.
            if first != indices.first || tokens[first].key != keys[firstWord] { anchoredStarts.append(index) }
            result.lines[index].time = start; result.lines[index].end = end
            let wordWindows = matched.compactMap { token -> LyricWord? in
                guard let unit = matches[token], words(observed[unit].text).count == 1,
                      keys[unit] == tokens[token].key else { return nil }
                return LyricWord(start: observed[unit].start, end: observed[unit].end, text: tokens[token].text)
            }
            result.lines[index].words = wordWindows.isEmpty ? nil : wordWindows
            alignedLines += 1
        }
        let nonemptyLines = lineTokens.filter { !$0.isEmpty }.count
        let lineCoverage = Double(alignedLines) / Double(max(1, nonemptyLines))
        guard alignedLines > 0 else { throw LyricsAlignmentError.insufficientMatches }
        try Task.checkCancellation()
        result.timingTrusted = lineCoverage >= 1 && coverage >= 1 && anchoredStarts.isEmpty
        result.onDeviceTiming = LyricsOnDeviceTiming(language: language, date: Date(), wordCoverage: coverage,
            lineCoverage: lineCoverage, originalLines: document.lines, originalOffset: document.offset,
            originalTimingTrusted: document.timingTrusted, anchoredLineStarts: anchoredStarts)
        return result
    }

    private struct LineCandidate { var row: Int; var pairs: [(Int, Int)] }
    private struct Window { var pairs: [(Int, Int)]; var score: Double }

    private static func nearWord(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs), b = Array(rhs)
        guard a.count >= 5, b.count >= 5, abs(a.count - b.count) <= 1 else { return false }
        var i = 0, j = 0, edits = 0
        while i < a.count && j < b.count {
            if a[i] == b[j] { i += 1; j += 1; continue }
            edits += 1
            if edits > 1 { return false }
            if a.count >= b.count { i += 1 }
            if b.count >= a.count { j += 1 }
        }
        return edits + (a.count - i) + (b.count - j) == 1
    }

    /// Smith–Waterman local matching: omissions and ASR substitutions incur small
    /// penalties, while unrelated passages reset. Only exact acoustic word anchors
    /// receive timestamps; no fuzzy match is advertised as a recognized word.
    private static func windows(reference: [String], observed: [LyricsRecognizedWord], keys: [String]) throws -> [Window] {
        guard reference.count >= 2 else { return [] }
        let width = keys.count + 1
        var table = [Int16](repeating: 0, count: (reference.count + 1) * width)
        var ends = [Int](repeating: 0, count: width)
        for i in 1...reference.count {
            if i % 8 == 0 { try Task.checkCancellation() }
            for j in 1...keys.count {
                let p = i * width + j
                table[p] = max(0, table[p - width - 1] + (reference[i - 1] == keys[j - 1] ? 4 : -3),
                    table[p - width] - 1, table[p - 1] - 1)
                if reference[i - 1] == keys[j - 1], table[p] > table[ends[j]] { ends[j] = p }
            }
        }
        var windows: [Window] = []
        for endpoint in ends where table[endpoint] >= 7 {
            var i = endpoint / width, j = endpoint % width
            var pairs: [(Int, Int)] = []
            while i > 0 && j > 0 && table[i * width + j] > 0 {
                let p = i * width + j
                if table[p] == table[p - width - 1] + (reference[i - 1] == keys[j - 1] ? 4 : -3) {
                    if reference[i - 1] == keys[j - 1] { pairs.append((i - 1, j - 1)) }; i -= 1; j -= 1
                } else if table[p] == table[p - width] - 1 { i -= 1 }
                else { j -= 1 }
            }
            pairs.reverse()
            let minimum = reference.count >= 8 ? 3 : 2
            guard pairs.count >= minimum, Double(pairs.count) / Double(reference.count) >= 0.35,
                  Set(pairs.map { reference[$0.0] }).count >= 2,
                  pairs.contains(where: { reference[$0.0].count >= 4 }),
                  let first = pairs.first, let last = pairs.last else { continue }
            let span = last.1 - first.1 + 1
            guard Double(pairs.count) / Double(span) >= 0.45,
                  observed[last.1].end - observed[first.1].start <= max(12, Double(reference.count) * 1.2) else { continue }
            var compact = true
            for index in 1..<pairs.count {
                if observed[pairs[index].1].start - observed[pairs[index - 1].1].end > 5 { compact = false }
            }
            guard compact else { continue }
            let confidence = Double(pairs.count) / Double(reference.count)
            // Favor a coherent full row over splitting it into weak fragments.
            let score = Double(pairs.count * 4) + confidence * 2 - 3 - Double(span - pairs.count) * 0.5
            // Refine a missing boundary only when a neighboring acoustic word
            // differs by one edit and at least two exact anchors confirm the row.
            // No onset is extrapolated from average word duration.
            if first.0 > 0, first.1 > 0, words(observed[first.1 - 1].text).count == 1,
               observed[first.1].start - observed[first.1 - 1].end <= 1.5,
               nearWord(reference[first.0 - 1], keys[first.1 - 1]) {
                pairs.insert((first.0 - 1, first.1 - 1), at: 0)
            }
            if last.0 + 1 < reference.count, last.1 + 1 < keys.count, words(observed[last.1 + 1].text).count == 1,
               observed[last.1 + 1].start - observed[last.1].end <= 1.5,
               nearWord(reference[last.0 + 1], keys[last.1 + 1]) {
                pairs.append((last.0 + 1, last.1 + 1))
            }
            windows.append(Window(pairs: pairs, score: score))
        }
        // Some native results expose a whole phrase window. Its real boundaries
        // can anchor a row, but must never be split into invented word timestamps.
        for (unit, observation) in observed.enumerated() {
            let phrase = words(observation.text).map(normalized)
            guard phrase.count >= 2, phrase.count <= reference.count,
                  phrase.contains(where: { $0.count >= 4 }), Set(phrase).count >= 2 else { continue }
            for start in 0...(reference.count - phrase.count) where Array(reference[start..<(start + phrase.count)]) == phrase {
                windows.append(Window(pairs: phrase.indices.map { (start + $0, unit) }, score: Double(phrase.count * 4) + Double(phrase.count) / Double(reference.count) * 2 - 3))
            }
        }
        // Bound candidate-chain work even for pathological repetitions.
        return Array(windows.sorted { $0.score == $1.score ? $0.pairs[0].1 < $1.pairs[0].1 : $0.score > $1.score }.prefix(256))
    }
}
