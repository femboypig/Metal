import Foundation
import AVFoundation

@main
enum PulseExperienceChecks {
    static func main() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let invitation = PulseInvitation.nextDate(after: now, lastScheduled: nil, listeningHours: [12, 12, 19], calendar: calendar)
        precondition(invitation > now && calendar.component(.hour, from: invitation) == 12)
        let next = PulseInvitation.nextDate(after: invitation, lastScheduled: invitation, listeningHours: [12], calendar: calendar)
        precondition(!calendar.isDate(invitation, inSameDayAs: next))
        precondition(PulseInvitation.modes(hour: 14, recent: []).first == .discover)
        precondition(PulseInvitation.modes(hour: 14, recent: [.discover]).first == .forYou)
        precondition(Set(PulseInvitation.modes(hour: 20, recent: [.rediscover, .discover])) == Set(Mode.allCases))
        for isVibe in [false, true] {
            for isPlaying in [false, true] {
                let state = Status(hasPlayer: true, isVibe: isVibe,
                    isPlaying: isPlaying, hasTracks: true)
                precondition(state.title == (isVibe ? "Your vibe." : "Now Playing"))
                precondition(state.resumesPlayback && state.isEnabled)
                precondition(state.accessibilityLabel == (isPlaying ? "Pause" : "Resume"))
            }
        }
        let idle = Status(hasPlayer: false, isVibe: false, isPlaying: false, hasTracks: true)
        precondition(idle.title == "Your vibe." && !idle.resumesPlayback && idle.isEnabled)
        precondition(!Status(hasPlayer: false, isVibe: false, isPlaying: false, hasTracks: false).isEnabled)
        for height in [568.0, 667, 812, 844, 932, 1024] {
            for safeTop in [20.0, 47, 59] {
                let miniTop = height - 34 - 8 - 60
                let drawer = DrawerGeometry(safeTop: safeTop, miniPlayerTop: miniTop)
                precondition(drawer.top(progress: 0) + DrawerGeometry.searchOverscan == safeTop + 92)
                precondition(abs(drawer.top(progress: 1) + 56 + DrawerGeometry.searchOverscan - (miniTop - 10)) < 0.001)
                precondition(drawer.top(progress: -1) == drawer.expandedTop)
                precondition(drawer.top(progress: 2) == drawer.collapsedTop)
                precondition(drawer.destination(progress: 0.6, velocity: 0) == 1)
                precondition(drawer.destination(progress: 0.4, velocity: 0) == 0)
                precondition(drawer.destination(progress: 0.4, velocity: 2000) == 1)
                precondition(drawer.destination(progress: 0.6, velocity: -2000) == 0)
            }
        }
        // Restore collapsed geometry before any mini-player child frame exists.
        for height in [568.0, 667, 844, 932, 1024] {
            for safeBottom in [0.0, 21, 34] {
                let drawer = DrawerGeometry(safeTop: 59, safeBottom: safeBottom, containerHeight: height)
                let miniTop = height - safeBottom - DrawerGeometry.miniPlayerBottomSpacing
                    - DrawerGeometry.miniPlayerHeight
                precondition(drawer.miniPlayerTop == miniTop)
                precondition(abs(drawer.top(progress: 1) - (miniTop - DrawerGeometry.collapsedTopSpacing)) < 0.001)
                let searchBottom = drawer.top(progress: 1) + DrawerGeometry.searchOverscan + 44
                precondition(searchBottom < miniTop - 10,
                    "A restored collapsed search field must stay above the mini-player on the first layout")
                let resolved = DrawerGeometry(safeTop: 59, miniPlayerTop: miniTop)
                precondition(drawer.top(progress: 1) == resolved.top(progress: 1),
                    "Initial and subsequent layouts must use the same collapsed position")
            }
        }
        let tiny = DrawerGeometry(safeTop: 59, miniPlayerTop: 140)
        precondition(tiny.travel == 0 && tiny.destination(progress: 1, velocity: 2000) == 0)

