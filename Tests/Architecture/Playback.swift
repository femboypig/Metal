import AVFoundation

@MainActor
func checkPlayback() async throws {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    let files = FileManager.default
    let scratch = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let documents = scratch.appendingPathComponent("Documents")
    let suite = "metal.library.checks." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer {
        defaults.removePersistentDomain(forName: suite)
        try? files.removeItem(at: scratch)
    }
    try files.createDirectory(at: scratch, withIntermediateDirectories: true)
    let names = ["First.wav", "Second.wav"]
    let sources = names.map { scratch.appendingPathComponent($0) }
    for source in sources {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let file = try AVAudioFile(forWriting: source, settings: format.settings)
        let samples = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_000)!
        samples.frameLength = samples.frameCapacity
        for frame in 0..<Int(samples.frameLength) {
            samples.floatChannelData![0][frame] = Float(sin(Double(frame) * 2 * .pi * 440 / 16_000)) * 0.01
        }
        try file.write(from: samples)
    }

    let library = Store(root: documents)
    let imported: Set<String> = await withCheckedContinuation { wait in
        library.importFiles(sources) { wait.resume(returning: $0) }
    }
    guard imported == Set(names) else { throw Failure(description: "Library import lost a file") }
    library.playlists["Test"] = names.reversed().map { $0 }
    library.savePlaylists(defaults: defaults)
    defaults.removeObject(forKey: "Metal_Playlists")

    let reopened = Store(root: documents)
    reopened.restorePlaylists(defaults: defaults)
    _ = try reopened.scan()
    guard reopened.tracks.map({ $0.url.lastPathComponent }) == names,
          reopened.playlists["Test"] == Array(names.reversed()) else {
        throw Failure(description: "Files or playlist order failed to reopen")
    }

    let player = Engine<Track>()
    player.items = reopened.tracks
    player.index = 0
    guard player.next(in: player.items)?.url == player.items[1].url,
          player.previous(in: player.items) == nil else {
        throw Failure(description: "Queue neighbors changed after moving queue policy")
    }
    player.repeats = true
    guard player.previous(in: player.items)?.url == player.items[1].url else {
        throw Failure(description: "Repeat queue lost the wrapped track")
    }
    player.repeats = false
    guard player.sleep.schedule(minutes: 5, expiring: { preconditionFailure("Unexpected timer expiry") }),
          player.sleep.endDate != nil else { throw Failure(description: "Sleep timer did not set a deadline") }
    player.sleep.cancel()
    guard player.sleep.endDate == nil else { throw Failure(description: "Canceled timer retained a deadline") }
    try player.configure()
    guard player.activate() else { throw Failure(description: "Could not activate audio session") }
    defer {
        player.transition.cancel(keeping: nil)
        player.stop()
        player.deactivateIfIdle()
    }

    func load(_ track: Track) async throws -> AVAudioPlayer {
        try await withCheckedThrowingContinuation { wait in
            player.load(track.url) { wait.resume(with: $0) }
        }
    }

    let first = try await load(player.items[0])
    let second = try await load(player.items[1])
    player.index = 0
    guard player.start(first, at: 0), player.audio === first else {
        throw Failure(description: "Player did not play the imported file")
    }
    player.transition.prepare(track: player.items[0].url, knownBPM: 120)
    guard player.transition.startTransition(from: first, to: second, onPlayStarted: { _ in }, completion: { _ in }) else {
        throw Failure(description: "Transition did not start")
    }
    player.transition.cancel(keeping: first)
    guard !player.transition.isTransitioning, player.audio === first else {
        throw Failure(description: "Canceling DJ transition lost the current player")
    }
    player.index = 1
    guard player.start(second, at: 0), player.audio === second, !first.isPlaying else {
        throw Failure(description: "Track switching left the wrong player active")
    }
}
