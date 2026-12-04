import Foundation

final class Queue {
    struct Job {
        let url: URL
        let size: Int
        let modified: Date
        var id: String { url.lastPathComponent }
    }

    struct Pending {
        let quick: Bool
        let survey: Bool
        let detail: Set<String>
    }

    enum Selection {
        case quick(Job)
        case detail(Job, replay: Bool, priority: Bool)
        case retry
        case complete
    }

    var jobs: [Job] = []
    var pending: [String: Pending] = [:]
    var detailOrder: [String] = []
    var byID: [String: Job] = [:]
    var replayWindows: [String: [Double]] = [:]
    var priorityIDs: [String] = []
    private var preferPriority = true

    func nextDetail(where canRun: (String, Set<String>) -> Bool) -> Job? {
        detailOrder.lazy.first { id in
            self.pending[id].map { canRun(id, $0.detail) } ?? false
        }.flatMap { byID[$0] }
    }

    func next(playing: String?, canEncode: Bool, canRunDetail: (String, Set<String>) -> Bool) -> Selection {
        let playingJob = playing.flatMap { pending[$0]?.quick == true ? byID[$0] : nil }
        if preferPriority, canEncode, let playingJob {
            preferPriority = false
            return .quick(playingJob)
        }
        let preferredID = preferPriority ? priorityIDs.first : nil
        if preferredID == nil, canEncode, let job = jobs.first(where: { pending[$0.id]?.quick == true }) {
            preferPriority = true
            return .quick(job)
        }
        let survey = jobs.first { pending[$0.id]?.survey == true }
        let detail = nextDetail(where: canRunDetail)
        let replayID = preferPriority && canEncode ? replayWindows.keys.sorted().first : nil
        let replay = replayID.flatMap { byID[$0] }
        let priority = preferredID.flatMap { byID[$0] }
        let special = replay ?? priority
        if let job = special ?? survey ?? detail {
            preferPriority = special == nil
            return .detail(job, replay: replay != nil, priority: priority != nil)
        }
        if !preferPriority {
            preferPriority = true
            return .retry
        }
        return .complete
    }
}
