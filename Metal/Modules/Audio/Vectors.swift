import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

package enum Vectors {
    package static func unit(_ vector: [Float]) -> [Float] {
        let norm = sqrt(dot(vector, vector))
        return norm.isFinite && norm > 1e-7 ? vector.map { $0 / norm } : []
    }

    package static func dot(_ a: [Float], _ b: [Float]) -> Float {
        guard !a.isEmpty, a.count == b.count else { return 0 }
        #if canImport(Accelerate)
        var value: Float = 0
        vDSP_dotpr(a, 1, b, 1, &value, vDSP_Length(a.count))
        return value
        #else
        return zip(a, b).reduce(0) { $0 + $1.0 * $1.1 }
        #endif
    }

}
