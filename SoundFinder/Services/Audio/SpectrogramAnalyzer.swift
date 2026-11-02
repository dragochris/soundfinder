import Accelerate
import AVFoundation
import CoreGraphics
import Foundation

/// How the spectrogram is drawn (the popup next to the display).
nonisolated struct SpectrogramSettings: Hashable, Sendable {
    /// Frequencies spaced as the ear hears them (on), or evenly (off).
    var logarithmic = true
    var palette: SpectrogramPalette = .heat
    /// Samples per analysis window: more is finer in frequency, coarser in time, and slower.
    var fftSize = 2048

    static let fftSizes = [1024, 2048, 4096, 8192]

    static func qualityTitle(_ size: Int) -> String {
        switch size {
        case 1024: return String(localized: "Fast (1024)")
        case 4096: return String(localized: "Fine (4096)")
        case 8192: return String(localized: "Finest (8192)")
        default: return String(localized: "Standard (2048)")
        }
    }
}

nonisolated enum SpectrogramPalette: String, CaseIterable, Identifiable, Sendable {
    case heat, ice, gray

    var id: String { rawValue }

    var title: String {
        switch self {
        case .heat: return String(localized: "Heat")
        case .ice: return String(localized: "Ice")
        case .gray: return String(localized: "Gray")
        }
    }
}

/// A rough spectrogram: `width` time columns by `height` frequency rows, one byte per cell
/// (0 = quietest, 255 = loudest, within 80 dB of the loudest cell). Row 0 is the lowest frequency.
/// The frequency axis runs from `lowestHz` to `highestHz`, logarithmic or linear.
nonisolated struct SpectrogramData: Sendable {
    let width: Int
    let height: Int
    let levels: [UInt8]
    /// Seconds of the file these columns cover.
    let startTime: Double
    let endTime: Double
    let lowestHz: Double
    let highestHz: Double
    var logarithmic = true

    /// The frequency (Hz) at the centre of row `row`.
    func frequency(row: Int) -> Double {
        let fraction = (Double(row) + 0.5) / Double(max(height, 1))
        return logarithmic ? lowestHz * pow(highestHz / lowestHz, fraction) : lowestHz + (highestHz - lowestHz) * fraction
    }

    /// Row (as a fraction of the height, 0 = bottom) where `hertz` sits.
    func position(of hertz: Double) -> Double {
        guard hertz > lowestHz, highestHz > lowestHz else { return 0 }
        let fraction = logarithmic ? log(hertz / lowestHz) / log(highestHz / lowestHz) : (hertz - lowestHz) / (highestHz - lowestHz)
        return min(max(fraction, 0), 1)
    }
}

