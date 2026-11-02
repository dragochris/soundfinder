import Accelerate
import AVFoundation
import Foundation

/// One value per pixel column: the lowest and highest sample in that stretch of audio.
/// A column with no audio behind it (outside the file) has NaN in both arrays.
nonisolated struct PeakColumns: Sendable {
    var minimums: [Float]
    var maximums: [Float]

    var count: Int { minimums.count }
}

/// Peaks of a stretch of a file, for every channel, at a fixed resolution: enough to draw the
/// waveform at any zoom where a pixel is not finer than one bucket. For deeper zoom a second,
/// finer `WaveformData` covering just the visible part is loaded (`WaveformLoader.load(range:)`).
nonisolated struct WaveformData: Sendable {
    let sampleRate: Double
    /// Frames in the whole file (not just the covered part).
    let totalFrames: Int
    let channelCount: Int
    /// The frames the buckets cover: `firstFrame ..< firstFrame + coveredFrames`.
    let firstFrame: Int
    let coveredFrames: Int
    /// `[channel][bucket]`
    let minimums: [[Float]]
    let maximums: [[Float]]
    /// Largest absolute sample value in the covered part.
    let peak: Float

    var duration: Double { sampleRate > 0 ? Double(totalFrames) / sampleRate : 0 }
    var bucketCount: Int { minimums.first?.count ?? 0 }
    var framesPerBucket: Double { bucketCount > 0 ? Double(coveredFrames) / Double(bucketCount) : 1 }
    var coveredRange: ClosedRange<Double> {
        let start = Double(firstFrame) / sampleRate
        return start...(start + Double(coveredFrames) / sampleRate)
    }

    /// Peaks for the seconds `start ..< end` split into `count` columns. `channel` nil combines
    /// all channels (lowest of the lows, highest of the highs).
    func columns(start: Double, end: Double, count: Int, channel: Int?) -> PeakColumns {
        var lows = [Float](repeating: .nan, count: max(count, 0))
        var highs = lows
        guard count > 0, end > start, bucketCount > 0, sampleRate > 0 else {
            return PeakColumns(minimums: lows, maximums: highs)
        }
        let perBucket = framesPerBucket
        let firstFrameValue = Double(firstFrame)
        let startFrame = start * sampleRate
        let span = (end - start) * sampleRate
        let channels = channel.map { [min(max($0, 0), channelCount - 1)] } ?? Array(0..<channelCount)

        for column in 0..<count {
            let from = startFrame + span * Double(column) / Double(count)
            let to = startFrame + span * Double(column + 1) / Double(count)
            var first = Int(((from - firstFrameValue) / perBucket).rounded(.down))
            var last = Int(((to - firstFrameValue) / perBucket).rounded(.up))
            guard last > 0, first < bucketCount else { continue }
            first = max(first, 0)
            last = min(max(last, first + 1), bucketCount)

            var low = Float.greatestFiniteMagnitude
            var high = -Float.greatestFiniteMagnitude
            for channelIndex in channels {
                minimums[channelIndex].withUnsafeBufferPointer { lowPointer in
                    maximums[channelIndex].withUnsafeBufferPointer { highPointer in
                        for index in first..<last {
                            low = min(low, lowPointer[index])
                            high = max(high, highPointer[index])
                        }
                    }
                }
            }
            lows[column] = low
            highs[column] = high
        }
        return PeakColumns(minimums: lows, maximums: highs)
    }

    /// True when this data is fine enough that each of `pixels` columns over `seconds` gets at
    /// least one bucket of its own, and it covers the whole stretch.
    func serves(start: Double, end: Double, pixels: Int) -> Bool {
        guard pixels > 0, end > start else { return true }
        let covered = coveredRange
        guard start >= covered.lowerBound - 1e-6, end <= covered.upperBound + 1e-6 else { return false }
        let framesPerPixel = (end - start) * sampleRate / Double(pixels)
        return framesPerBucket <= framesPerPixel + 1e-9
    }
}

nonisolated enum WaveformLoader {
    /// Buckets for a whole-file overview. A file shorter than this is shown at one bucket per frame.
    static let overviewBuckets = 120_000

    /// Reads the file off the main actor and reduces it to per-channel peaks. `range` (seconds)
    /// limits the part covered, for zoomed views. Nil when the file cannot be read or the task was cancelled.
    @concurrent
    static func load(url: URL, buckets: Int = overviewBuckets, range: ClosedRange<Double>? = nil) async -> WaveformData? {
        read(url: url, buckets: buckets, range: range)
    }

    static func read(url: URL, buckets: Int = overviewBuckets, range: ClosedRange<Double>? = nil) -> WaveformData? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0 else { return nil }
        let channelCount = Int(format.channelCount)
        let totalFrames = Int(file.length)

        var firstFrame = 0
        var coveredFrames = totalFrames
        if let range {
            firstFrame = min(max(Int(range.lowerBound * sampleRate), 0), totalFrames - 1)
            let endFrame = min(max(Int((range.upperBound * sampleRate).rounded(.up)), firstFrame + 1), totalFrames)
            coveredFrames = endFrame - firstFrame
            file.framePosition = AVAudioFramePosition(firstFrame)
        }
        let count = max(1, min(buckets, coveredFrames))
        let framesPerBucket = Double(coveredFrames) / Double(count)
        /// First frame (relative to the covered part) of bucket `index`; the last bucket ends at the end.
        func edge(_ index: Int) -> Int { index >= count ? coveredFrames : Int((Double(index) * framesPerBucket).rounded(.down)) }

        var minimums = [[Float]](repeating: [Float](repeating: .greatestFiniteMagnitude, count: count), count: channelCount)
        var maximums = [[Float]](repeating: [Float](repeating: -.greatestFiniteMagnitude, count: count), count: channelCount)

        let chunk: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              coveredFrames > 0 else { return nil }

        var position = 0   // relative to the covered part
        while position < coveredFrames {
            if Task.isCancelled { return nil }
            do { try file.read(into: buffer, frameCount: min(chunk, AVAudioFrameCount(coveredFrames - position))) } catch { break }
            let frames = min(Int(buffer.frameLength), coveredFrames - position)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            let chunkEnd = position + frames

            for channel in 0..<channelCount {
                let samples = data[channel]
                var cursor = position
                while cursor < chunkEnd {
                    let bucket = min(count - 1, Int(Double(cursor) / framesPerBucket))
                    let end = max(min(edge(bucket + 1), chunkEnd), cursor + 1)
                    var low: Float = 0, high: Float = 0
                    let length = vDSP_Length(end - cursor)
                    vDSP_minv(samples + (cursor - position), 1, &low, length)
                    vDSP_maxv(samples + (cursor - position), 1, &high, length)
                    if low < minimums[channel][bucket] { minimums[channel][bucket] = low }
                    if high > maximums[channel][bucket] { maximums[channel][bucket] = high }
                    cursor = end
                }
            }
            position = chunkEnd
        }

        // Buckets that received no frames (truncated file) become silence.
        var peak: Float = 0
        for channel in 0..<channelCount {
            for index in 0..<count {
                if minimums[channel][index] > maximums[channel][index] {
                    minimums[channel][index] = 0
                    maximums[channel][index] = 0
                }
                peak = max(peak, -minimums[channel][index], maximums[channel][index])
            }
        }
        return WaveformData(
            sampleRate: sampleRate, totalFrames: totalFrames, channelCount: channelCount,
            firstFrame: firstFrame, coveredFrames: coveredFrames,
            minimums: minimums, maximums: maximums, peak: peak)
    }
}
