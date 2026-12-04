import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

package struct FragmentAnchor: Codable {
    package init(
        start: Double, end: Double, signature: Data
    ) {
        self.start = start
        self.end = end
        self.signature = signature
    }

    package let start: Double
    package let end: Double
    package let signature: Data
}

package struct FragmentProjectionReport: Codable {
    package let revision: String
    package let dimensions: Int
    package let sourceDimensions: Int
    package let trainWindows: Int
    package let trainRecordings: Int
    package let testWindows: Int
    package let testRecordings: Int
    package let recallAt10: Double
    package let cosineMAE: Double
    package let procedure: String
    package let weights: String
}

package enum FragmentRetrieval {
    package static let inputDimensions = 1536
    package static let dimensions = 256
    package static let maximumAnchors = 12
    package static let revision = "mert-l6l12-mtg-fragment-svd-int8-v1"

    package static let report: FragmentProjectionReport? = {
        guard let url = Bundle.main.url(forResource: "FragmentProjection", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(FragmentProjectionReport.self, from: data)
    }()

    package static let matrix: [Float]? = {
        guard let url = Bundle.main.url(forResource: "FragmentProjection", withExtension: "bin"),
              let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return decode(data)
    }()

    package static func decode(_ data: Data) -> [Float]? {
        let expected = inputDimensions * dimensions * 2
        guard data.count == expected else { return nil }
        let values: [Float] = data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            return stride(from: 0, to: expected, by: 2).map { index in
                let bits = UInt16(bytes[index]) | (UInt16(bytes[index + 1]) << 8)
                return Float(Float16(bitPattern: bits))
            }
        }
        return values.allSatisfy(\.isFinite) ? values : nil
    }

    package static func signature(_ vector: [Float], matrix: [Float]) -> Data? {
        guard vector.count == inputDimensions, matrix.count == dimensions * inputDimensions else { return nil }
        var projected = Array(repeating: Float(0), count: dimensions)
        #if canImport(Accelerate)
        vDSP_mmul(matrix, 1, vector, 1, &projected, 1, vDSP_Length(dimensions), 1, vDSP_Length(inputDimensions))
        #else
        for row in 0..<dimensions {
            let start = row * inputDimensions
            for column in vector.indices { projected[row] += matrix[start + column] * vector[column] }
        }
        #endif
        let normalized = Vectors.unit(projected)
        guard normalized.count == dimensions else { return nil }
        return Data(normalized.map { UInt8(bitPattern: Int8(max(-127, min(127, (127 * $0).rounded())))) })
    }

    package static func cosine(_ lhs: Data, _ rhs: Data) -> Double {
        guard lhs.count == dimensions, rhs.count == dimensions else { return 0 }
        var xy = 0, xx = 0, yy = 0
        lhs.withUnsafeBytes { p in
            rhs.withUnsafeBytes { q in
                let x = p.bindMemory(to: Int8.self), y = q.bindMemory(to: Int8.self)
                for i in 0..<dimensions {
                    let a = Int(x[i]), b = Int(y[i])
                    xy += a * b
                    xx += a * a
                    yy += b * b
                }
            }
        }
        guard xx > 0, yy > 0 else { return 0 }
        return Double(xy) / sqrt(Double(xx) * Double(yy))
    }

    /// Cover distinct material without keeping a record's full segment data
    /// resident in the catalog. Detailed comparisons still use full MERT.
    package static func anchors(_ candidates: [FragmentAnchor]) -> [FragmentAnchor] {
        guard candidates.count > maximumAnchors else { return candidates }
        let mid = candidates.count / 2
        var selected = [0, mid, candidates.count - 1]
        var nearest = candidates.map { candidate in
            selected.map { cosine(candidate.signature, candidates[$0].signature) }.max() ?? 0
        }
        for _ in selected.count..<maximumAnchors {
            for used in selected { nearest[used] = .infinity }
            guard let best = nearest.indices.min(by: { nearest[$0] < nearest[$1] }) else { break }
            selected.append(best)
            for item in nearest.indices {
                nearest[item] = max(nearest[item], cosine(candidates[item].signature, candidates[best].signature))
            }
        }
        return selected.sorted().map { candidates[$0] }
    }
}
