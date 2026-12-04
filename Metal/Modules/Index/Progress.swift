#if SWIFT_PACKAGE
import Audio
#endif
#if canImport(Core)
import Core
#endif
import Foundation
#if canImport(Accelerate)
import Accelerate
#endif

package struct IntelligenceFragmentMatch: Codable {
    package let trackID: String
    package let start: Double
    package let end: Double
    package let similarity: Float
}

package struct IntelligenceCoverage: Codable {
    package var dsp: Double
    package var mert: Double
    package var pitch: Double?
    package var soundSources: Double?
    package var vocalCoverage: Double?
    package let segments: Int
    package let characteristics: Int
    package var completedSurvey: Bool?
    package var denseCursor: Double?
    package var soundSourceCursor: Double?
    package var vocalCursor: Double?
    package init(_ result: Analysis) {
        let duration = max(0.001, result.duration ?? 0)
        dsp = min(1, (result.survey?.coveredUntil ?? 0) / duration)
        completedSurvey = result.survey?.dspComplete ?? (dsp >= 0.999)
        mert = result.neuralCoverage ?? 0
        denseCursor = result.detailCursor.map { min(1, max(0, $0 / duration)) }
        soundSourceCursor = result.survey?.soundSources.map { min(1, $0.cursor / duration) }
        vocalCursor = result.survey?.vocal.map { min(1, $0.cursor / duration) }
        vocalCoverage = result.survey?.vocal.map {
            min(1, $0.windows.reduce(0) { $0 + $1.end - $1.start } / duration)
        }
        soundSources = result.survey?.soundSources.map {
            min(1, $0.frames.reduce(0) { $0 + $1.end - $1.start } / duration)
        }
        pitch = result.survey?.transcription.map { min(1, Double($0.checkpoint) / MusicNoteDecoder.sampleRate / duration) }
        segments = result.segments.count
        characteristics = result.descriptorCount
    }

    package func fraction(for stage: String) -> Double? {
        switch stage {
        case "Dense MERT": return denseCursor
        case "Basic Pitch": return pitch
        case "YAMNet": return soundSourceCursor
        case "Open-Unmix": return vocalCursor
        default: return nil
        }
    }
}

package struct IntelligenceStageProgress: Codable {
    package let name: String
    package let fraction: Double?
}

package struct IntelligenceIndexError: Codable {
    package let trackID: String
    package let error: String
}

package struct IntelligenceIndexStep: Codable {
    package let time: Date
    package let stage: String
    package let detail: String
}

package enum LibraryIndexBackgroundWork {
    package static func shouldRequest(_ stats: IntelligenceIndexStats, retryOpeningLibrary: Bool,
                              leavingForeground: Bool) -> Bool {
        stats.hasSchedulableWork || retryOpeningLibrary ||
            (leavingForeground && stats.queueReady != true && stats.submittedFiles > 0)
    }

    package static func earliestStart(now: Date, notBefore: Date, activeGrant: Bool) -> Date {
        max(notBefore, now.addingTimeInterval(activeGrant ? 15 * 60 : 60))
    }
}

