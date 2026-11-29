import CoreML
import Foundation

@main
enum LyricEncoderChecks {
    struct Fixture: Decodable {
        let text: String
        let tokens: [Int32]
        let mask: [Int32]
        let vector: [Float]
    }

    static func main() throws {
        let args = CommandLine.arguments
        let compiled = try MLModel.compileModel(at: URL(fileURLWithPath: args[1]))
        defer { try? FileManager.default.removeItem(at: compiled) }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuOnly
        let model = try MLModel(contentsOf: compiled, configuration: config)
        let tokenizer = LyricWordPiece(vocabulary: try String(contentsOfFile: args[2], encoding: .utf8))
        let cases = try JSONDecoder().decode([Fixture].self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
        var vectors: [[Float]] = []
        for fixture in cases {
            let inputs = tokenizer.inputs(fixture.text)
            guard inputs.tokens == fixture.tokens, inputs.attention == fixture.mask else {
                fatalError("Bilingual WordPiece tokenization diverges: \(fixture.text)")
            }
            let embedding = try LyricSemanticsIndex.predict(model, tokens: inputs.tokens, attention: inputs.attention)
            let parity = MetalIntelligence.dot(embedding, fixture.vector)
            guard parity > 0.998 else { fatalError("Bilingual Core ML encoder cosine: \(parity)") }
            vectors.append(embedding)
        }
        let aligned = MetalIntelligence.dot(vectors[0], vectors[1])
        let unrelated = MetalIntelligence.dot(vectors[0], vectors[2])
        guard aligned > unrelated + 0.1 else { fatalError("English/Russian alignment regression") }
        print("Bilingual lyric encoder: \(cases.count) tokenizer and Core ML parity cases; aligned \(aligned), unrelated \(unrelated)")
    }
}
