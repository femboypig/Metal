#if canImport(Audio)
import Audio
#endif
import CoreML
import CryptoKit
import Foundation

package struct LyricSemanticLine {
    package init(
        text: String, start: Double? = nil
    ) {
        self.text = text
        self.start = start
    }

    package let text: String
    package let start: Double?
}

package struct LyricSemanticProfile: Codable {
    package struct Passage: Codable {
        let firstLine: Int
        let lastLine: Int
        let start: Double?
        let embedding: [Float]
    }

    package static let revision = "rubert-tiny-5441c5e-fp16-v1"
    package let revision: String
    package let documentFingerprint: String
    package let fileSize: Int
    package let fileModified: Date
    package let embedding: [Float]
    package var passages: [Passage]

    package var compact: Self {
        var result = self
        result.passages = []
        return result
    }
}

package struct LyricWordPiece {
    package static let capacity = 96
    package let vocabulary: [String: Int32]

    package init(vocabulary text: String) {
        var tokens: [String: Int32] = [:]
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            if !line.isEmpty { tokens[String(line)] = Int32(index) }
        }
        vocabulary = tokens
    }

    private func basicTokens(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        func finish() {
            if !current.isEmpty { words.append(current); current = "" }
        }
        for scalar in text.precomposedStringWithCanonicalMapping.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                finish()
            } else if scalar.value == 0 || scalar.value == 0xfffd || CharacterSet.controlCharacters.contains(scalar) {
                continue
            } else if CharacterSet.punctuationCharacters.contains(scalar) || (33...47).contains(scalar.value)
                        || (58...64).contains(scalar.value) || (91...96).contains(scalar.value) || (123...126).contains(scalar.value) {
                finish()
                words.append(String(scalar))
            } else {
                current.unicodeScalars.append(scalar)
            }
        }
        finish()
        return words
    }

    package func pieces(_ text: String, limit: Int) -> [Int32] {
        let unknown = vocabulary["[UNK]", default: 100]
        var output: [Int32] = []
        for word in basicTokens(text) {
            if output.count >= limit { break }
            let scalars = Array(word.unicodeScalars)
            if scalars.count > 100 {
                output.append(unknown)
                continue
            }
            var tokens: [Int32] = []
            var start = 0
            while start < scalars.count {
                var match: (Int32, Int)?
                for end in stride(from: scalars.count, to: start, by: -1) {
                    let piece = String(String.UnicodeScalarView(scalars[start..<end]))
                    if let id = vocabulary[(start == 0 ? "" : "##") + piece] {
                        match = (id, end)
                        break
                    }
                }
                guard let match else { tokens = [unknown]; break }
                tokens.append(match.0)
                start = match.1
            }
            output.append(contentsOf: tokens.prefix(max(0, limit - output.count)))
        }
        return output
    }

    package func inputs(_ text: String) -> (tokens: [Int32], attention: [Int32]) {
        let ids = [vocabulary["[CLS]", default: 101]] + pieces(text, limit: Self.capacity - 2) + [vocabulary["[SEP]", default: 102]]
        let padding = Self.capacity - ids.count
        return (ids + Array(repeating: vocabulary["[PAD]", default: 0], count: padding),
            Array(repeating: 1, count: ids.count) + Array(repeating: 0, count: padding))
    }
}