        for destination in [0.0, 1.0] {
            for velocity in [-3.0, 0, 3] {
                var state = (position: 1 - destination, velocity: velocity, finished: false)
                for _ in 0..<120 {
                    state = DrawerMotion.step(position: state.position, velocity: state.velocity,
                        target: destination, delta: 1.0 / 60)
                    precondition((0...1).contains(state.position), "Drawer must never overshoot")
                    if state.finished { break }
                }
                precondition(state.finished && state.position == destination, "Drawer must settle precisely")
            }
        }
        var burst = PulseBurst()
        let launch = burst.advance(0.02, onset: 0.85, bass: 0.52, phase: nil, seed: 1.2)
        precondition(launch.x == 0 && launch.y > 0.8 && launch.z == 1.2)
        let flight = burst.advance(0.26, onset: 0.85, bass: 0.52, phase: nil, seed: 4)
        precondition(flight.x > 0.4 && flight.x < 0.6 && flight.z == launch.z && flight.w == launch.w)
        let rest = burst.advance(0.3, onset: 0.85, bass: 0.52, phase: nil, seed: 4)
        precondition(rest.y == 0, "A held onset must not repeatedly launch a ray")
        _ = burst.advance(0.03, onset: 0, bass: 0.52, phase: 0.91, seed: 4)
        let nextBeat = burst.advance(0.03, onset: 0, bass: 0.52, phase: 0.05, seed: 5)
        precondition(nextBeat.x == 0 && nextBeat.y > 0.35 && nextBeat.w == -launch.w)
        let rate = 44_100.0
        let fftSize = PulseBandAnalyzer.size
        func tone(_ frequency: Double, _ amplitude: Double) -> [Float] {
            (0..<fftSize).map { Float(amplitude * sin(2 * .pi * frequency * Double($0) / rate)) }
        }
        func analyze(_ samples: [Float]) -> PulseAudioFrame {
            let analyzer = PulseBandAnalyzer(sampleRate: rate)
            return samples.withUnsafeBufferPointer { analyzer.measure(left: $0) }
        }
        let silence = analyze(tone(0, 0))
        precondition(silence.bass == 0 && silence.treble == 0 && silence.loudness == 0 && silence.onset == 0)
        let sub = analyze(tone(32, 0.25))
        let bass = analyze(tone(125, 0.25))
        let mids = analyze(tone(1000, 0.25))
        let treble = analyze(tone(6000, 0.25))
        precondition(sub.subBass > bass.subBass + 0.5)
        precondition(bass.bass > sub.bass + 0.5)
        precondition(mids.midrange > bass.midrange + 0.5 && mids.vocal == 0)
        precondition(treble.treble > mids.treble + 0.5 && treble.centroid > mids.centroid + 0.20)
        let quiet = analyze(tone(125, 0.002))
        precondition(quiet.loudness > 0.15 && quiet.loudness < bass.loudness && quiet.bass > 0.4)
        precondition(analyze([Float](repeating: .nan, count: fftSize)).loudness == 0)
        var rng: UInt32 = 619
        let noise: [Float] = (0..<fftSize).map { _ in
            rng = rng &* 1_664_525 &+ 1_013_904_223
            return Float(rng >> 8) / 8_388_608 - 1
        }
        precondition(analyze(noise).flatness > treble.flatness + 0.25)
        let transient = PulseBandAnalyzer(sampleRate: rate)
        let steady = tone(125, 0.015)
        for _ in 0..<18 {
            let frame = steady.withUnsafeBufferPointer { transient.measure(left: $0) }
            precondition(frame.onset < 0.01)
        }
        let hit = noise.withUnsafeBufferPointer { transient.measure(left: $0) }
        precondition(hit.onset > 0.75 && hit.flux > 0.75 && hit.dynamics > 0.05)
        for tempo in [80.0, 136.0] {
            let analyzer = PulseBandAnalyzer(sampleRate: rate)
            let period = 60 / tempo
            let count = Int(4.2 * rate)
            let clicks: [Float] = (0..<count).map { i in
                let time = Double(i) / rate - 0.14
                let age = time.truncatingRemainder(dividingBy: period)
                guard time >= 0, (0..<0.022).contains(age) else { return 0 }
                return noise[i % fftSize] * Float(0.7 * exp(-age * 80))
            }
            let frames = clicks.withUnsafeBufferPointer { buffer in
                stride(from: 0, through: count - fftSize, by: analyzer.hop).map { offset in
                    analyzer.measure(left: UnsafeBufferPointer(start: buffer.baseAddress! + offset, count: fftSize))
                }
            }
            let clock = PulseClock.estimate(frames, start: Double(fftSize) / (2 * rate),
                                            step: Double(analyzer.hop) / rate, hint: 0)
            precondition(clock != nil, "Periodic transients must produce a clock")
            precondition(abs(Double(clock!.bpm) - tempo) <= 3,
                         "Expected tempo \(tempo), got \(clock!.bpm)")
            let accurate = clock!.phase(at: 0.14 + period * 3)
            precondition(min(accurate, 1 - accurate) < 0.13)
        }
        var sparse = [PulseAudioFrame](repeating: PulseAudioFrame(), count: 181)
        for i in [8, 24, 93] { sparse[i].onset = 1 }
        precondition(PulseClock.estimate(sparse, start: 0, step: 0.023, hint: 120) == nil,
                     "A tempo hint must not create a beat grid without enough evidence")
        let blend = PulseAudioFrame.blend([(bass, 0.5), (treble, 0.5)])
        precondition(abs(blend.bass - (bass.bass + treble.bass) / 2) < 0.0001)
        precondition(PulseAudioFrame.blend([(bass, 0), (treble, 1)]).bass == treble.bass)
        var tail = bass
        var head = treble
        tail.bpm = 120; head.bpm = 120
        tail.beatPhase = 0.98; head.beatPhase = 0.02
        tail.beatConfidence = 1; head.beatConfidence = 1
        let beatBlend = PulseAudioFrame.blend([(tail, 1), (head, 1)])
        precondition(min(beatBlend.beatPhase, 1 - beatBlend.beatPhase) < 0.01)
        for vibe in Mode.allCases {
            precondition(vibe.dynamics.x > 0 && vibe.dynamics.x <= 1.5)
            precondition(!vibe.title.isEmpty)
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-test-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100 * 8)!
        buffer.frameLength = buffer.frameCapacity
        for index in 0..<Int(buffer.frameLength) {
            let frequency = index < 44100 * 4 ? 70.0 : 6000.0
            let value = Float(0.25 * sin(2 * .pi * frequency * Double(index) / rate))
            buffer.floatChannelData![0][index] = value
            buffer.floatChannelData![1][index] = -value // Anti-phase stereo must not cancel the visual signal.
        }
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let sampler = PulseAudioSampler()
        func sample(_ sources: [PulseAudioSource]) -> PulseAudioFrame {
            var result: PulseAudioFrame?
            sampler.sample(sources) { result = $0 }
            let deadline = Date().addingTimeInterval(10)
            while result == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            precondition(result != nil, "Audio decoding timed out")
            return result!
        }
        func source(_ time: Double, weight: Float = 1) -> PulseAudioSource {
            PulseAudioSource(url: url, time: time, weight: weight, bpm: 136)
        }
        func sample(at time: Double) -> PulseAudioFrame { sample([source(time)]) }
        let decodedBass = sample(at: 1)
        let decodedTreble = sample(at: 6)
        precondition(decodedBass.bass > decodedTreble.bass + 0.2)
        precondition(decodedTreble.treble > decodedBass.treble + 0.2)
        precondition(decodedBass.bpm == 136 && decodedBass.beatConfidence == 0)
        precondition(decodedBass.loudness > 0.5 && decodedBass.stereoWidth > 0.95)
        precondition(abs(sample(at: 1).bass - decodedBass.bass) < 0.01, "Seeking should recover the original spectrum")
        precondition(sample(at: 7.999).treble > 0.8)
        let loop = sample([source(7.5, weight: 3), source(0.5)])
        precondition(abs(loop.bass - 0.25 * decodedBass.bass) < 0.02 &&
                     abs(loop.treble - 0.75 * decodedTreble.treble) < 0.02,
                     "Two positions in the same file must follow the crossfade gains")
        sampler.suspend()
        precondition(sample(at: 1).bass > 0.8, "Sampling must reopen after being hidden")
        print("Pulse: layout, bands, dynamics, transients, tempo and phase, stereo crossfade, seek and reopen passed")
    }
}
