import Accelerate
import Foundation

/// The log-mel picture CLAP's audio model takes: 10 s at 48 kHz mono, 1001 frames × 64 Slaney bands, in dB.
nonisolated enum ClapMel {
    static let sampleRate = 48_000.0
    static let samples = 480_000
    static let frames = 1_001
    static let bands = 64
    private static let size = 1_024, hop = 480

    /// A shorter sound is repeated whole as often as it fits, then padded with silence, as in the model's training.
    static func window(_ sound: [Float]) -> [Float] {
        guard !sound.isEmpty else { return [Float](repeating: 0, count: samples) }
        if sound.count >= samples { return Array(sound.prefix(samples)) }
        var result: [Float] = []
        result.reserveCapacity(samples)
        for _ in 0..<(samples / sound.count) { result += sound }
        result += [Float](repeating: 0, count: samples - result.count)
        return result
    }

    /// Row by row: frame 0's 64 bands, frame 1's…
    static func picture(_ sound: [Float]) -> [Float] {
        let wave = window(sound).map(Double.init)
        let half = size / 2
        // half a frame of reflection at each end, so that frame n is centred on sample n·hop
        var padded = [Double](repeating: 0, count: samples + size)
        for index in 0..<half { padded[index] = wave[half - index] }
        padded.replaceSubrange(half..<(half + samples), with: wave)
        for index in 0..<half { padded[half + samples + index] = wave[samples - 2 - index] }

        let log2n = vDSP_Length(10)
        let setup = vDSP_create_fftsetupD(log2n, FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetupD(setup) }
        let hann = (0..<size).map { 0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size)) }   // periodic
        var real = [Double](repeating: 0, count: half), imaginary = [Double](repeating: 0, count: half)
        var frame = [Double](repeating: 0, count: size)
        var power = [Double](repeating: 0, count: half + 1)
        var result = [Float](repeating: 0, count: frames * bands)
        for index in 0..<frames {
            vDSP.multiply(padded[(index * hop)..<(index * hop + size)], hann, result: &frame)
            real.withUnsafeMutableBufferPointer { re in
                imaginary.withUnsafeMutableBufferPointer { im in
                    var split = DSPDoubleSplitComplex(realp: re.baseAddress!, imagp: im.baseAddress!)
                    frame.withUnsafeBufferPointer {
                        $0.baseAddress!.withMemoryRebound(to: DSPDoubleComplex.self, capacity: half) {
                            vDSP_ctozD($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zripD(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    // zrip gives twice the transform, and packs the Nyquist bin into the first imaginary part
                    power[0] = re[0] * re[0] / 4
                    power[half] = im[0] * im[0] / 4
                    for bin in 1..<half { power[bin] = (re[bin] * re[bin] + im[bin] * im[bin]) / 4 }
                }
            }
            for band in 0..<bands {
                var sum = 0.0
                let filter = filters[band]
                for (offset, weight) in filter.weights.enumerated() { sum += weight * power[filter.first + offset] }
                result[index * bands + band] = Float(10 * log10(max(sum, 1e-10)))
            }
        }
        return result
    }

    private static func mel(_ hertz: Double) -> Double {
        hertz < 1_000 ? hertz * 3 / 200 : 15 + log(hertz / 1_000) * 27 / log(6.4)
    }
    private static func hertz(_ mel: Double) -> Double {
        mel < 15 ? mel * 200 / 3 : 1_000 * exp(log(6.4) / 27 * (mel - 15))
    }

    private static let filters: [(first: Int, weights: [Double])] = {
        let low = mel(50), high = mel(14_000)
        let edges = (0..<(bands + 2)).map { hertz(low + (high - low) * Double($0) / Double(bands + 1)) }
        return (0..<bands).map { band in
            let (left, centre, right) = (edges[band], edges[band + 1], edges[band + 2])
            let weights = (0...(size / 2)).map { bin -> Double in
                let frequency = Double(bin) * sampleRate / Double(size)
                return max(0, min((frequency - left) / (centre - left), (right - frequency) / (right - centre))) * 2 / (right - left)
            }
            let first = weights.firstIndex { $0 > 0 } ?? 0
            let last = weights.lastIndex { $0 > 0 } ?? 0
            return (first, Array(weights[first...last]))
        }
    }()
}
