import Accelerate
import AVFoundation
import Foundation

/// Loudness of a whole file: integrated loudness and loudness range (ITU-R BS.1770-4, EBU R128 / Tech 3342),
/// sample peak, true peak (4× oversampled around the loud samples), RMS and crest factor.
nonisolated struct LoudnessResult: Equatable, Sendable {
    /// LUFS; nil for silence (nothing above the -70 LUFS gate).
    var integrated: Double?
    /// LU; nil when the sound is too short (under 3 s) or silent.
    var range: Double?
    /// dBFS of the largest sample.
    var samplePeak: Double
    /// dBTP: the largest value between samples, which a DAC or a codec actually produces.
    var truePeak: Double
    /// dBFS RMS over the whole file (all channels).
    var rms: Double
    /// Peak to RMS, in dB: how "spiky" the sound is.
    var crest: Double { samplePeak - rms }
}

/// Feeds on audio chunk by chunk and measures loudness. One instance per file.
nonisolated struct LoudnessMeter {
    static let silence = -200.0

    private let sampleRate: Double
    private let channels: Int
    private let weights: [Float]
    /// K-weighting, one filter per channel (state carried from chunk to chunk).
    private var filters: [vDSP.Biquad<Float>?]

    /// 100 ms sub-blocks: the weighted mean square of each, built up across chunks.
    private let subBlockLength: Int
    private var subBlockSum: [Double]
    private var subBlockCount = 0
    private var subBlocks: [Double] = []

    private var peak: Float = 0
    private var truePeak: Float = 0
    private var sumOfSquares: Double = 0
    private var sampleCount: Int = 0
    /// The last samples of the previous chunk, per channel, so the interpolation can look back.
    private var carry: [[Float]]
    static let taps = 8          // samples looked at on each side of an interpolated point
    static let kernel = makeKernel()

    init(sampleRate: Double, channels: Int) {
        self.sampleRate = sampleRate
        self.channels = channels
        weights = Self.channelWeights(channels)
        subBlockLength = max(1, Int((sampleRate * 0.1).rounded()))
        subBlockSum = [Double](repeating: 0, count: channels)
        carry = [[Float]](repeating: [Float](repeating: 0, count: Self.taps * 2), count: channels)
        let coefficients = Self.kWeighting(sampleRate: sampleRate, channels: 1)
        filters = (0..<channels).map { _ in
            vDSP.Biquad(coefficients: coefficients, channelCount: 1, sectionCount: 2, ofType: Float.self)
        }
    }

    /// Channel weights of BS.1770: 1 for front channels, 1.41 for surrounds, 0 for the LFE.
    static func channelWeights(_ channels: Int) -> [Float] {
        (0..<channels).map { channel in
            switch (channels, channel) {
            case (6, 3), (8, 3): return 0        // LFE in L R C LFE Ls Rs (Lb Rb)
            case (5, 3), (5, 4), (6, 4), (6, 5): return 1.41
            case (8, 4), (8, 5), (8, 6), (8, 7): return 1.41
            default: return 1
            }
        }
    }

    /// The two K-weighting stages (high shelf, then high-pass) for any sample rate, repeated per channel,
    /// laid out as vDSP wants: b0 b1 b2 a1 a2 for each section of each channel.
    static func kWeighting(sampleRate: Double, channels: Int) -> [Double] {
        // Shelf
        var f0 = 1681.974450955533, gain = 3.999843853973347, q = 0.7071752369554196
        var k = tan(Double.pi * f0 / sampleRate)
        let vh = pow(10, gain / 20), vb = pow(vh, 0.4996667741545416)
        var a0 = 1 + k / q + k * k
        let shelf = [(vh + vb * k / q + k * k) / a0, 2 * (k * k - vh) / a0, (vh - vb * k / q + k * k) / a0,
                     2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
        // High-pass
        f0 = 38.13547087602444; q = 0.5003270373238773; gain = 0
        k = tan(Double.pi * f0 / sampleRate)
        a0 = 1 + k / q + k * k
        let highPass = [1, -2, 1, 2 * (k * k - 1) / a0, (1 - k / q + k * k) / a0]
        return Array([[Double]](repeating: shelf + highPass, count: channels).joined())
    }

    /// A Hann-windowed sinc for the 3 points between two samples (¼, ½, ¾).
    private static func makeKernel() -> [[Float]] {
        (1...3).map { phase in
            let fraction = Double(phase) / 4
            return (0..<(taps * 2)).map { index in
                let x = Double(index - taps + 1) - fraction   // distance from the interpolated point
                let sinc = x == 0 ? 1 : sin(Double.pi * x) / (Double.pi * x)
                let window = 0.5 + 0.5 * cos(Double.pi * x / Double(taps))
                return Float(sinc * window)
            }
        }
    }

    /// Takes `frames` frames, one pointer per channel (non-interleaved floats).
    mutating func process(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames: Int) {
        guard frames > 0, channels > 0 else { return }

        // Peaks and RMS on the raw signal.
        for channel in 0..<channels {
            var channelPeak: Float = 0
            vDSP_maxmgv(data[channel], 1, &channelPeak, vDSP_Length(frames))
            peak = max(peak, channelPeak)
            var squares: Float = 0
            vDSP_svesq(data[channel], 1, &squares, vDSP_Length(frames))
            sumOfSquares += Double(squares)
            truePeakScan(channel: channel, samples: UnsafeBufferPointer(start: data[channel], count: frames))
        }
        sampleCount += frames * channels

        // K-weighting, then the weighted mean square of each 100 ms.
        var weighted = [[Float]](repeating: [], count: channels)
        for channel in 0..<channels where weights[channel] > 0 {
            let input = Array(UnsafeBufferPointer(start: data[channel], count: frames))
            weighted[channel] = filters[channel]?.apply(input: input) ?? input
        }
        var position = 0
        while position < frames {
            let take = min(subBlockLength - subBlockCount, frames - position)
            for channel in 0..<channels where weights[channel] > 0 {
                var squares: Float = 0
                weighted[channel].withUnsafeBufferPointer { pointer in
                    vDSP_svesq(pointer.baseAddress! + position, 1, &squares, vDSP_Length(take))
                }
                subBlockSum[channel] += Double(squares)
            }
            subBlockCount += take
            position += take
            if subBlockCount == subBlockLength { closeSubBlock() }
        }
    }

    private mutating func closeSubBlock() {
        var power = 0.0
        for channel in 0..<channels {
            power += Double(weights[channel]) * subBlockSum[channel] / Double(max(subBlockCount, 1))
            subBlockSum[channel] = 0
        }
        subBlocks.append(power)
        subBlockCount = 0
    }

    /// Interpolates around samples loud enough to matter (at least half the running peak).
    private mutating func truePeakScan(channel: Int, samples: UnsafeBufferPointer<Float>) {
        let taps = Self.taps
        let joined = carry[channel] + samples
        let threshold = 0.5 * max(peak, truePeak)
        if joined.count > taps * 2 {
            for index in (taps - 1)..<(joined.count - taps) where abs(joined[index]) >= threshold || abs(joined[index + 1]) >= threshold {
                for kernel in Self.kernel {
                    var value: Float = 0
                    for tap in 0..<(taps * 2) { value += joined[index - taps + 1 + tap] * kernel[tap] }
                    truePeak = max(truePeak, abs(value))
                }
            }
        }
        carry[channel] = Array(joined.suffix(taps * 2))
    }

    /// Momentary (400 ms) and short-term (3 s) loudness every 100 ms, in LUFS (silence as `silence`), for a graph
    /// of the loudness along the sound. Each value is the window ending at that point; the start uses what there is.
    func curves() -> (momentary: [Double], shortTerm: [Double]) {
        func lufs(_ power: Double) -> Double { power > 0 ? -0.691 + 10 * log10(power) : Self.silence }
        func sliding(_ size: Int) -> [Double] {
            var result: [Double] = []
            result.reserveCapacity(subBlocks.count)
            var sum = 0.0
            for index in subBlocks.indices {
                sum += subBlocks[index]
                if index >= size { sum -= subBlocks[index - size] }
                result.append(lufs(max(sum, 0) / Double(min(index + 1, size))))
            }
            return result
        }
        return (sliding(4), sliding(30))
    }

    /// The figures for everything fed so far.
    func result() -> LoudnessResult {
        var blocks = subBlocks
        if subBlockCount > subBlockLength / 2 {   // a last partial 100 ms still counts
            var power = 0.0
            for channel in 0..<channels { power += Double(weights[channel]) * subBlockSum[channel] / Double(subBlockCount) }
            blocks.append(power)
        }
        func lufs(_ power: Double) -> Double { power > 0 ? -0.691 + 10 * log10(power) : Self.silence }
        func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
        func windows(_ size: Int) -> [Double] {
            guard blocks.count >= size else { return [] }
            var result: [Double] = []
            var sum = blocks[0..<size].reduce(0, +)
            result.append(sum / Double(size))
            for index in size..<blocks.count {
                sum += blocks[index] - blocks[index - size]
                result.append(sum / Double(size))
            }
            return result
        }

        // Integrated: 400 ms blocks every 100 ms, absolute gate -70 LUFS, then relative gate -10 LU.
        var gating = windows(4)
        if gating.isEmpty, !blocks.isEmpty { gating = [mean(blocks)] }   // shorter than 400 ms: the whole sound
        let aboveAbsolute = gating.filter { lufs($0) > -70 }
        var integrated: Double?
        if !aboveAbsolute.isEmpty {
            let relativeGate = lufs(mean(aboveAbsolute)) - 10
            let kept = aboveAbsolute.filter { lufs($0) > relativeGate }
            integrated = lufs(mean(kept.isEmpty ? aboveAbsolute : kept))
        }

        // Range: 3 s windows every 100 ms, gates -70 LUFS and -20 LU, from the 10th to the 95th percentile.
        var range: Double?
        let shortTerm = windows(30).filter { lufs($0) > -70 }
        if !shortTerm.isEmpty {
            let gate = lufs(mean(shortTerm)) - 20
            let levels = shortTerm.map(lufs).filter { $0 > gate }.sorted()
            if !levels.isEmpty {
                func percentile(_ p: Double) -> Double { levels[min(levels.count - 1, Int((Double(levels.count - 1) * p).rounded()))] }
                range = percentile(0.95) - percentile(0.10)
            }
        }

        func decibels(_ value: Double) -> Double { value > 0 ? 20 * log10(value) : Self.silence }
        let rms = sampleCount > 0 ? sqrt(sumOfSquares / Double(sampleCount)) : 0
        return LoudnessResult(
            integrated: integrated, range: range, samplePeak: decibels(Double(peak)),
            truePeak: decibels(Double(max(truePeak, peak))), rms: decibels(rms))
    }
}

nonisolated enum LoudnessAnalyzer {
    /// Bump when the measurement changes, so stored results are recomputed.
    static let version = 1

    /// Reads the whole file once. Nil when it cannot be read or the task was cancelled.
    static func measure(url: URL) -> LoudnessResult? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        guard format.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return nil }
        var meter = LoudnessMeter(sampleRate: format.sampleRate, channels: Int(format.channelCount))
        while file.framePosition < file.length {
            if Task.isCancelled { return nil }
            do { try file.read(into: buffer, frameCount: 65_536) } catch { break }
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            meter.process(data, frames: Int(buffer.frameLength))
        }
        return meter.result()
    }

    @concurrent
    static func measureAsync(url: URL) async -> LoudnessResult? { measure(url: url) }

    /// The figures, the loudness along the sound (every 100 ms) and each channel's level statistics, for the
    /// loudness window: one read of the file.
    @concurrent
    static func measureWithCurves(url: URL) async
        -> (result: LoudnessResult, momentary: [Double], shortTerm: [Double], channels: [WaveformStatistics.Channel])? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        guard format.sampleRate > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return nil }
        var meter = LoudnessMeter(sampleRate: format.sampleRate, channels: Int(format.channelCount))
        var statistics = WaveformStatistics(sampleRate: format.sampleRate, channels: Int(format.channelCount))
        while file.framePosition < file.length {
            if Task.isCancelled { return nil }
            do { try file.read(into: buffer, frameCount: 65_536) } catch { break }
            guard buffer.frameLength > 0, let data = buffer.floatChannelData else { break }
            meter.process(data, frames: Int(buffer.frameLength))
            statistics.process(data, frames: Int(buffer.frameLength))
        }
        let curves = meter.curves()
        return (meter.result(), curves.momentary, curves.shortTerm, statistics.result())
    }

    /// A name for the file's channel layout ("5.1", "Stereo", "Ambisonics B-format"…), from the file itself.
    static func layoutName(url: URL) -> String {
        guard let file = try? AVAudioFile(forReading: url) else { return "" }
        return layoutName(format: file.fileFormat)
    }

    static func layoutName(format: AVAudioFormat) -> String {
        let count = Int(format.channelCount)
        if let tag = format.channelLayout?.layoutTag {
            switch tag {
            case kAudioChannelLayoutTag_Mono: return "Mono"
            case kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_StereoHeadphones: return "Stereo"
            case kAudioChannelLayoutTag_MatrixStereo: return "Matrix stereo"
            case kAudioChannelLayoutTag_MidSide: return "Mid/Side"
            case kAudioChannelLayoutTag_XY: return "XY"
            case kAudioChannelLayoutTag_Binaural: return "Binaural"
            case kAudioChannelLayoutTag_Ambisonic_B_Format: return "Ambisonics B-format"
            case kAudioChannelLayoutTag_Quadraphonic: return "Quad"
            case kAudioChannelLayoutTag_MPEG_5_0_A, kAudioChannelLayoutTag_MPEG_5_0_B,
                 kAudioChannelLayoutTag_MPEG_5_0_C, kAudioChannelLayoutTag_MPEG_5_0_D: return "5.0"
            case kAudioChannelLayoutTag_MPEG_5_1_A, kAudioChannelLayoutTag_MPEG_5_1_B,
                 kAudioChannelLayoutTag_MPEG_5_1_C, kAudioChannelLayoutTag_MPEG_5_1_D: return "5.1"
            case kAudioChannelLayoutTag_MPEG_7_1_A, kAudioChannelLayoutTag_MPEG_7_1_B,
                 kAudioChannelLayoutTag_MPEG_7_1_C: return "7.1"
            case kAudioChannelLayoutTag_Atmos_7_1_4: return "7.1.4"
            default:
                if tag & 0xFFFF0000 == kAudioChannelLayoutTag_DiscreteInOrder { return "\(count) discrete" }
            }
        }
        return AudioFormatText.channels(count)
    }
}
