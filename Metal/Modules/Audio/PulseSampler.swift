import AVFoundation

package struct PulseAudioSource {
    package init(
        url: URL, time: TimeInterval, weight: Float, bpm: Float,
        beatPhase: Float? = nil, beatConfidence: Float = 0, vocal: Float = 0, structure: Float = 0
    ) {
        self.url = url
        self.time = time
        self.weight = weight
        self.bpm = bpm
        self.beatPhase = beatPhase
        self.beatConfidence = beatConfidence
        self.vocal = vocal
        self.structure = structure
    }

    package let url: URL
    package let time: TimeInterval
    package let weight: Float
    package let bpm: Float
    let beatPhase: Float?
    let beatConfidence: Float
    let vocal: Float
    let structure: Float
}

package final class PulseAudioSampler {
    package init() {}

    private struct Window {
        let start: Double
        let end: Double
        let step: Double
        let center: Double
        let frames: [PulseAudioFrame]
        let clock: PulseClock?

        func covers(_ time: Double) -> Bool { time >= start && time < end }

        func frame(at time: Double) -> PulseAudioFrame {
            guard !frames.isEmpty else { return PulseAudioFrame() }
            let position = min(Double(frames.count - 1), max(0, (time - center) / step))
            let index = Int(position)
            let fraction = Float(position - Double(index))
            var frame = PulseAudioFrame.blend([(frames[index], 1 - fraction),
                                               (frames[min(index + 1, frames.count - 1)], fraction)])
            // Give short onsets a decay tail so a 15–30 Hz UI poll can still see them.
            for history in 0...min(4, index) {
                let peak = frames[index - history].onset * exp(-Float(step) * Float(history) * 17)
                frame.onset = max(frame.onset, peak)
            }
            return frame
        }
    }

    private let queue = DispatchQueue(label: "metal.pulse-audio", qos: .utility)
    private var windows: [URL: [Window]] = [:]
    private var files: [URL: AVAudioFile] = [:]

    package func suspend() {
        queue.async { [weak self] in
            self?.windows.removeAll()
            self?.files.removeAll()
        }
    }

    package func sample(_ sources: [PulseAudioSource], completion: @escaping (PulseAudioFrame) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let active = Set(sources.map(\.url))
            windows = windows.filter { active.contains($0.key) }
            files = files.filter { active.contains($0.key) }
            let frames = sources.compactMap { source -> (PulseAudioFrame, Float)? in
                guard source.time.isFinite, source.time >= 0 else { return nil }
                let cached = self.windows[source.url] ?? []
                let window: Window
                if let index = cached.firstIndex(where: { $0.covers(source.time) }) {
                    window = cached[index]
                    if index != 0 { self.windows[source.url] = [window] + Array(cached.prefix(index)) }
                } else {
                    window = self.read(source)
                    // During a loop transition, two players can read different offsets of the same file.
                    self.windows[source.url] = [window] + Array(cached.prefix(1))
                }
                var frame = window.frame(at: source.time)
                if let phase = source.beatPhase, source.beatConfidence >= (window.clock?.confidence ?? 0) {
                    frame.bpm = source.bpm
                    frame.beatPhase = phase
                    frame.beatConfidence = source.beatConfidence
                } else if let clock = window.clock {
                    frame.bpm = clock.bpm
                    frame.beatPhase = clock.phase(at: source.time)
                    frame.beatConfidence = clock.confidence
                } else if (50...200).contains(source.bpm) {
                    frame.bpm = source.bpm
                }
                frame.vocal = source.vocal
                frame.structure = source.structure
                return (frame, source.weight)
            }
            let result = PulseAudioFrame.blend(frames)
            DispatchQueue.main.async { completion(result) }
        }
    }

    private func read(_ source: PulseAudioSource) -> Window {
        let failure = Window(start: max(0, source.time - 0.5), end: source.time + 4.2,
                             step: 0, center: source.time, frames: [], clock: nil)
        do {
            let file: AVAudioFile
            if let existing = files[source.url] {
                file = existing
            } else {
                file = try AVAudioFile(forReading: source.url, commonFormat: .pcmFormatFloat32, interleaved: false)
                files[source.url] = file
            }
            let rate = file.processingFormat.sampleRate
            guard rate > 0, file.length > 0 else { return failure }

            let channels = Int64(max(1, file.processingFormat.channelCount))
            let capacity = min(Int64(rate * 4.2), (12 * 1_024 * 1_024) / (channels * 4))
            let span = Double(capacity) / rate
            let block = min(2, span * 0.48)
            guard block > 0 else { return failure }
            let start = max(0, floor(source.time / block) * block - min(0.1, block * 0.1))
            let position = AVAudioFramePosition(min(Double(file.length - 1), start * rate))
            let length = min(capacity, file.length - position)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                              frameCapacity: AVAudioFrameCount(length)) else { return failure }
            file.framePosition = position
            try file.read(into: buffer)
            let end = position + Int64(buffer.frameLength) >= file.length
                ? Double.infinity : Double(position + Int64(buffer.frameLength)) / rate
            let measured = measure(Self.downsample(buffer), start: Double(position) / rate,
                                   end: end, hint: source.bpm)
            return measured ?? failure
        } catch { return failure }
    }

    private static func downsample(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer {
        let rate = input.format.sampleRate
        guard rate > 48_000, let format = AVAudioFormat(commonFormat: .pcmFormatFloat32,
              sampleRate: 48_000, channels: input.format.channelCount, interleaved: false),
              let converter = AVAudioConverter(from: input.format, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format,
                      frameCapacity: AVAudioFrameCount(ceil(Double(input.frameLength) * 48_000 / rate))) else { return input }
        var sent = false
        let status = converter.convert(to: output, error: nil) { _, flag in
            if sent {
                flag.pointee = .endOfStream
                return nil
            }
            sent = true
            flag.pointee = .haveData
            return input
        }
        return status != .error && output.frameLength > 0 ? output : input
    }

    private func measure(_ buffer: AVAudioPCMBuffer, start: Double, end: Double, hint: Float) -> Window? {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return nil }
        let count = Int(buffer.frameLength)
        let rate = buffer.format.sampleRate
        let stereo = buffer.format.channelCount == 2
        let analyzer = PulseBandAnalyzer(sampleRate: rate)
        let size = PulseBandAnalyzer.size
        let step = Double(analyzer.hop) / rate
        let center = start + Double(size) / (2 * rate)
        var frames: [PulseAudioFrame] = []
        frames.reserveCapacity(max(1, count / analyzer.hop))
        if count < size {
            func padded(_ channel: Int) -> [Float] {
                Array(UnsafeBufferPointer(start: channels[channel], count: count))
                    + [Float](repeating: 0, count: size - count)
            }
            let left = padded(0)
            let right = stereo ? padded(1) : []
            left.withUnsafeBufferPointer { left in
                right.withUnsafeBufferPointer { right in
                    frames.append(analyzer.measure(left: left, right: stereo ? right : nil))
                }
            }
        } else {
            for offset in stride(from: 0, through: count - size, by: analyzer.hop) {
                let left = UnsafeBufferPointer(start: channels[0] + offset, count: size)
                let right = stereo ? UnsafeBufferPointer(start: channels[1] + offset, count: size) : nil
                frames.append(analyzer.measure(left: left, right: right))
            }
        }
        let clock = PulseClock.estimate(frames, start: center, step: step, hint: hint)
        return Window(start: start, end: end, step: step,
                      center: center, frames: frames, clock: clock)
    }
}
