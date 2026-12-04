#if SWIFT_PACKAGE
import Audio
#endif
#if canImport(Core)
import Core
#endif
import AVFoundation
import CoreML
import CryptoKit
import os

extension Worker {
    func cacheURL(for id: String) -> URL? {
        let key = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
        return root?.appendingPathComponent(key).appendingPathExtension("mert")
    }

    func read(_ job: Job) -> Analysis? {
        if let cached = richCache[job.id] { return cached }
        guard let url = cacheURL(for: job.id) else { return nil }
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > Self.maximumCheckpointBytes {
            diagnostics.skipped[job.id] = "Existing checkpoint is too large to load safely. The file was preserved."
            return nil
        }
        let result: Analysis
        do {
            let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
            result = try PropertyListDecoder().decode(Analysis.self, from: bytes)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch let error as CocoaError where error.code == .fileReadNoPermission {
            diagnostics.storageError = error.localizedDescription
            return nil
        } catch {
            diagnostics.skipped[job.id] = "Existing checkpoint is unreadable and was preserved: " + error.localizedDescription
            return nil
        }
        guard result.size == job.size, result.modified == job.modified else { return nil }
        guard result.revision.hasPrefix("mert-"), result.revision != Analysis.revision ||
            result.embedding.count == 1536 || result.embedding.isEmpty else {
            diagnostics.skipped[job.id] = "Existing checkpoint has an unsupported encoder record. The file was preserved."
            return nil
        }
        let current = result.forCurrentEncoder
        remember(current, id: job.id)
        return current
    }

    func retryURL(_ job: Job) -> URL? {
        cacheURL(for: job.id)?.deletingPathExtension().appendingPathExtension("retry")
    }

    func restoreRetry(for job: Job) {
        guard let url = retryURL(job), let data = try? Data(contentsOf: url),
              let record = try? PropertyListDecoder().decode(FailureCheckpoint.self, from: data),
              record.trackID == job.id, record.size == job.size, record.modified == job.modified,
              record.revision == Self.failureRevision else { return }
        retryRecords[job.id] = record
        if record.attempts >= 3 {
            diagnostics.skipped[job.id] = "\(record.stage) · \(record.lastError)"
        }
    }

    func clearRetry(for job: Job) {
        guard retryRecords.removeValue(forKey: job.id) != nil, let url = retryURL(job) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func persist(_ result: Analysis, for job: Job) throws {
        let live = try Self.job(for: job.url)
        guard live.size == job.size, live.modified == job.modified,
              let output = cacheURL(for: job.id) else { throw CocoaError(.fileReadCorruptFile) }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        var options: Data.WritingOptions = .atomic
        #if os(iOS)
        options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        #endif
        let previousSize = try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize
        let data = try encoder.encode(result)
        guard data.count <= Self.maximumCheckpointBytes else { throw IndexFailure.checkpointTooLarge }
        let backgroundCheckpoint = hasOnlyBackgroundPermission
        try data.write(to: output, options: options)
        diagnostics.cacheEntries += previousSize == nil ? 1 : 0
        diagnostics.indexBytes += data.count - (previousSize ?? 0)
        remember(result, id: job.id)
        diagnostics.savedCheckpoints = (diagnostics.savedCheckpoints ?? 0) + 1
        diagnostics.activeCheckpoint = checkpointDescription(result)
        diagnostics.lastCheckpointAt = Date()
        if backgroundCheckpoint {
            diagnostics.lastBackgroundCheckpointAt = diagnostics.lastCheckpointAt
        }
        diagnostics.lastCheckpointTrack = job.id
        diagnostics.lastCheckpointStage = result.checkpointStage ?? diagnostics.phase
    }

    func checkpointDescription(_ result: Analysis?) -> String? {
        guard let result else { return nil }
        let survey = result.survey
        let dsp = String(format: "%.0f", survey?.coveredUntil ?? 0)
        let dense = String(format: "%.0f", result.detailCursor ?? 0)
        let notes = survey?.transcription?.checkpoint ?? 0
        let peak = survey?.truePeak?.frames ?? 0
        return "\(result.segments.count) MERT windows · DSP \(dsp) s · dense \(dense) s · \(notes) Basic Pitch samples · \(peak) true-peak frames · \(survey?.soundSources?.frames.count ?? 0) YAMNet windows · \(survey?.vocal?.windows.count ?? 0) vocal windows"
    }
}
