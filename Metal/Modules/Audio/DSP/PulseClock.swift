import Foundation

struct PulseClock {
    let bpm: Float
    let origin: Double
    let confidence: Float

    func phase(at time: Double) -> Float {
        let cycles = (time - origin) * Double(bpm) / 60
        return Float(cycles - floor(cycles))
    }

    static func estimate(_ frames: [PulseAudioFrame], start: Double, step: Double, hint: Float) -> Self? {
        let hits = frames.indices.filter { i in
            i > 0 && i < frames.count - 1 && frames[i].onset > 0.15 &&
                frames[i].onset > frames[i - 1].onset && frames[i].onset >= frames[i + 1].onset
        }
        guard hits.count >= 4, let first = hits.first, let last = hits.last else { return nil }
        let span = Double(last - first) * step
        var best: (period: Double, strength: Double, origin: Double, score: Double)?
        for tempo in 54...184 {
            let period = 60 / Double(tempo)
            var x = 0.0, y = 0.0, total = 0.0
            for hit in hits {
                let phase = Double(hit) * step / period * 2 * .pi
                let weight = Double(frames[hit].onset)
                x += cos(phase) * weight
                y += sin(phase) * weight
                total += weight
            }
            let strength = hypot(x, y) / total
            let coverage = min(1, span / period / 3)
            let density = min(1, Double(hits.count - 1) * period / max(period, span))
            let preference = hint > 0 ? max(0, 1 - abs(Double(hint) - Double(tempo)) / 22) : 0
            let score = strength * coverage * density + preference * 0.17
            if score > (best?.score ?? 0) {
                best = (period, strength * coverage * density, start + atan2(y, x) * period / (2 * .pi), score)
            }
        }
        guard let best, best.strength > 0.62 else { return nil }
        return Self(bpm: Float(60 / best.period), origin: best.origin, confidence: Float(best.strength))
    }
}