/// Reads lyrics provided by Metal's existing cache or player. This component
/// never fetches lyrics, downloads weights, or changes the audio index.
package actor LyricSemanticsIndex {
    package static let shared = LyricSemanticsIndex()
    private static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MetalLyricSemantics", isDirectory: true)
    }

    private static func fingerprint(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func recordURL(_ track: URL) -> URL {
        directory.appendingPathComponent(fingerprint(Data(track.lastPathComponent.utf8))).appendingPathExtension("plist")
    }

    private static func read(_ track: URL) -> LyricSemanticProfile? {
        guard let signature = try? track.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let bytes = try? Data(contentsOf: recordURL(track), options: .mappedIfSafe), bytes.count < 96_000,
              let profile = try? PropertyListDecoder().decode(LyricSemanticProfile.self, from: bytes),
              profile.revision == LyricSemanticProfile.revision,
              profile.fileSize == signature.fileSize, profile.fileModified == signature.contentModificationDate,
              profile.embedding.count == 312 else { return nil }
        return profile
    }

    package func details(_ track: URL) -> LyricSemanticProfile? { Self.read(track) }

    package func reset() throws {
        let directory = Self.directory
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    package func cached(_ tracks: [URL]) -> [String: LyricSemanticProfile] {
        var result: [String: LyricSemanticProfile] = [:]
        for track in tracks {
            if Task.isCancelled { break }
            if let stored = Self.read(track) { result[track.lastPathComponent] = stored.compact }
        }
        return result
    }

    package func analyze(_ lines: [LyricSemanticLine], track: URL) throws -> LyricSemanticProfile? {
        guard #available(iOS 16, *), !Task.isCancelled, !lines.isEmpty else { return nil }
        let info = ProcessInfo.processInfo
        guard !info.isLowPowerModeEnabled, info.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else { return nil }
        let limited = lines.prefix(300).map {
            LyricSemanticLine(text: String($0.text.prefix(480)), start: $0.start)
        }
        let marker = Self.fingerprint(Data(limited.map { "\($0.start.map { String($0) } ?? "-"):\($0.text)" }.joined(separator: "\n").utf8))
        if let existing = Self.read(track), existing.documentFingerprint == marker { return existing }
        let signature = try track.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        guard let size = signature.fileSize, let modified = signature.contentModificationDate,
              let modelURL = Bundle.main.url(forResource: "LyricEncoder", withExtension: "mlmodelc"),
              let vocab = Bundle.main.url(forResource: "LyricVocabulary", withExtension: "txt") else {
            throw CocoaError(.fileNoSuchFile)
        }
        let tokenizer = LyricWordPiece(vocabulary: try String(contentsOf: vocab, encoding: .utf8))
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: modelURL, configuration: configuration)
        var passages: [LyricSemanticProfile.Passage] = []
        let ranges = stride(from: 0, to: limited.count, by: 5).map { $0..<min($0 + 5, limited.count) }
        let sampled: [Range<Int>]
        if ranges.count <= 12 { sampled = ranges }
        else { sampled = (0..<12).map { ranges[$0 * (ranges.count - 1) / 11] } }
        for range in sampled {
            guard !Task.isCancelled else { return nil }
            let text = limited[range].map(\.text).joined(separator: " ")
            let inputs = tokenizer.inputs(text)
            guard inputs.attention.reduce(0, +) > 2 else { continue }
            let vector = try Self.predict(model, tokens: inputs.tokens, attention: inputs.attention)
            if !vector.isEmpty {
                passages.append(.init(firstLine: range.lowerBound, lastLine: range.upperBound - 1,
                    start: limited[range.lowerBound].start, embedding: vector))
            }
        }
        guard !passages.isEmpty, !Task.isCancelled else { return nil }
        var average = Array(repeating: Float(0), count: 312)
        for passage in passages {
            for i in average.indices { average[i] += passage.embedding[i] }
        }
        let output = LyricSemanticProfile(revision: LyricSemanticProfile.revision, documentFingerprint: marker,
            fileSize: size, fileModified: modified, embedding: Vectors.unit(average), passages: passages)
        var folder = Self.directory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var options = URLResourceValues()
        options.isExcludedFromBackup = true
        try? folder.setResourceValues(options)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        try encoder.encode(output).write(to: Self.recordURL(track), options: .atomic)
        return output
    }

    package static func predict(_ model: MLModel, tokens: [Int32], attention: [Int32]) throws -> [Float] {
        let count = LyricWordPiece.capacity
        guard tokens.count == count, attention.count == count else { throw CocoaError(.fileReadCorruptFile) }
        func tensor(_ sequence: [Int32]) throws -> MLMultiArray {
            let array = try MLMultiArray(shape: [1, NSNumber(value: count)], dataType: .int32)
            let storage = array.dataPointer.bindMemory(to: Int32.self, capacity: count)
            for index in sequence.indices { storage[index] = sequence[index] }
            return array
        }
        let inputs = try MLDictionaryFeatureProvider(dictionary: [
            "tokens": MLFeatureValue(multiArray: try tensor(tokens)),
            "attention": MLFeatureValue(multiArray: try tensor(attention))
        ])
        guard let output = try model.prediction(from: inputs).featureValue(for: "embedding")?.multiArrayValue,
              output.count == 312 else { throw CocoaError(.fileReadCorruptFile) }
        return Vectors.unit((0..<output.count).map { output[$0].floatValue })
    }
}
