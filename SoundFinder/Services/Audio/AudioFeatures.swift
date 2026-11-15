import Accelerate
import AVFoundation
import Foundation

/// A compact description of how a sound "sounds": loudness, envelope shape, brightness,
/// noisiness and energy per frequency band. Two sounds with close vectors sound alike.
///
/// Computed from the first minute of audio, mixed to mono. All values are plain numbers; the
/// ranking code normalises each dimension across the library, so units do not matter.
nonisolated enum AudioFeatures {
    /// Bump when the extraction changes, so stored vectors are recomputed.
    static let version = 1

    /// Order of the values in a vector.
    static let names = [
        "log duration", "rms dB", "peak dB", "crest dB", "log attack time", "temporal centroid",
        "sustain ratio", "onset rate", "zero crossing rate", "spectral centroid",
        "spectral centroid variation", "spectral rolloff", "spectral flatness",
        "band 0–100 Hz", "band 100–250 Hz", "band 250–500 Hz", "band 0.5–1 kHz",
        "band 1–2 kHz", "band 2–4 kHz", "band 4–8 kHz", "band 8 kHz+",
    ]
    static var dimension: Int { names.count }

    private static let frameSize = 2048
    private static let maxSeconds = 60.0
    private static let bandEdgesHz: [Float] = [0, 100, 250, 500, 1_000, 2_000, 4_000, 8_000]

    /// Off the main actor and cancellable. Nil if the file cannot be read.
    @concurrent
    static func compute(url: URL) async -> [Float]? {
        extract(url: url)
    }

    static func extract(url: URL) -> [Float]? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0 else { return nil }
        let duration = Double(file.length) / sampleRate
        let toRead = min(Int(file.length), Int(maxSeconds * sampleRate))
        let channels = Int(format.channelCount)

        let chunk: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }

        var mono = [Float]()
        mono.reserveCapacity(toRead)
        while mono.count < toRead {
            if Task.isCancelled { return nil }
            let want = AVAudioFrameCount(min(Int(chunk), toRead - mono.count))
            do { try file.read(into: buffer, frameCount: want) } catch { break }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            if channels == 1 {
                mono.append(contentsOf: UnsafeBufferPointer(start: data[0], count: frames))
            } else {
                var mix = [Float](repeating: 0, count: frames)
                for channel in 0..<channels {
                    for index in 0..<frames { mix[index] += data[channel][index] }
                }
                let scale = 1 / Float(channels)
                mono.append(contentsOf: mix.map { $0 * scale })
            }
        }
        guard !mono.isEmpty else { return nil }
        return vector(mono: mono, sampleRate: Float(sampleRate), duration: duration)
    }

    // MARK: - Analysis

    /// Exposed for tests: feature vector of already-decoded mono samples.
    static func vector(mono: [Float], sampleRate: Float, duration: Double) -> [Float] {
        let size = frameSize
        let half = size / 2
        var samples = mono
        if samples.count < size { samples += [Float](repeating: 0, count: size - samples.count) }
        let frameCount = max(1, (samples.count - size) / size + 1)

        let log2n = vDSP_Length(log2(Float(size)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
            return [Float](repeating: 0, count: dimension)
        }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))

        let nyquist = sampleRate / 2
        let binHz = sampleRate / Float(size)
        // Band edges in bins; the last band runs to Nyquist.
        let edgeBins = bandEdgesHz.map { min(Int($0 / binHz), half) } + [half]
        let bandCount = bandEdgesHz.count

        var envelope = [Float](repeating: 0, count: frameCount)
        var centroids = [Float](), rolloffs = [Float](), flatnesses = [Float](), zeroCrossings = [Float]()
        var bandEnergy = [Float](repeating: 0, count: bandCount)

        var windowed = [Float](repeating: 0, count: size)
        var real = [Float](repeating: 0, count: half)
        var imag = [Float](repeating: 0, count: half)
        var power = [Float](repeating: 0, count: half)

        for frame in 0..<frameCount {
            let start = frame * size
            var rms: Float = 0
            samples.withUnsafeBufferPointer { pointer in
                vDSP_rmsqv(pointer.baseAddress! + start, 1, &rms, vDSP_Length(size))
            }
            envelope[frame] = rms
            guard rms > 1e-6 else { continue }   // silent frame: no spectral information

            var crossings = 0
            for index in (start + 1)..<(start + size) where (samples[index] >= 0) != (samples[index - 1] >= 0) {
                crossings += 1
            }
            zeroCrossings.append(Float(crossings) / Float(size))

            samples.withUnsafeBufferPointer { pointer in
                vDSP_vmul(pointer.baseAddress! + start, 1, window, 1, &windowed, 1, vDSP_Length(size))
            }
            real.withUnsafeMutableBufferPointer { realPointer in
                imag.withUnsafeMutableBufferPointer { imagPointer in
                    var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imagPointer.baseAddress!)
                    windowed.withUnsafeBufferPointer { input in
                        input.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                }
            }
            power[0] = 0   // DC and Nyquist share the first slot after packing; ignore both

            var total: Float = 0
            vDSP_sve(power, 1, &total, vDSP_Length(half))
            guard total > 1e-12 else { continue }

            // Spectral centroid (0...1 of Nyquist) and 85 % rolloff.
            var weighted: Float = 0
            var cumulative: Float = 0
            var rolloffBin = half - 1
            var rolloffFound = false
            var logSum: Float = 0
            for bin in 1..<half {
                weighted += Float(bin) * power[bin]
                cumulative += power[bin]
                if !rolloffFound && cumulative >= 0.85 * total {
                    rolloffBin = bin
                    rolloffFound = true
                }
                logSum += log(power[bin] + 1e-12)
            }
            centroids.append(weighted / total * binHz / nyquist)
            rolloffs.append(Float(rolloffBin) * binHz / nyquist)
            // Flatness: geometric over arithmetic mean (1 = white noise, 0 = pure tone).
            let arithmetic = total / Float(half - 1)
            flatnesses.append(min(1, exp(logSum / Float(half - 1)) / (arithmetic + 1e-12)))

            for band in 0..<bandCount {
                let low = max(edgeBins[band], 1), high = max(edgeBins[band + 1], low)
                if high > low {
                    var sum: Float = 0
                    power.withUnsafeBufferPointer { pointer in
                        vDSP_sve(pointer.baseAddress! + low, 1, &sum, vDSP_Length(high - low))
                    }
                    bandEnergy[band] += sum
                }
            }
        }

        // ----- Combine frame values into one vector -----
        var peak: Float = 0
        vDSP_maxmgv(mono, 1, &peak, vDSP_Length(mono.count))
        var rmsAll: Float = 0
        vDSP_rmsqv(mono, 1, &rmsAll, vDSP_Length(mono.count))
        let peakDB = 20 * log10(max(peak, 1e-5))
        let rmsDB = 20 * log10(max(rmsAll, 1e-5))

        let maxEnvelope = envelope.max() ?? 0
        let frameSeconds = Float(size) / sampleRate
        var attackFrame = 0
        var sustained = 0
        var centroidWeight: Float = 0, envelopeSum: Float = 0
        var onsets = 0
        for index in 0..<frameCount {
            let value = envelope[index]
            if maxEnvelope > 0, attackFrame == 0, value >= 0.9 * maxEnvelope { attackFrame = index }
            if value > 0.5 * maxEnvelope, maxEnvelope > 0 { sustained += 1 }
            centroidWeight += Float(index) * value
            envelopeSum += value
            if index > 0, maxEnvelope > 0, value > 0.1 * maxEnvelope, value > envelope[index - 1] * 1.8 {
                onsets += 1
            }
        }
        let analysedSeconds = max(Float(frameCount) * frameSeconds, 0.001)
        let temporalCentroid = (envelopeSum > 0 && frameCount > 1)
            ? centroidWeight / envelopeSum / Float(frameCount - 1) : 0

        func mean(_ values: [Float]) -> Float { values.isEmpty ? 0 : values.reduce(0, +) / Float(values.count) }
        func deviation(_ values: [Float]) -> Float {
            guard values.count > 1 else { return 0 }
            let average = mean(values)
            return (values.map { ($0 - average) * ($0 - average) }.reduce(0, +) / Float(values.count)).squareRoot()
        }

        let bandTotal = bandEnergy.reduce(0, +)
        let bands = bandEnergy.map { bandTotal > 0 ? $0 / bandTotal : 0 }

        var result: [Float] = [
            Float(log10(duration + 0.01)),
            rmsDB,
            peakDB,
            peakDB - rmsDB,
            log10(Float(attackFrame) * frameSeconds + 0.001),
            temporalCentroid,
            maxEnvelope > 0 ? Float(sustained) / Float(frameCount) : 0,
            log1p(Float(onsets) / analysedSeconds),
            mean(zeroCrossings),
            mean(centroids),
            deviation(centroids),
            mean(rolloffs),
            mean(flatnesses),
        ]
        result += bands
        // a file of NaN or infinite samples must not give NaN features: they would break every ranking
        return result.map { $0.isFinite ? $0 : 0 }
    }
}
