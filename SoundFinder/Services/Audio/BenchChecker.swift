import Accelerate
import AVFoundation
import Foundation

/// The bench's look at a recording, one read through the file a chunk at a time (any length): its peak, samples at
/// full scale, DC offset, silence at either end, and the takes it holds when they are separated by silence.
nonisolated enum BenchChecker {
    /// Under this a 50 ms window counts as silence.
    static let silenceDB = -55.0
    /// A gap at least this long separates two takes.
    static let gapSeconds = 1.0
    /// Takes shorter than this are left out (a knock on the stand, a breath).
    static let shortestTake = 0.3
    /// Kept around each take so its start and end are not cut.
    static let margin = 0.1

    static func check(url: URL) -> BenchCheck? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        guard rate > 0, channels > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return nil }
        let window = max(Int(rate * 0.05), 1)
        var levels: [Double] = []           // dBFS of each 50 ms window (loudest channel)
        var peak: Float = 0, clipped = 0, sum = 0.0, count = 0
        var carry = [[Float]](repeating: [], count: channels)

        func closeWindows(final: Bool) {
            while carry[0].count >= window || (final && !carry[0].isEmpty) {
                let take = min(window, carry[0].count)
                var loudest: Float = 0
                for channel in 0..<channels {
                    let part = Array(carry[channel].prefix(take))
                    loudest = max(loudest, vDSP.rootMeanSquare(part))
                    carry[channel].removeFirst(take)
                }
                levels.append(loudest > 0 ? 20 * log10(Double(loudest)) : -200)
            }
        }

        while file.framePosition < file.length {
            if Task.isCancelled { return nil }
            do { try file.read(into: buffer, frameCount: 65_536) } catch { break }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            for channel in 0..<channels {
                let samples = UnsafeBufferPointer(start: data[channel], count: frames)
                peak = max(peak, vDSP.maximumMagnitude(samples))
                sum += Double(vDSP.sum(samples))
                clipped += samples.reduce(0) { $0 + (abs($1) >= 0.999 ? 1 : 0) }
                carry[channel].append(contentsOf: samples)
            }
            count += frames * channels
            closeWindows(final: false)
        }
        closeWindows(final: true)
        let duration = Double(file.length) / rate
        let step = Double(window) / rate
        let loud = levels.indices.filter { levels[$0] > silenceDB }
        let leading = loud.first.map { Double($0) * step } ?? duration
        let trailing = loud.last.map { duration - Double($0 + 1) * step } ?? 0

        return BenchCheck(
            peak: peak > 0 ? 20 * log10(Double(peak)) : -200, clippedSamples: clipped,
            dcOffset: count > 0 ? sum / Double(count) : 0, leadingSilence: max(leading, 0), trailingSilence: max(trailing, 0),
            duration: duration, takes: takes(levels: levels, step: step, duration: duration))
    }

    /// The loud stretches separated by at least `gapSeconds` of silence, with a margin, short ones left out. One
    /// stretch (or none) gives no takes: the sound is one piece.
    static func takes(levels: [Double], step: Double, duration: Double) -> [ClosedRange<Double>] {
        var stretches: [ClosedRange<Double>] = []
        var start: Int?, lastLoud = -1
        let gapWindows = Int((gapSeconds / step).rounded(.up))
        for (index, level) in levels.enumerated() {
            if level > silenceDB {
                if start == nil { start = index }
                lastLoud = index
            } else if let begun = start, index - lastLoud >= gapWindows {
                stretches.append(Double(begun) * step...Double(lastLoud + 1) * step)
                start = nil
            }
        }
        if let begun = start { stretches.append(Double(begun) * step...Double(lastLoud + 1) * step) }
        let kept = stretches.filter { $0.upperBound - $0.lowerBound >= shortestTake }
            .map { max($0.lowerBound - margin, 0)...min($0.upperBound + margin, duration) }
        return kept.count > 1 ? kept : []
    }
}