nonisolated enum SpectrogramAnalyzer {
    static let dynamicRange: Float = 80
    static let lowestHz = 30.0

    /// Computes the spectrogram of `range` (seconds; the whole file when nil) off the main actor.
    /// `channels` selects which channels are mixed (nil = all). Nil result on unreadable files or cancellation.
    @concurrent
    static func compute(
        url: URL, range: ClosedRange<Double>? = nil, columns: Int = 1_000, rows: Int = 128, channels: Set<Int>? = nil,
        settings: SpectrogramSettings = SpectrogramSettings()
    ) async -> SpectrogramData? {
        analyze(url: url, range: range, columns: columns, rows: rows, channels: channels, settings: settings)
    }

    static func analyze(
        url: URL, range: ClosedRange<Double>?, columns: Int, rows: Int, channels: Set<Int>?,
        settings: SpectrogramSettings = SpectrogramSettings()
    ) -> SpectrogramData? {
        guard columns > 0, rows > 1, let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let sampleRate = format.sampleRate
        guard sampleRate > 0 else { return nil }
        let totalFrames = Int(file.length)
        let channelCount = Int(format.channelCount)
        let selected = (channels ?? Set(0..<channelCount)).filter { $0 >= 0 && $0 < channelCount }.sorted()
        let used = selected.isEmpty ? Array(0..<channelCount) : selected

        let firstFrame = range.map { min(max(Int($0.lowerBound * sampleRate), 0), totalFrames - 1) } ?? 0
        let lastFrame = range.map { min(max(Int(($0.upperBound * sampleRate).rounded(.up)), firstFrame + 1), totalFrames) } ?? totalFrames
        let spanFrames = lastFrame - firstFrame
        guard spanFrames > 0 else { return nil }

        let size = SpectrogramSettings.fftSizes.contains(settings.fftSize) ? settings.fftSize : 2048
        let half = size / 2
        let log2n = vDSP_Length(log2(Float(size)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(size)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }

        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))

        let highestHz = min(20_000, sampleRate / 2)
        let lowest = settings.logarithmic ? min(lowestHz, highestHz / 4) : 0
        // For each row the range of FFT bins it covers (at least one).
        let binWidth = sampleRate / Double(size)
        func edge(_ fraction: Double) -> Double {
            settings.logarithmic ? lowest * pow(highestHz / lowest, fraction) : highestHz * fraction
        }
        var rowBins: [(Int, Int)] = []
        for row in 0..<rows {
            let low = edge(Double(row) / Double(rows))
            let high = edge(Double(row + 1) / Double(rows))
            let first = min(max(Int((low / binWidth).rounded(.down)), 1), half - 1)
            let last = min(max(Int((high / binWidth).rounded(.up)), first + 1), half)
            rowBins.append((first, last))
        }

        var decibels = [Float](repeating: -200, count: columns * rows)
        var mixed = [Float](repeating: 0, count: size)
        var samples = [Float](repeating: 0, count: size)
        var real = [Float](repeating: 0, count: half)
        var imaginary = [Float](repeating: 0, count: half)
        var power = [Float](repeating: 0, count: half)
        var loudest: Float = -200

        for column in 0..<columns {
            if Task.isCancelled { return nil }
            // One analysis window centred on the middle of this column.
            let centre = firstFrame + Int((Double(column) + 0.5) / Double(columns) * Double(spanFrames))
            let start = min(max(centre - half, 0), max(totalFrames - size, 0))
            file.framePosition = AVAudioFramePosition(start)
            do { try file.read(into: buffer, frameCount: AVAudioFrameCount(min(size, totalFrames - start))) } catch { continue }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { continue }

            for index in 0..<size { mixed[index] = 0 }
            let scale = 1 / Float(used.count)
            for channel in used {
                for index in 0..<frames { mixed[index] += data[channel][index] * scale }
            }
            vDSP_vmul(mixed, 1, window, 1, &samples, 1, vDSP_Length(size))

            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    samples.withUnsafeBufferPointer { pointer in
                        pointer.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                }
            }

            for row in 0..<rows {
                let (first, last) = rowBins[row]
                var peak: Float = 0
                for bin in first..<last { peak = max(peak, power[bin]) }
                // power is |X|² of an unnormalised, 2×-scaled FFT; the constant only shifts every cell equally.
                let level = 10 * log10(max(peak, 1e-20))
                decibels[column * rows + row] = level
                loudest = max(loudest, level)
            }
        }

        let floor = loudest - dynamicRange
        var levels = [UInt8](repeating: 0, count: columns * rows)
        for index in 0..<levels.count {
            let normalised = (decibels[index] - floor) / dynamicRange
            levels[index] = UInt8(min(max(normalised, 0), 1) * 255)
        }
        let start = Double(firstFrame) / sampleRate
        return SpectrogramData(
            width: columns, height: rows, levels: levels, startTime: start,
            endTime: start + Double(spanFrames) / sampleRate, lowestHz: lowest, highestHz: highestHz,
            logarithmic: settings.logarithmic)
    }

    // MARK: - Drawing

    /// The colours of each palette, quietest to loudest. Heat: black, purple, magenta, orange, pale yellow.
    /// Ice: black, navy, blue, cyan, white. Gray: black to white.
    static let palettes: [SpectrogramPalette: [(red: UInt8, green: UInt8, blue: UInt8)]] = [
        .heat: ramp([
            (0.00, (0.00, 0.00, 0.02)),
            (0.20, (0.17, 0.02, 0.32)),
            (0.45, (0.48, 0.05, 0.42)),
            (0.68, (0.90, 0.25, 0.25)),
            (0.86, (1.00, 0.62, 0.30)),
            (1.00, (1.00, 0.93, 0.70)),
        ]),
        .ice: ramp([
            (0.00, (0.00, 0.00, 0.03)),
            (0.30, (0.04, 0.10, 0.35)),
            (0.60, (0.10, 0.40, 0.85)),
            (0.85, (0.45, 0.85, 1.00)),
            (1.00, (0.95, 1.00, 1.00)),
        ]),
        .gray: ramp([(0, (0, 0, 0)), (1, (1, 1, 1))]),
    ]

    private static func ramp(_ stops: [(Double, (Double, Double, Double))]) -> [(red: UInt8, green: UInt8, blue: UInt8)] {
        (0..<256).map { index in
            let position = Double(index) / 255
            var lower = stops[0], upper = stops[stops.count - 1]
            for pair in zip(stops, stops.dropFirst()) where position >= pair.0.0 && position <= pair.1.0 {
                lower = pair.0
                upper = pair.1
            }
            let fraction = upper.0 > lower.0 ? (position - lower.0) / (upper.0 - lower.0) : 0
            func mix(_ a: Double, _ b: Double) -> UInt8 { UInt8(min(max((a + (b - a) * fraction) * 255, 0), 255)) }
            return (mix(lower.1.0, upper.1.0), mix(lower.1.1, upper.1.1), mix(lower.1.2, upper.1.2))
        }
    }

    /// The spectrogram as a coloured image, low frequencies at the bottom.
    static func image(from data: SpectrogramData, palette name: SpectrogramPalette = .heat) -> CGImage? {
        guard data.width > 0, data.height > 0, let palette = palettes[name] else { return nil }
        var pixels = [UInt8](repeating: 255, count: data.width * data.height * 4)
        for column in 0..<data.width {
            for row in 0..<data.height {
                let color = palette[Int(data.levels[column * data.height + row])]
                let y = data.height - 1 - row
                let offset = (y * data.width + column) * 4
                pixels[offset] = color.red
                pixels[offset + 1] = color.green
                pixels[offset + 2] = color.blue
            }
        }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: data.width, height: data.height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: data.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
