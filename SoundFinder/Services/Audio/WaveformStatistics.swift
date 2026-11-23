import Accelerate
import Foundation

/// The level figures of each channel, as a waveform-statistics window shows them (iZotope RX's, for one): true and
/// sample peak, the loudest and quietest RMS over 50 ms, the RMS of the whole channel, samples that may be clipped and
/// the DC offset, each with where it is in the sound so the cursor can be taken there. Fed chunk by chunk, beside the
/// loudness meter, when the loudness window measures a sound.
nonisolated struct WaveformStatistics {
    struct Channel: Equatable, Sendable {
        /// dBTP and dBFS; `LoudnessMeter.silence` for a silent channel.
        var truePeak: Double
        var truePeakTime: Double
        var samplePeak: Double
        var samplePeakTime: Double
        /// dBFS RMS of the loudest and quietest 50 ms (a full-scale square wave is 0 dB, a full-scale sine −3 dB).
        var maxRMS: Double
        var maxRMSTime: Double
        var minRMS: Double
        var minRMSTime: Double
        var totalRMS: Double
        /// Samples at full scale or over: they may have been clipped.
        var clipped: Int
        var firstClipTime: Double?
        /// The average of the samples, in per cent of full scale.
        var dcOffset: Double
    }

    static let rmsWindow = 0.05
    /// −0.001 dBFS: full scale in 16 and 24 bits.
    static let clipLevel: Float = 0.9999

    private let sampleRate: Double
    private let channels: Int
    private let windowLength: Int
    private var frames = 0
    private var peak: [Float], peakFrame: [Int]
    private var truePeak: [Float], truePeakFrame: [Int]
    private var sum: [Double], sumOfSquares: [Double]
    private var clipped: [Int], firstClip: [Int?]
    private var windowSquares: [Double]
    private var windowCount = 0, windowStart = 0
    private var loudest: [Double], loudestFrame: [Int]
    private var quietest: [Double], quietestFrame: [Int]
    private var windowsClosed = 0
    /// The last samples of the previous chunk, per channel, for the interpolation between samples.
    private var carry: [[Float]]

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
        windowLength = max(1, Int((sampleRate * Self.rmsWindow).rounded()))
        let zeros = [Float](repeating: 0, count: channels), none = [Int](repeating: 0, count: channels)
        peak = zeros; peakFrame = none; truePeak = zeros; truePeakFrame = none
        sum = [Double](repeating: 0, count: channels); sumOfSquares = sum; windowSquares = sum
        clipped = none; firstClip = [Int?](repeating: nil, count: channels)
        loudest = [Double](repeating: -1, count: channels); loudestFrame = none
        quietest = [Double](repeating: .infinity, count: channels); quietestFrame = none
        carry = [[Float]](repeating: [Float](repeating: 0, count: LoudnessMeter.taps * 2), count: channels)
    }

    /// Takes `count` frames, one pointer per channel (non-interleaved floats).
    mutating func process(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames count: Int) {
        guard count > 0, channels > 0 else { return }
        for channel in 0..<channels {
            let samples = UnsafeBufferPointer(start: data[channel], count: count)
            var chunkPeak: Float = 0
            var index: vDSP_Length = 0
            vDSP_maxmgvi(data[channel], 1, &chunkPeak, &index, vDSP_Length(count))
            if chunkPeak > peak[channel] {
                peak[channel] = chunkPeak
                peakFrame[channel] = frames + Int(index)
            }
            if chunkPeak >= Self.clipLevel {
                for position in 0..<count where abs(samples[position]) >= Self.clipLevel {
                    clipped[channel] += 1
                    if firstClip[channel] == nil { firstClip[channel] = frames + position }
                }
            }
            var total: Float = 0, squares: Float = 0
            vDSP_sve(data[channel], 1, &total, vDSP_Length(count))
            vDSP_svesq(data[channel], 1, &squares, vDSP_Length(count))
            sum[channel] += Double(total)
            sumOfSquares[channel] += Double(squares)
            scanTruePeak(channel: channel, samples: samples)
        }
        // 50 ms windows, the same for every channel
        var position = 0
        while position < count {
            let take = min(windowLength - windowCount, count - position)
            for channel in 0..<channels {
                var squares: Float = 0
                vDSP_svesq(data[channel] + position, 1, &squares, vDSP_Length(take))
                windowSquares[channel] += Double(squares)
            }
            windowCount += take
            position += take
            if windowCount == windowLength {
                closeWindow()
                windowStart = frames + position
            }
        }
        frames += count
    }

    private mutating func closeWindow() {
        for channel in 0..<channels {
            let rms = (windowSquares[channel] / Double(max(windowCount, 1))).squareRoot()
            if rms > loudest[channel] { loudest[channel] = rms; loudestFrame[channel] = windowStart }
            if rms < quietest[channel] { quietest[channel] = rms; quietestFrame[channel] = windowStart }
            windowSquares[channel] = 0
        }
        windowCount = 0
        windowsClosed += 1
    }

    /// As the loudness meter does it (a windowed sinc at ¼, ½ and ¾ between samples), around this channel's loud
    /// samples, remembering where.
    private mutating func scanTruePeak(channel: Int, samples: UnsafeBufferPointer<Float>) {
        let taps = LoudnessMeter.taps
        let joined = carry[channel] + samples
        let threshold = 0.5 * max(peak[channel], truePeak[channel])
        if joined.count > taps * 2 {
            for index in (taps - 1)..<(joined.count - taps) where abs(joined[index]) >= threshold || abs(joined[index + 1]) >= threshold {
                for kernel in LoudnessMeter.kernel {
                    var value: Float = 0
                    for tap in 0..<(taps * 2) { value += joined[index - taps + 1 + tap] * kernel[tap] }
                    if abs(value) > truePeak[channel] {
                        truePeak[channel] = abs(value)
                        truePeakFrame[channel] = frames + index - carry[channel].count
                    }
                }
            }
        }
        carry[channel] = Array(joined.suffix(taps * 2))
    }

    func result() -> [Channel] {
        var statistics = self
        // a sound shorter than one window is one window; otherwise the last part-window is left out
        if statistics.windowsClosed == 0, statistics.windowCount > 0 { statistics.closeWindow() }
        func decibels(_ value: Double) -> Double { value > 0 ? 20 * log10(value) : LoudnessMeter.silence }
        func seconds(_ frame: Int) -> Double { max(Double(frame), 0) / sampleRate }
        return (0..<channels).map { channel in
            let samplePeak = Double(statistics.peak[channel])
            let truePeak = max(Double(statistics.truePeak[channel]), samplePeak)
            return Channel(
                truePeak: decibels(truePeak),
                truePeakTime: seconds(Double(statistics.truePeak[channel]) > samplePeak ? statistics.truePeakFrame[channel] : statistics.peakFrame[channel]),
                samplePeak: decibels(samplePeak), samplePeakTime: seconds(statistics.peakFrame[channel]),
                maxRMS: decibels(max(statistics.loudest[channel], 0)), maxRMSTime: seconds(statistics.loudestFrame[channel]),
                minRMS: decibels(statistics.quietest[channel].isFinite ? statistics.quietest[channel] : 0),
                minRMSTime: seconds(statistics.quietestFrame[channel]),
                totalRMS: decibels(frames > 0 ? (statistics.sumOfSquares[channel] / Double(frames)).squareRoot() : 0),
                clipped: statistics.clipped[channel], firstClipTime: statistics.firstClip[channel].map(seconds),
                dcOffset: frames > 0 ? 100 * statistics.sum[channel] / Double(frames) : 0)
        }
    }
}
