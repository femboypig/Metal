import AVFoundation
#if canImport(Core)
import Core
#endif

/// Owns the live player, staged audio, transition and playback queue.
package final class Engine<Item>: NSObject, AVAudioPlayerDelegate {
    package private(set) var audio: AVAudioPlayer?
    package let transition = Transition()
    package var items: [Item] = []
    package var index: Int? { didSet { didSelect?() } }
    package var source: ListeningSource = .library { didSet { sourceChanged?(oldValue) } }
    package var context = "ALL SONGS"
    package var shuffle = false { didSet { shuffleChanged?() } }
    package var repeats = false { didSet { repeatChanged?() } }
    package var shuffleOrder: [Int] = []
    package var shufflePosition = 0

    package var didSelect: (() -> Void)?
    package var sourceChanged: ((ListeningSource) -> Void)?
    package var shuffleChanged: (() -> Void)?
    package var repeatChanged: (() -> Void)?
    package var didFinish: ((AVAudioPlayer, Bool) -> Void)?

    package var progressTimer: Timer?
    package var sleepTimer: Timer?
    package var sleepFadeTimer: Timer?
    package weak var sleepFadePlayer: AVAudioPlayer?
    package var sleepFadeVolume: Float = 1
    package var sleepTimerEndDate: Date?
    package var savedBucket = -1

    private var sessionActive = false
    private var prepared: AVAudioPlayer?
    private var preparationID = 0
    private var load: DispatchWorkItem?
    private var loadID: UUID?
    private let loading = DispatchQueue(label: "metal.playback.load", qos: .userInitiated)
    private let preparation = DispatchQueue(label: "net.femboypig.Metal.playback-preparation", qos: .userInitiated)

    package override init() { super.init() }
    package var isLoading: Bool { loadID != nil }

    package func load(_ url: URL, result: @escaping (Result<AVAudioPlayer, Error>) -> Void) {
        cancelLoad()
        if let ready = takePrepared(url) {
            result(.success(ready))
            return
        }
        let id = UUID()
        loadID = id
        discardPreparation()
        let work = DispatchWorkItem { [weak self] in
            let prepared = Result {
                let player = try AVAudioPlayer(contentsOf: url)
                player.prepareToPlay()
                return player
            }
            DispatchQueue.main.async {
                guard let self, self.loadID == id else { return }
                self.cancelLoad()
                result(prepared)
            }
        }
        load = work
        loading.async(execute: work)
    }

    package func cancelLoad() {
        loadID = nil
        load?.cancel()
        load = nil
    }

    package func prepare(_ url: URL) {
        guard prepared?.url != url else { return }
        preparationID += 1
        let id = preparationID
        preparation.async { [weak self] in
            guard let audio = try? AVAudioPlayer(contentsOf: url) else { return }
            audio.prepareToPlay()
            DispatchQueue.main.async {
                guard let self, self.preparationID == id, self.audio?.url != url else { return }
                self.prepared = audio
            }
        }
    }

    package func discardPreparation() {
        preparationID += 1
        prepared = nil
    }

    package func takePrepared(_ url: URL) -> AVAudioPlayer? {
        guard prepared?.url == url else { return nil }
        defer { prepared = nil }
        return prepared
    }

    package func start(_ prepared: AVAudioPlayer, at position: TimeInterval) -> Bool {
        audio?.stop()
        adopt(prepared)
        prepared.currentTime = position < prepared.duration - 1 ? min(max(0, position), prepared.duration) : 0
        savedBucket = Int(prepared.currentTime) / 30
        if prepared.play() { return true }
        audio = nil
        return false
    }

    package func adopt(_ active: AVAudioPlayer) {
        audio = active
        observe()
    }

    package func observe() { audio?.delegate = self }

    package func stop() {
        audio?.stop()
        audio = nil
        progressTimer?.invalidate()
    }

    package func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard audio === player else { return }
        didFinish?(player, flag)
    }

    #if os(iOS)
    package func configure() throws {
        try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [])
    }

    @discardableResult
    package func activate() -> Bool {
        guard !sessionActive else { return true }
        do {
            try AVAudioSession.sharedInstance().setActive(true)
            sessionActive = true
            return true
        } catch {
            print("Failed to activate Audio Session: \(error)")
            return false
        }
    }

    package func deactivateIfIdle() {
        guard sessionActive, audio?.isPlaying != true else { return }
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            sessionActive = false
        } catch {
            print("Failed to deactivate Audio Session: \(error)")
        }
    }
    #endif
}
