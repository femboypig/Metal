import AVFoundation

package enum Decode {
    package struct AudioWindow {
        package let samples: [Float]
        package let stereoSideEnergy: Float?
    }

    package static func window(_ file: AVAudioFile, start: Double,
                       sampleRate: Double = IntelligenceAudio.sampleRate,
                       sampleCount: Int = IntelligenceAudio.sampleCount) throws -> AudioWindow {
        let rate = file.processingFormat.sampleRate
        let channelCount = Int(file.processingFormat.channelCount)
        guard (1...32).contains(channelCount), !file.processingFormat.isInterleaved,
              start.isFinite, start >= 0, rate.isFinite, rate > 0, sampleRate.isFinite, sampleRate > 0,
              sampleCount > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let offset = (start * rate).rounded(.down)
        file.framePosition = offset < Double(file.length) ? AVAudioFramePosition(offset) : file.length
        let frameCount = min(file.length - file.framePosition, Int64(ceil(rate * Double(sampleCount) / sampleRate)))
        let chunk = channelCount <= 2 ? frameCount : min(frameCount, Int64(384_000 / channelCount))
        guard frameCount > 0,
              let source = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk)),
              let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(frameCount)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard let channels = source.floatChannelData, let destination = input.floatChannelData?[0] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var framesRead = 0
        var sidePower = 0.0
        var stereoPower = 0.0
        func sanitized(_ sample: Float) -> Float { sample.isFinite ? min(8, max(-8, sample)) : 0 }
        while framesRead < Int(frameCount) {
            let count = min(Int(chunk), Int(frameCount) - framesRead)
            source.frameLength = 0
            try file.read(into: source, frameCount: AVAudioFrameCount(count))
            let length = Int(source.frameLength)
            for frame in 0..<length {
                var sum: Float = 0
                for channel in 0..<channelCount {
                    sum += sanitized(channels[channel][frame])
                }
                if channelCount == 2 {
                    let left = Double(sanitized(channels[0][frame]))
                    let right = Double(sanitized(channels[1][frame]))
                    sidePower += (left - right) * (left - right)
                    stereoPower += 2 * (left * left + right * right)
                }
                destination[framesRead + frame] = sum / Float(channelCount)
            }
            framesRead += length
            if length < count { break }
        }
        guard framesRead > 0 else { throw CocoaError(.fileReadCorruptFile) }
        input.frameLength = AVAudioFrameCount(framesRead)
        let stereoSideEnergy = stereoPower > 1e-9 ? Float(sidePower / stereoPower) : nil
        if let stereoSideEnergy, stereoSideEnergy > 0.99 {
            // A near anti-phase mix can vanish during downmix. Preserve
            // the original signal from one channel in this rare case.
            for frame in 0..<Int(input.frameLength) {
                destination[frame] = sanitized(channels[0][frame])
            }
        }
        if rate == sampleRate {
            let count = min(Int(input.frameLength), sampleCount)
            return AudioWindow(samples: Array(UnsafeBufferPointer(start: destination, count: count)),
                stereoSideEnergy: stereoSideEnergy)
        }
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let converter = AVAudioConverter(from: mono, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var read = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            state.pointee = read ? .endOfStream : .haveData
            if read { return nil }
            read = true
            return input
        }
        if let error { throw error }
        guard status != .error, let samples = output.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        return AudioWindow(samples: Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength))),
            stereoSideEnergy: stereoSideEnergy)
    }

    var mertComputeLabel: String {
        prefersCPU || diagnostics.mertUsesCPUFallback ? "cpuOnly" : "cpuAndNeuralEngine"
    }
}
