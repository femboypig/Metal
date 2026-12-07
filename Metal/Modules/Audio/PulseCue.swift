import Foundation

package struct PulseCue {
    package let bpm: Float
    package let phase: Float?
    package let confidence: Float
    package let vocal: Float
    package let structure: Float

    package init(survey: MusicSurvey?, at time: Double, tempoHint: Float) {
        let tempo = survey?.descriptors.first { $0.id == "tempo_bpm" && (50...200).contains($0.value) }
        let reliability = tempo?.confidence ?? 0
        if let beats = survey?.beatTimes, reliability >= 0.3,
           let next = beats.firstIndex(where: { $0 > time }), next > 0 {
            let start = beats[next - 1]
            let duration = beats[next] - start
            if (0.30...1.2).contains(duration) {
                bpm = Float(60 / duration)
                phase = Float((time - start) / duration)
                confidence = min(1, reliability)
            } else {
                bpm = tempo?.value ?? tempoHint
                phase = nil
                confidence = 0
            }
        } else {
            bpm = tempo?.value ?? tempoHint
            phase = nil
            confidence = 0
        }

        if let window = survey?.vocal?.windows.first(where: { $0.start <= time && time < $0.end }),
           window.energyFraction.isFinite, window.levelDBFS.isFinite {
            vocal = min(1, max(0, window.energyFraction) * 2.4) * min(1, max(0, (window.levelDBFS + 65) / 30))
        } else {
            vocal = 0
        }

        if let section = survey?.sections.first(where: { $0.start <= time && time < $0.end }),
           let level = section.descriptors.first(where: { $0.id == "rms_dbfs" })?.value,
           let average = survey?.descriptors.first(where: { $0.id == "rms_dbfs" })?.value,
           level.isFinite, average.isFinite {
            let emphasis = min(1, max(0, (level - average + 9) / 18))
            structure = emphasis * 0.82 + (section.repeatedSection != nil ? 0.18 : 0)
        } else {
            structure = 0
        }
    }
}
