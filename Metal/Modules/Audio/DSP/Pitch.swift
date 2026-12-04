import Foundation

package struct TranscribedMusic: Codable {
    package init(
        notes: [Note] = []
    ) {
        self.notes = notes
    }

    package struct Note: Codable {
        package var start: Int
        package var end: Int
        package let midi: UInt8
        package var activation: Float
        package var continues: Bool

        package var startSeconds: Double { Double(start) / MusicNoteDecoder.sampleRate }
        package var endSeconds: Double { Double(end) / MusicNoteDecoder.sampleRate }
    }

    package static let revision = "basic-pitch-fa5997a-v1"
    package var revision = TranscribedMusic.revision
    package var checkpoint = 0
    package var notes: [Note] = []

    package mutating func append(_ batch: [Note], through end: Int) {
        var tails: [UInt8: Int] = [:]
        for i in notes.indices where notes[i].continues && notes[i].end == checkpoint {
            tails[notes[i].midi] = i
        }
        for note in batch {
            if note.start == checkpoint, let index = tails.removeValue(forKey: note.midi) {
                let before = notes[index].end - notes[index].start
                let after = note.end - note.start
                notes[index].activation = (notes[index].activation * Float(before) + note.activation * Float(after))
                    / Float(max(1, before + after))
                notes[index].end = note.end
                notes[index].continues = note.continues
            } else {
                notes.append(note)
            }
        }
        checkpoint = end
    }

    package static let descriptorIDs = ["harmony---estimated_notes_per_second", "harmony---estimated_pitch_classes",
        "harmony---estimated_pitch_span_semitones", "harmony---estimated_note_duration_seconds",
        "harmony---estimated_pitch_class_entropy", "harmony---estimated_polyphonic_time_fraction",
        "harmony---estimated_pitched_time_fraction"]

    package func descriptors(from lower: Double = 0, through upper: Double? = nil) -> [MusicDescriptor] {
        let begin = max(0, Int(lower * MusicNoteDecoder.sampleRate))
        let end = min(checkpoint, Int((upper ?? Double(checkpoint) / MusicNoteDecoder.sampleRate) * MusicNoteDecoder.sampleRate))
        guard end - begin >= Int(MusicNoteDecoder.sampleRate) else { return [] }
        let selected = notes.filter { $0.start < end && $0.end > begin }
        guard !selected.isEmpty else { return [] }
        var classes = Array(repeating: 0.0, count: 12)
        var changes: [(Int, Int)] = []
        for note in selected {
            let start = max(begin, note.start), stop = min(end, note.end)
            classes[Int(note.midi) % 12] += Double(stop - start)
            changes += [(start, 1), (stop, -1)]
        }
        changes.sort { $0.0 < $1.0 }
        var last = begin, active = 0, pitched = 0, overlapping = 0
        for (position, change) in changes {
            if active > 0 { pitched += position - last }
            if active > 1 { overlapping += position - last }
            active += change
            last = position
        }
        let frames = Float(end - begin)
        let total = classes.reduce(0, +)
        let entropy = classes.lazy.filter { $0 > 0 }.map { $0 / total }.reduce(0) { $0 - $1 * log2($1) }
        let pitches = selected.map(\.midi)
        let span = Float(Int(pitches.max() ?? 0) - Int(pitches.min() ?? 0))
        let durations = selected.map { $0.end - $0.start }.sorted()
        let values: [Float] = [
            Float(selected.count) / (frames / Float(MusicNoteDecoder.sampleRate)),
            Float(classes.filter { $0 > 0 }.count), span,
            Float(durations[durations.count / 2]) / Float(MusicNoteDecoder.sampleRate),
            Float(entropy), Float(overlapping) / frames, Float(pitched) / frames
        ]
        return zip(Self.descriptorIDs, values).map { MusicDescriptor(id: $0.0, value: $0.1, source: "Basic Pitch") }
    }
}

package enum MusicNoteDecoder {
    package static let sampleRate = 22_050.0
    package static let hop = 256
    package static let pitches = 88
    package static let frameCount = 172
    package static let samplesPerWindow = 43_844
    package static let context = 15 * hop
    package static let windowAdvance = samplesPerWindow - 2 * context
    package static let minimumNoteFrames = 5

    package static func decode(activations: [Float], onsets: [Float], start: Int, end: Int) -> [TranscribedMusic.Note] {
        guard end > start, activations.count == frameCount * pitches, onsets.count == activations.count else { return [] }
        let first = context / hop
        let limit = min(frameCount - first, first + (end - start + hop - 1) / hop)
        var result: [TranscribedMusic.Note] = []
        for pitch in 0..<pitches {
            var started: Int?
            var strength: Float = 0
            var frames = 0
            func finish(at frame: Int, continuing: Bool = false) {
                guard let onset = started else { return }
                if frames >= minimumNoteFrames || continuing || onset == first {
                    let lower = start + (onset - first) * hop
                    let upper = continuing ? end : min(end, start + (frame - first) * hop)
                    if upper > lower {
                        result.append(.init(start: lower, end: upper, midi: UInt8(pitch + 21),
                            activation: strength / Float(max(1, frames)), continues: continuing))
                    }
                }
                started = nil
                strength = 0
                frames = 0
            }
            for frame in first..<limit {
                let index = frame * pitches + pitch
                let value = activations[index]
                let onset = onsets[index]
                let attack = onset >= 0.5 && onset >= onsets[index - pitches] && onset > onsets[index + pitches]
                if !value.isFinite || value < 0.30 {
                    finish(at: frame)
                    continue
                }
                if attack && frames >= minimumNoteFrames { finish(at: frame) }
                if started == nil { started = frame }
                strength += value
                frames += 1
            }
            finish(at: limit, continuing: end - start >= windowAdvance)
        }
        return result.sorted { $0.start == $1.start ? $0.midi < $1.midi : $0.start < $1.start }
    }
}
