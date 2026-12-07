import Foundation

struct PulseBurst {
    private var age: Float = 1
    private var strength: Float = 0
    private var seed: Float = 0
    private var direction: Float = 1
    private var armed = true
    private var previousPhase: Float?

    mutating func advance(_ dt: Float, onset: Float, bass: Float, phase: Float?, seed: Float) -> SIMD4<Float> {
        age += dt
        if onset < 0.17 { armed = true }
        let beat = phase.map { current in
            previousPhase.map { $0 > 0.70 && current < 0.24 } ?? false
        } ?? false
        previousPhase = phase
        if age >= 0.17 && ((armed && onset > 0.27) || (beat && bass > 0.25)) {
            age = 0
            strength = max(onset, bass * 0.74)
            self.seed = seed
            direction *= -1
            if onset > 0.27 { armed = false }
        }
        let progress = min(1, age / 0.53)
        return SIMD4(progress, progress < 1 ? strength : 0, self.seed, direction)
    }
}
