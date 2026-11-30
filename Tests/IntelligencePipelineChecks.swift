import AVFoundation
import Foundation

@main
enum IntelligencePipelineChecks {
    static func wait(_ message: String, until ready: () -> Bool) {
        let deadline = Date().addingTimeInterval(60)
        while !ready(), Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.025))
        }
        guard ready() else { fatalError(message) }
    }

    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let audio = root.appendingPathComponent("импорт — music.wav")
        let cache = root.appendingPathComponent("index")
        let format = AVAudioFormat(standardFormatWithSampleRate: 24_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 115_200)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) {
            let t = Double(i) / format.sampleRate
            buffer.floatChannelData![0][i] = Float(0.32 * sin(2 * .pi * 220 * t) + 0.12 * sin(2 * .pi * 660 * t))
        }
        do {
            let file = try AVAudioFile(forWriting: audio, settings: format.settings)
            try file.write(from: buffer)
        }

        let indexer = IntelligenceIndexer()
        let id = audio.lastPathComponent
        var records: [String: IntelligenceAnalysis] = [:]
        indexer.update(urls: [audio], root: cache) { records[$0] = $1 }
        indexer.setEnabled(true)
        wait("No real embeddings or classifier values were published") {
            records[id]?.embedding.count == 1536 && !(records[id]?.tags ?? []).isEmpty
        }
        let noteDeadline = Date().addingTimeInterval(45)
        while (records[id]?.survey?.transcription?.checkpoint ?? 0) < 100_000 &&
              Date() < noteDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }
        if (records[id]?.survey?.transcription?.checkpoint ?? 0) < 100_000 {
            var snapshot: IntelligenceIndexStats?
            indexer.snapshot { snapshot = $0 }
            wait("Missing failed-index snapshot") { snapshot != nil }
            let summary = records[id]
            var clues = ["pitch status: \(snapshot?.pitchStatus ?? "none")",
                "errors: \(snapshot?.errors.map(\.error) ?? [])",
                "pause: \(snapshot?.pauseReason ?? "none")",
                "note checkpoint: \(summary?.survey?.transcription?.checkpoint ?? 0)",
                "MERT cursor: \(summary?.detailCursor ?? 0)",
                "LUFS done: \(summary?.survey?.loudnessComplete ?? false)",
                "analysis batches: \(snapshot?.analysisSeconds.count ?? 0)"]
            indexer.loadDetails(id: id) { detail in
                clues.append("DSP checkpoint: \(detail?.survey?.coveredUntil ?? 0)")
            }
            wait("Missing failed-index detail") { clues.count == 8 }
            fatalError("Note analysis did not complete: \(clues.joined(separator: " | "))")
        }
        wait("No persisted YAMNet voice and instrument scores") {
            records[id]?.tags?.contains(where: { $0.id == "instrument---voice" && $0.source.contains("YAMNet") }) == true
        }
        guard let anchors = records[id]?.fragmentAnchors, let anchor = anchors.first else {
            fatalError("No compact fragment search anchors in the index")
        }
        precondition(anchors.count <= FragmentRetrieval.maximumAnchors
            && anchor.signature.count == FragmentRetrieval.dimensions
            && abs(FragmentRetrieval.cosine(anchor.signature, anchor.signature) - 1) < 1e-6)
        var details: IntelligenceAnalysis?
        indexer.loadDetails(id: id) { details = $0 }
        wait("No persisted segment details") { !(details?.segments ?? []).isEmpty }
        precondition(details?.survey?.soundSources?.frames.isEmpty == false)

        let now = Date().timeIntervalSince1970
        let history = (0..<18).map { i -> ListeningSessionEvent in
            let skipped = i % 2 == 0
            return ListeningSessionEvent(filename: id, timestamp: now - Double(18 - i), hour: 10,
                weekday: 1, listenedSeconds: skipped ? 0.5 : 4.5, progress: skipped ? 0.1 : 0.94,
                skipped: skipped, source: .pulseVibe, reason: skipped ? .next : .completed, duration: 4.8,
                manuallySelected: !skipped)
        }
        let profile = MetalIntelligence.fit(events: history, analyses: records, favorites: [],
            previous: nil, now: now, hour: 10, weekday: 1)
        precondition(profile.completionHead.trainingCounts["positive", default: 0] > 0)
        precondition(profile.skipHead.trainingCounts["positive", default: 0] > 0)
        precondition(!profile.longTerm.isEmpty && !profile.negative.isEmpty)
        let evidence = MetalIntelligence.evidence(for: records[id], id: id, profile: profile)
        precondition(evidence.preference > 0 && evidence.avoidance > 0 && !evidence.features.isEmpty)
        var status: IntelligenceIndexStats?
        indexer.setEnabled(false)
        indexer.snapshot { status = $0 }
        wait("No index status") { status != nil }
        precondition(status?.total == 1 && status?.eligible == 1)
        precondition(status?.mertStatus == "Inference completed" && status?.tagStatus == "Inference completed")

        // A fresh inactive worker must hydrate disk state without reopening either model.
        let reopened = IntelligenceIndexer()
        var restored: IntelligenceAnalysis?
        reopened.update(urls: [audio], root: cache) { _, result in restored = result }
        wait("A fresh worker failed to publish disk state before activation") { restored != nil }
        precondition(restored?.embedding.count == 1536)
        precondition(restored?.fragmentAnchors?.first?.signature == anchors.first?.signature)
        var reopenedStatus: IntelligenceIndexStats?
        reopened.snapshot { reopenedStatus = $0 }
        wait("No reopened index status") { reopenedStatus != nil }
        precondition(reopenedStatus?.mertInferenceSeconds.isEmpty == true)
        precondition(restored?.survey?.transcription?.checkpoint == records[id]?.survey?.transcription?.checkpoint)
        precondition(reopenedStatus?.indexBytes ?? 0 > 0)

        reopened.reset()
        var resetStatus: IntelligenceIndexStats?
        reopened.snapshot { resetStatus = $0 }
        wait("No reset index status") { resetStatus != nil }
        precondition(resetStatus?.total == 1 && resetStatus?.coverage.isEmpty == true)
        var rebuilt: IntelligenceAnalysis?
        reopened.update(urls: [audio], root: cache) { _, result in rebuilt = result }
        reopened.setEnabled(true)
        wait("Reset worker failed to re-register and publish") { rebuilt?.embedding.count == 1536 }
        reopened.setEnabled(false)
        var stopped = false
        reopened.snapshot { _ in stopped = true }
        wait("Worker did not stop") { stopped }
        print("Intelligence pipeline: PCM → real Core ML inference → persistent cache → history → trained heads; restart and reset passed")
    }
}