package struct IntelligenceIndexStats: Codable {
    package var queueReady: Bool?
    package var pendingTrackIDs: Set<String>?
    package var pendingInitialTrackIDs: Set<String>?
    package var completedStages: [String: Int]?
    package var completedTracks: Int?
    package var savedCheckpoints: Int?
    package var detailProgress: IntelligenceStageProgress?
    package var lastBackgroundCheckpointAt: Date?
    package var activeCheckpoint: String?
    package var hasSchedulableWork: Bool {
        queueReady == true && !(pendingTrackIDs ?? []).isEmpty
    }

    package var snapshotAt: Date?
    package var workerState: String?
    package var workerReason: String?
    package var queuedQuick: Int?
    package var pendingStages: [String: Int]?
    package var deferredStages: [String: Int]?
    package var blockedStages: [String]?
    package var lastCheckpointAt: Date?
    package var lastCheckpointTrack: String?
    package var lastCheckpointStage: String?
    package var submittedFiles = 0
    package var activeTrack: String?
    package var inFlightStage: String?
    package var stageStartedAt: Date?
    package var libraryRegistered = false
    package var storageError: String?
    package var phase = "Waiting for library"
    package var analysisPace: String?
    package var queuedSurvey = 0
    package var queuedDetail = 0
    package var priorityTracks: [String] = []
    package var playbackTrack: String?
    package var tracedTrack: String?
    package var trace: [IntelligenceIndexStep] = []
    package var pitchLoaded = false
    package var richCacheEntries = 0
    package var total = 0
    package var eligible = 0
    package var skipped: [String: String] = [:]
    package var mertStatus = "Idle"
    package var mertComputeUnits: String?
    package var mertFailureStage: String?
    package var mertLoadSeconds: [Double] = []
    package var mertUsesCPUFallback = false
    package var mertFallbackReason: String?
    package var tagStatus = "Idle"
    package var coverage: [String: IntelligenceCoverage] = [:]
    package var errors: [IntelligenceIndexError] = []
    package var errorCount = 0
    package var analysisSeconds: [String: Double] = [:]
    package var mertInferenceSeconds: [Double] = []
    package var tagInferenceSeconds: [Double] = []
    package var mertLoaded = false
    package var tagsLoaded = false
    package var tagError: String?
    package var vocalStatus: String?
    package var vocalLoaded: Bool?
    package var vocalInferenceSeconds: [Double]?
    package var vocalWindowSeconds: [Double]?
    package var soundSourceStatus: String?
    package var soundSourceLoaded: Bool?
    package var soundSourceInferenceSeconds: [Double]?
    package var pitchStatus: String?
    package var pitchInferenceSeconds: [Double]?
    package var indexBytes = 0
    package var cacheEntries = 0
    package var pauseReason: String?

    package var completedDSP: Int { coverage.values.filter { $0.completedSurvey ?? ($0.dsp >= 0.999) }.count }

    package var visibleProgress: IntelligenceStageProgress? {
        let files = max(0, total - skipped.count)
        guard queueReady == true, files > 0 else { return nil }
        if let quick = queuedQuick, quick > 0 {
            return IntelligenceStageProgress(name: "Quick MERT",
                fraction: Double(max(0, files - quick)) / Double(files))
        }
        if queuedSurvey > 0 {
            let finished = Double(max(0, files - queuedSurvey))
            let partial = coverage.reduce(0.0) { value, entry in
                let (id, track) = entry
                return value + (skipped[id] != nil || track.completedSurvey == true ? 0 : track.dsp)
            }
            return IntelligenceStageProgress(name: "DSP Survey", fraction: min(1, (finished + partial) / Double(files)))
        }
        if completedTracks == files { return IntelligenceStageProgress(name: "Indexing complete", fraction: 1) }
        return detailProgress
    }

    package var averageAnalysisSeconds: Double? {
        let completed = analysisSeconds.filter { coverage[$0.key]?.completedSurvey == true }
        return completed.isEmpty ? nil : completed.values.reduce(0, +) / Double(completed.count)
    }

    package mutating func record(id: String, duration: Double, result: Analysis) {
        analysisSeconds[id, default: 0] += duration
        coverage[id] = IntelligenceCoverage(result)
    }

    package mutating func addInference(_ seconds: Double, isTag: Bool) {
        if isTag {
            tagInferenceSeconds.append(seconds)
            if tagInferenceSeconds.count > 512 { tagInferenceSeconds.removeFirst(128) }
        } else {
            mertInferenceSeconds.append(seconds)
            if mertInferenceSeconds.count > 512 { mertInferenceSeconds.removeFirst(128) }
        }
    }
}

/// Each descriptor learns its own scale from listening history. Contributions
/// are averaged within families, capping the total influence of extra features.
