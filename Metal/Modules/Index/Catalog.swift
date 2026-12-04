#if SWIFT_PACKAGE
import Audio
#endif

/// The main-thread view of the worker's immutable checkpoints.
package final class Catalog {
    package let worker = Worker.shared
    package private(set) var summaries: [String: Analysis] = [:]
    package private(set) var details: [String: Analysis] = [:]
    package private(set) var generation = 0
    private var order: [String] = []

    package init() {}

    @discardableResult
    package func retain(_ ids: Set<String>) -> Int {
        generation += 1
        summaries = summaries.filter { ids.contains($0.key) }
        details = details.filter { ids.contains($0.key) }
        order.removeAll { !ids.contains($0) }
        return generation
    }

    package func remember(_ analysis: Analysis, for id: String) {
        summaries[id] = analysis
    }

    package func rememberDetails(_ analysis: Analysis, for id: String, retaining replay: Set<String>) {
        details[id] = analysis
        order.removeAll { $0 == id }
        order.append(id)
        if order.count > 20 {
            let removed = order.firstIndex { !replay.contains($0) } ?? 0
            details.removeValue(forKey: order.remove(at: removed))
        }
    }

    package func clearDetails() {
        details.removeAll()
        order.removeAll()
    }

    package var analyses: [String: Analysis] {
        summaries.merging(details) { _, detailed in detailed }
    }
}
