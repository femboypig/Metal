import Foundation

/// Tracks the one lookup allowed to update the current lyrics presentation.
@MainActor
package final class Session {
    package private(set) var track: URL?
    package private(set) var identity = ""
    private var task: Task<Void, Never>?
    private var revision = 0

    package init() {}

    deinit { task?.cancel() }

    package func needsLoad(_ track: URL, force: Bool) -> Bool {
        force || self.track != track
    }

    package func invalidate() {
        revision += 1
        task?.cancel()
        task = nil
        track = nil
    }

    package func cancelPending() {
        if task != nil { invalidate() }
    }

    package func load(_ track: URL, query: LyricsQuery, force: Bool,
                      isCurrent: @escaping () -> Bool,
                      receive: @escaping (LyricsDocument?, LyricsLookupState) -> Void) {
        invalidate()
        let revision = self.revision
        self.track = track
        identity = ""
        task = Task { [weak self] in
            let result = await LyricsService.shared.load(url: track, query: query, force: force)
            guard !Task.isCancelled, let self, self.revision == revision else { return }
            self.task = nil
            guard isCurrent() else { return }
            self.identity = result.0
            receive(result.1, result.2)
        }
    }
}
