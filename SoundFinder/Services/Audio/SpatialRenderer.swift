import Accelerate
import AVFoundation
import Foundation

/// Renders a sound's mixdown and its binaural version (Apple's HRTF, for headphones) to stereo files, and checks
/// what a stereo result does when summed to mono.
nonisolated enum SpatialRenderer {
    /// What a mixdown sounds like as numbers.
    struct Check: Equatable, Sendable {
        /// Integrated loudness, LUFS.
        var loudness: Double?
        /// Highest sample, dBFS (over 0: it clips).
        var peak: Double
        /// −1 (opposite) … 0 (unrelated) … 1 (the same on both sides).
        var correlation: Double
        /// How much quieter the mono sum is than the stereo: 0 dB the same, −3 dB unrelated sides, very low when the
        /// sides cancel each other out.
        var monoLoss: Double
    }

    static func editURL(source: URL, recipe: EditRecipe) -> URL {
        ProcessedFiles.downmixDestination(source: source, variant: "|edit|" + recipe.json, suffix: "edited")
    }

    /// Renders an edit, a chunk at a time (any length): the part between start and end, normalised, with the gain
    /// and the fades. Keeps the file's channels and sample rate; 32-bit float WAV.
    @concurrent
    static func renderEdit(source: URL, recipe: EditRecipe) async throws -> URL {
        let destination = editURL(source: source, recipe: recipe)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        guard let input = try? AVAudioFile(forReading: source), input.length > 0 else { throw AudioProcessorError.unreadable }
        let format = input.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        let total = Int(input.length)
        let first = min(max(Int((recipe.start ?? 0) * rate), 0), total - 1)
        let last = min(max(Int((recipe.end ?? Double(total) / rate) * rate), first + 1), total)
        let length = last - first
        let chunk = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk)) else { throw AudioProcessorError.unreadable }

        // the peak first, for normalising
        var gain = Float(pow(10, recipe.gainDB / 20))
        if recipe.normalize {
            var peak: Float = 0
            input.framePosition = AVAudioFramePosition(first)
            var left = length
            while left > 0 {
                try input.read(into: buffer, frameCount: AVAudioFrameCount(min(chunk, left)))
                let frames = Int(buffer.frameLength)
                guard frames > 0, let data = buffer.floatChannelData else { break }
                for channel in 0..<channels { peak = max(peak, vDSP.maximumMagnitude(UnsafeBufferPointer(start: data[channel], count: frames))) }
                left -= frames
            }
            if peak > 1e-6 { gain *= AudioProcessor.normalizeTarget / peak }
        }

        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: partial)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
        ]
        let fadeIn = Int(recipe.fadeIn * rate), fadeOut = Int(recipe.fadeOut * rate)
        do {
            let output = try AVAudioFile(forWriting: partial, settings: settings)
            input.framePosition = AVAudioFramePosition(first)
            var done = 0
            while done < length {
                if Task.isCancelled { throw CancellationError() }
                try input.read(into: buffer, frameCount: AVAudioFrameCount(min(chunk, length - done)))
                let frames = Int(buffer.frameLength)
                guard frames > 0, let data = buffer.floatChannelData else { break }
                for index in 0..<frames {
                    let at = done + index
                    var level = gain
                    if fadeIn > 0, at < fadeIn { level *= Float(at) / Float(fadeIn) }
                    if fadeOut > 0, at >= length - fadeOut { level *= Float(length - at) / Float(fadeOut) }
                    for channel in 0..<channels { data[channel][index] *= level }
                }
                try output.write(from: buffer)
                done += frames
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
        return destination
    }

    static func mixdownURL(source: URL, mixdown: Mixdown) -> URL {
        ProcessedFiles.downmixDestination(source: source, variant: "|" + mixdown.json, suffix: mixdown.target == .mono ? "mono mixdown" : "mixdown")
    }

    static func binauralURL(source: URL, layout: BinauralLayout) -> URL {
        let variant = "|binaural|" + layout.azimuths.map { String(format: "%.0f", $0) }.joined(separator: ",") + (layout.includeLFE ? "+lfe" : "")
        return ProcessedFiles.downmixDestination(source: source, variant: variant, suffix: "binaural")
    }

    @concurrent
    static func renderMixdown(source: URL, mixdown: Mixdown) async throws -> URL {
        let destination = mixdownURL(source: source, mixdown: mixdown)
        if !FileManager.default.fileExists(atPath: destination.path) {
            try AudioProcessor.downmixToStereo(source: source, destination: destination, weights: mixdown.weights())
        }
        return destination
    }

    /// Each channel is a virtual speaker at its angle around the listener, rendered with Apple's HRTF to two
    /// channels for headphones. Rendered offline, a chunk at a time.
    @concurrent
    static func renderBinaural(source: URL, layout: BinauralLayout) async throws -> URL {
        let destination = binauralURL(source: source, layout: layout)
        if FileManager.default.fileExists(atPath: destination.path) { return destination }
        guard let input = try? AVAudioFile(forReading: source), input.length > 0 else { throw AudioProcessorError.unreadable }
        let format = input.processingFormat
        let count = Int(format.channelCount)
        let rate = format.sampleRate
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let stereo = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2) else { throw AudioProcessorError.unreadable }

        let engine = AVAudioEngine()
        let environment = AVAudioEnvironmentNode()
        engine.attach(environment)
        environment.listenerPosition = AVAudio3DPoint(x: 0, y: 0, z: 0)
        environment.distanceAttenuationParameters.referenceDistance = 1
        environment.distanceAttenuationParameters.distanceAttenuationModel = .inverse
        environment.renderingAlgorithm = .HRTFHQ
        engine.connect(environment, to: engine.mainMixerNode, format: stereo)
        let chunk: AVAudioFrameCount = 8_192
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: chunk)

        var players: [(channel: Int, node: AVAudioPlayerNode)] = []
        for channel in 0..<count {
            let isLFE = Mixdown.label(channel, of: count) == "LFE"
            if isLFE && !layout.includeLFE { continue }
            let node = AVAudioPlayerNode()
            engine.attach(node)
            engine.connect(node, to: environment, format: mono)
            let angle = (channel < layout.azimuths.count ? layout.azimuths[channel] : 0) * .pi / 180
            node.position = AVAudio3DPoint(x: Float(sin(angle)), y: 0, z: Float(-cos(angle)))
            node.renderingAlgorithm = .HRTFHQ
            players.append((channel, node))
        }
        // A sound with its channels spread out is about as loud as one at the centre: no extra trim for mono or stereo.
        try engine.start()
        for player in players { player.node.play() }

        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: partial)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            let output = try AVAudioFile(forWriting: partial, settings: settings)
            guard let read = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                  let rendered = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: chunk) else {
                throw AudioProcessorError.unreadable
            }
            while input.framePosition < input.length {
                if Task.isCancelled { throw CancellationError() }
                try input.read(into: read, frameCount: chunk)
                let frames = read.frameLength
                guard frames > 0, let data = read.floatChannelData else { break }
                for player in players {
                    guard let buffer = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: frames) else { continue }
                    buffer.frameLength = frames
                    buffer.floatChannelData![0].update(from: data[player.channel], count: Int(frames))
                    player.node.scheduleBuffer(buffer, completionHandler: nil)
                }
                let status = try engine.renderOffline(frames, to: rendered)
                guard status == .success else { break }
                try output.write(from: rendered)
            }
        } catch {
            engine.stop()
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        engine.stop()
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
        return destination
    }

    /// Loudness, peak, how alike the two sides are and what a mono sum loses, of a stereo (or mono) file.
    @concurrent
    static func check(_ url: URL) async -> Check? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 65_536) else { return nil }
        let channels = Int(file.processingFormat.channelCount)
        var peak: Float = 0, sumLL = 0.0, sumRR = 0.0, sumLR = 0.0
        while file.framePosition < file.length {
            guard (try? file.read(into: buffer)) != nil, buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            let frames = Int(buffer.frameLength)
            let left = UnsafeBufferPointer(start: data[0], count: frames)
            let right = UnsafeBufferPointer(start: data[min(1, channels - 1)], count: frames)
            peak = max(peak, vDSP.maximumMagnitude(left), vDSP.maximumMagnitude(right))
            sumLL += Double(vDSP.sumOfSquares(left))
            sumRR += Double(vDSP.sumOfSquares(right))
            sumLR += Double(vDSP.dot(left, right))
        }
        let correlation = sumLL > 0 && sumRR > 0 ? sumLR / sqrt(sumLL * sumRR) : 1
        let stereoPower = (sumLL + sumRR) / 2
        let monoPower = (sumLL + sumRR + 2 * sumLR) / 4
        let monoLoss = stereoPower > 0 ? 10 * log10(max(monoPower, 1e-20) / stereoPower) : 0
        let loudness = LoudnessAnalyzer.measure(url: url)?.integrated
        return Check(loudness: loudness, peak: peak > 0 ? 20 * log10(Double(peak)) : -120, correlation: correlation, monoLoss: monoLoss)
    }
}
