import Accelerate
import AVFoundation
import Foundation

/// The background analysis of a file, all from one read: the Find Similar feature vector (first minute),
/// loudness and level of the whole file, and the overview peaks kept in the preview cache.
nonisolated enum SoundAnalyzer {

    struct Result: Sendable {
        let item: SoundRepository.PendingAnalysis
        /// Nil when the file could not be read.
        let vector: [Float]?
        let levels: SoundLevels?
        let preview: PreviewPeaks?
    }

    /// A few files at a time, off the main actor, as many and at the priority the power setting allows (more when
    /// the user asked for it than when it runs by itself in the background).
    static func analyze(_ items: [SoundRepository.PendingAnalysis], requested: Bool = false) async -> [Result] {
        let workers = PowerPolicy.workers(requested: requested)
        return await Task.detached(priority: PowerPolicy.priority(requested: requested)) {
            await analyze(items, workers: workers)
        }.value
    }

    private static func analyze(_ items: [SoundRepository.PendingAnalysis], workers: Int) async -> [Result] {
        var results = [Result?](repeating: nil, count: items.count)
        await withTaskGroup(of: (Int, Result).self) { group in
            var launched = 0
            func launch() {
                guard launched < items.count else { return }
                let index = launched
                let item = items[index]
                group.addTask {
                    let found = analyze(url: URL(fileURLWithPath: item.path))
                    if let preview = found?.preview { PreviewCache.store(preview, key: item.previewKey) }
                    return (index, Result(item: item, vector: found?.vector, levels: found?.levels, preview: found?.preview))
                }
                launched += 1
            }
            for _ in 0..<min(workers, items.count) { launch() }
            while let (index, result) = await group.next() {
                results[index] = result
                launch()
            }
        }
        return results.compactMap { $0 }
    }

    private static let featureSeconds = 60.0

    /// Reads the file once. Nil when it cannot be read or the task was cancelled.
    static func analyze(url: URL) -> (vector: [Float], levels: SoundLevels, preview: PreviewPeaks)? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        let channels = Int(format.channelCount)
        guard sampleRate > 0, channels > 0 else { return nil }
        let totalFrames = Int(file.length)
        let monoLimit = min(totalFrames, Int(featureSeconds * sampleRate))

        let chunk: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }
        var meter = LoudnessMeter(sampleRate: sampleRate, channels: channels)
        var peaks = PeakAccumulator(totalFrames: totalFrames, channels: channels, buckets: PreviewCache.buckets)
        var mono = [Float]()
        mono.reserveCapacity(monoLimit)
        var position = 0

        while file.framePosition < file.length {
            if Task.isCancelled { return nil }
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            meter.process(data, frames: frames)
            peaks.add(data, frames: frames, at: position)
            if mono.count < monoLimit {
                let take = min(frames, monoLimit - mono.count)
                if channels == 1 {
                    mono.append(contentsOf: UnsafeBufferPointer(start: data[0], count: take))
                } else {
                    var mix = [Float](repeating: 0, count: take)
                    for channel in 0..<channels { vDSP.add(mix, UnsafeBufferPointer(start: data[channel], count: take), result: &mix) }
                    vDSP.multiply(1 / Float(channels), mix, result: &mix)
                    mono.append(contentsOf: mix)
                }
            }
            position += frames
        }
        guard position > 0, !mono.isEmpty else { return nil }

        let duration = Double(totalFrames) / sampleRate
        let vector = AudioFeatures.vector(mono: mono, sampleRate: Float(sampleRate), duration: duration)
        let loudness = meter.result()
        let centroidIndex = AudioFeatures.names.firstIndex(of: "spectral centroid") ?? 9
        let levels = SoundLevels(
            loudness: loudness.integrated, loudnessRange: loudness.range, samplePeak: loudness.samplePeak,
            truePeak: loudness.truePeak, rms: loudness.rms,
            centroid: Double(vector[centroidIndex]) * sampleRate / 2,
            layout: LoudnessAnalyzer.layoutName(format: file.fileFormat))
        return (vector, levels, peaks.result(sampleRate: sampleRate))
    }
}

/// Builds per-channel min/max peaks over a fixed number of buckets, chunk by chunk.
nonisolated struct PeakAccumulator {
    private let totalFrames: Int
    private let count: Int
    private let framesPerBucket: Double
    private var minimums: [[Float]]
    private var maximums: [[Float]]

    init(totalFrames: Int, channels: Int, buckets: Int) {
        self.totalFrames = max(totalFrames, 1)
        count = max(1, min(buckets, self.totalFrames))
        framesPerBucket = Double(self.totalFrames) / Double(count)
        minimums = [[Float]](repeating: [Float](repeating: 0, count: count), count: channels)
        maximums = minimums
    }

    mutating func add(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int, at start: Int) {
        let end = min(start + frames, totalFrames)
        guard end > start else { return }
        for channel in 0..<minimums.count {
            let samples = data[channel]
            var cursor = start
            while cursor < end {
                let bucket = min(count - 1, Int(Double(cursor) / framesPerBucket))
                let bucketEnd = bucket == count - 1 ? totalFrames : Int((Double(bucket + 1) * framesPerBucket).rounded(.down))
                let stop = max(min(bucketEnd, end), cursor + 1)
                var low: Float = 0, high: Float = 0
                vDSP_minv(samples + (cursor - start), 1, &low, vDSP_Length(stop - cursor))
                vDSP_maxv(samples + (cursor - start), 1, &high, vDSP_Length(stop - cursor))
                minimums[channel][bucket] = min(minimums[channel][bucket], low)
                maximums[channel][bucket] = max(maximums[channel][bucket], high)
                cursor = stop
            }
        }
    }

    func result(sampleRate: Double) -> PreviewPeaks {
        PreviewPeaks(sampleRate: sampleRate, totalFrames: totalFrames, minimums: minimums, maximums: maximums)
    }
}
