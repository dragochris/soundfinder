import Accelerate
import AVFoundation
import Foundation

/// What the music analysis finds in a sound of type Music: tempo, key, whether a lossless file really is, the
/// usual faults, and a coarse picture of the audio to find the same track in other files.
nonisolated struct MusicInfo: Hashable, Sendable {
    var bpm: Double?
    /// 0...1: how clearly the beat stands out (1 when the file name says it).
    var bpmConfidence: Double = 0
    /// "C", "F#", "Am", "Ebm"…
    var key: String?
    var keyConfidence: Double = 0
    /// Tempo and key were read from the file name ("…140 BPM D# Min.wav"), not worked out from the audio.
    var bpmFromName = false
    var keyFromName = false
    /// Set by hand (they win over the analysis).
    var bpmByHand = false
    var keyByHand = false
    /// Where the content stops in a cliff, Hz (a lossy encoder cuts around 16–20 kHz); nil when it goes up to the top.
    var cutoff: Double?
    /// Places where the waveform sits at full scale for several samples in a row.
    var clipping = 0
    /// Average of the samples (−1...1); far from 0 is a DC offset.
    var dcOffset = 0.0
    /// Seconds of silence (under −60 dBFS) at the start and at the end.
    var leadingSilence = 0.0
    var trailingSilence = 0.0

    enum Losslessness: Equatable, Sendable {
        /// The format is lossy (mp3, AAC…): nothing to verify.
        case lossyFormat
        /// Lossless with content up to the top: genuine as far as can be told.
        case genuine
        /// Lossless file whose content stops where an encoder would cut: probably made from a lossy file.
        case suspect(cutoff: Double)
        case unknown
    }

    /// `format` is the file extension; `bitDepth` is nil for lossy files.
    func losslessness(format: String, sampleRate: Double?, bitDepth: Int?) -> Losslessness {
        let lossless = ["wav", "aif", "aiff", "flac", "caf"].contains(format.lowercased()) || (format.lowercased() == "m4a" && bitDepth != nil)
        guard lossless else { return .lossyFormat }
        guard let sampleRate, sampleRate >= 44_100 else { return .unknown }
        guard let cutoff else { return .genuine }   // no cliff: content up to the top
        return cutoff < 19_500 ? .suspect(cutoff: cutoff) : .genuine
    }

    /// What is wrong, in a few words ("Clipping (12)", "DC offset"); empty when nothing.
    var faults: [String] {
        var list: [String] = []
        if clipping > 0 { list.append(String(localized: "Clipping (\(clipping))")) }
        if abs(dcOffset) > 0.01 { list.append(String(localized: "DC offset")) }
        if leadingSilence > 2 { list.append(String(format: String(localized: "%.0f s silent at the start"), leadingSilence)) }
        if trailingSilence > 5 { list.append(String(format: String(localized: "%.0f s silent at the end"), trailingSilence)) }
        return list
    }

    /// "A minor", "F♯ major".
    var keyName: String? {
        guard let key else { return nil }
        let minor = key.hasSuffix("m")
        let root = (minor ? String(key.dropLast()) : key).replacingOccurrences(of: "#", with: "♯").replacingOccurrences(of: "b", with: "♭")
        return root + (minor ? String(localized: " minor") : String(localized: " major"))
    }

    /// The Camelot wheel position ("8A" for A minor, "8B" for C major), for mixing in key.
    var camelot: String? {
        guard let key, let pitch = MusicAnalyzer.pitchClass(of: key) else { return nil }
        let minor = key.hasSuffix("m")
        let major = minor ? (pitch + 3) % 12 : pitch
        return "\((major * 7 + 7) % 12 + 1)\(minor ? "A" : "B")"
    }
}

nonisolated enum MusicAnalyzer {
    /// Stored with each result, so a better analysis can tell which ones to redo.
    static let version = 1
    /// Coarse picture for duplicates: band energies at this many places spread over the whole file.
    static let fingerprintFrames = 128
    static let fingerprintBands = 8

    private static let fftSize = 2048
    private static let hop = 512
    private static let windowSeconds = 90.0

    struct Result: Sendable {
        let info: MusicInfo
        let fingerprint: [UInt8]
    }

    /// Reads the file: faults over all of it, tempo, key and frequency content over up to 90 seconds from a
    /// quarter of the way in, the duplicate picture over all of it. Nil when it cannot be read.
    static func analyze(url: URL) -> Result? {
        guard let file = try? AVAudioFile(forReading: url), file.length > 0 else { return nil }
        let format = file.processingFormat
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        guard rate > 0, channels > 0 else { return nil }
        let total = Int(file.length)

        // 1. The whole file once: clipping, DC, silences.
        var info = MusicInfo()
        let chunk: AVAudioFrameCount = 65_536
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return nil }
        var sum = 0.0, position = 0
        var firstLoud = -1, lastLoud = -1
        var runs = [Int](repeating: 0, count: channels)
        while file.framePosition < file.length {
            if Task.isCancelled { return nil }
            do { try file.read(into: buffer, frameCount: chunk) } catch { break }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            for channel in 0..<channels {
                let samples = UnsafeBufferPointer(start: data[channel], count: frames)
                let chunkSum = Double(vDSP.sum(samples))
                if chunkSum.isFinite { sum += chunkSum }   // a broken file has no average to speak of
                for index in 0..<frames {
                    let value = abs(samples[index])
                    if value >= 0.999 {
                        runs[channel] += 1
                        if runs[channel] == 3 { info.clipping += 1 }
                    } else {
                        runs[channel] = 0
                    }
                    if value > 0.001 {
                        if firstLoud < 0 { firstLoud = position + index }
                        lastLoud = max(lastLoud, position + index)
                    }
                }
            }
            position += frames
        }
        guard position > 0 else { return nil }
        info.dcOffset = sum / Double(position * channels)
        info.leadingSilence = firstLoud < 0 ? Double(position) / rate : Double(firstLoud) / rate
        info.trailingSilence = lastLoud < 0 ? 0 : Double(position - 1 - lastLoud) / rate

        // 2. A window of up to 90 s, mono: tempo, key, frequency content.
        let windowFrames = min(total, Int(windowSeconds * rate))
        let start = total > windowFrames ? min(total / 4, total - windowFrames) : 0
        let mono = readMono(file, from: start, count: windowFrames)
        if mono.count >= fftSize * 4 {
            let spectra = spectrogram(mono)
            if let tempo = tempo(spectra, frameRate: rate / Double(hop)) {
                info.bpm = tempo.bpm
                info.bpmConfidence = tempo.confidence
            }
            if let key = key(mono, sampleRate: rate) {
                info.key = key.name
                info.keyConfidence = key.confidence
            }
            info.cutoff = cutoff(spectra, sampleRate: rate)
        }

        // What the name says wins: a sample pack's "140 BPM D# Min" is the producer's own word.
        let named = tempoAndKey(inFileName: url.lastPathComponent)
        if let bpm = named.bpm {
            info.bpm = bpm
            info.bpmConfidence = 1
            info.bpmFromName = true
        }
        if let key = named.key {
            info.key = key
            info.keyConfidence = 1
            info.keyFromName = true
        }

        // 3. The duplicate picture.
        let picture = fingerprint(file, total: total, sampleRate: rate)
        return Result(info: info, fingerprint: picture)
    }

    // MARK: - From the name

    /// "Loop 17 - 140 BPM D# Min.wav", "hook_Close_128_Fm.wav", "Chop (97bpm) G#min" → 140 / D#m, 128 / Fm, 97 / G#m.
    static func tempoAndKey(inFileName fileName: String) -> (bpm: Double?, key: String?) {
        let stem = (fileName as NSString).deletingPathExtension
        var bpm: Double?
        if let range = stem.range(of: #"(\d{2,3})\s?-?[Bb][Pp][Mm]"#, options: .regularExpression) {
            bpm = Double(stem[range].filter(\.isNumber))
        } else if let range = stem.range(of: #"(?<=[_ ])\d{2,3}(?=[_ ])"#, options: .regularExpression) {
            bpm = Double(stem[range])
        }
        if let value = bpm, !(50...250).contains(value) { bpm = nil }
        var key: String?
        let pattern = #"(?<![A-Za-z])([A-G])(#|b|♯|♭)?\s?(Minor|Major|Min|Maj|min|maj|m)?(?=[ _\-.)]|$)"#
        if let range = stem.range(of: pattern, options: .regularExpression) {
            let text = String(stem[range])
            var root = String(text.prefix(1))
            var rest = text.dropFirst()
            if let accidental = rest.first, "#b♯♭".contains(accidental) {
                root += accidental == "♯" ? "#" : accidental == "♭" ? "b" : String(accidental)
                rest = rest.dropFirst()
            }
            let mode = rest.trimmingCharacters(in: .whitespaces).lowercased()
            // a lone capital letter is too often a take ("Door_A") to be read as a key
            if let pitch = pitchClass(of: root), !(mode.isEmpty && root.count == 1 && bpm == nil) {
                key = names[pitch] + (mode.hasPrefix("m") && mode != "maj" && mode != "major" ? "m" : "")
            }
        }
        return (bpm, key)
    }

    // MARK: - Reading

    private static func readMono(_ file: AVAudioFile, from start: Int, count: Int) -> [Float] {
        let format = file.processingFormat
        let channels = Int(format.channelCount)
        guard count > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536) else { return [] }
        file.framePosition = AVAudioFramePosition(start)
        var mono = [Float]()
        mono.reserveCapacity(count)
        while mono.count < count {
            let want = AVAudioFrameCount(min(65_536, count - mono.count))
            guard (try? file.read(into: buffer, frameCount: want)) != nil, buffer.frameLength > 0,
                  let data = buffer.floatChannelData else { break }
            let frames = Int(buffer.frameLength)
            var mix = [Float](repeating: 0, count: frames)
            for channel in 0..<channels { vDSP.add(mix, UnsafeBufferPointer(start: data[channel], count: frames), result: &mix) }
            vDSP.multiply(1 / Float(channels), mix, result: &mix)
            // Samples that are not numbers, infinite or far over full scale (a broken float file) count as silence: one
            // of them would spread to every spectrum it is part of.
            if !(vDSP.sumOfSquares(mix) < 1e9) {
                for index in mix.indices where !(abs(mix[index]) <= 1_000) { mix[index] = 0 }
            }
            mono.append(contentsOf: mix)
        }
        return mono
    }

    // MARK: - Spectrum

    /// Magnitude spectra (fftSize/2 bins each), one every `hop` samples.
    private static func spectrogram(_ mono: [Float]) -> [[Float]] {
        let half = fftSize / 2
        let log2n = vDSP_Length(log2(Float(fftSize)))
        guard let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: fftSize)
        vDSP_hann_window(&window, vDSP_Length(fftSize), Int32(vDSP_HANN_NORM))
        var frames: [[Float]] = []
        var real = [Float](repeating: 0, count: half), imaginary = [Float](repeating: 0, count: half)
        var windowed = [Float](repeating: 0, count: fftSize)
        var start = 0
        while start + fftSize <= mono.count {
            mono.withUnsafeBufferPointer { pointer in
                vDSP_vmul(pointer.baseAddress! + start, 1, window, 1, &windowed, 1, vDSP_Length(fftSize))
            }
            var magnitudes = [Float](repeating: 0, count: half)
            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    windowed.withUnsafeBufferPointer {
                        $0.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(half))
                }
            }
            frames.append(magnitudes)
            start += hop
        }
        return frames
    }

    // MARK: - Tempo

    /// The beat from the autocorrelation of spectral flux (how much new energy each frame brings), weighted
    /// towards 125 BPM, with support from the bar-level repeats, and folded into 85–175.
    static func tempo(_ spectra: [[Float]], frameRate: Double) -> (bpm: Double, confidence: Double)? {
        guard spectra.count > 64 else { return nil }
        var flux = [Float](repeating: 0, count: spectra.count)
        var previous = spectra[0].map { log1p(100 * $0) }
        for index in 1..<spectra.count {
            let current = spectra[index].map { log1p(100 * $0) }
            var rise: Float = 0
            for bin in 0..<current.count { rise += max(0, current[bin] - previous[bin]) }
            flux[index] = rise
            previous = current
        }
        let mean = vDSP.mean(flux)
        flux = flux.map { $0 - mean }
        func autocorrelation(_ lag: Int) -> Double {
            guard lag > 0, lag < flux.count else { return 0 }
            var total: Float = 0
            vDSP_dotpr(flux, 1, Array(flux[lag...]), 1, &total, vDSP_Length(flux.count - lag))
            return Double(total) / Double(flux.count - lag)
        }
        var energy: Float = 0
        vDSP_dotpr(flux, 1, flux, 1, &energy, vDSP_Length(flux.count))
        let zero = max(Double(energy) / Double(flux.count), 1e-12)
        var best = (bpm: 0.0, score: -Double.infinity, value: 0.0)
        for step in 0...280 {   // 60...200 BPM in half steps
            let bpm = 60 + Double(step) * 0.5
            let lag = frameRate * 60 / bpm
            func at(_ lag: Double) -> Double {
                let low = Int(lag), fraction = lag - Double(low)
                return autocorrelation(low) * (1 - fraction) + autocorrelation(low + 1) * fraction
            }
            // the beat, with support from the bar-level repeat (two and four beats later)
            let value = at(lag)
            let support = value + 0.5 * at(2 * lag) + 0.25 * at(4 * lag)
            let prior = exp(-0.5 * pow(log2(bpm / 125) / 1.3, 2))
            if support * prior > best.score { best = (bpm, support * prior, value) }
        }
        guard best.score > 0 else { return nil }
        var bpm = best.bpm
        while bpm < 85 { bpm *= 2 }
        while bpm > 175 { bpm /= 2 }
        // how strongly the flux repeats at that beat, against its own energy
        let confidence = min(max(best.value / zero, 0), 1)
        return ((bpm * 2).rounded() / 2, confidence)
    }

    // MARK: - Key

    static let names = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
    // Krumhansl–Kessler profiles (on 60 named loops of the library they matched better than Sha'ath's).
    private static let majorProfile: [Double] = [6.35, 2.23, 3.48, 2.33, 4.38, 4.09, 2.52, 5.19, 2.39, 3.66, 2.29, 2.88]
    private static let minorProfile: [Double] = [6.33, 2.68, 3.52, 5.38, 2.60, 3.53, 2.54, 4.75, 3.98, 2.69, 3.34, 3.17]

    /// "Am" up 2 semitones is "Bm".
    static func transpose(_ key: String, by semitones: Int) -> String {
        guard let pitch = pitchClass(of: key) else { return key }
        return names[((pitch + semitones) % 12 + 12) % 12] + (key.hasSuffix("m") ? "m" : "")
    }

    static func pitchClass(of key: String) -> Int? {
        let root = key.hasSuffix("m") ? String(key.dropLast()) : key
        return names.firstIndex(of: root) ?? ["Db": 1, "D#": 3, "Gb": 6, "G#": 8, "A#": 10][root]
    }

    /// The key whose profile best matches the average chroma (energy per pitch class, 60 Hz–2.5 kHz), from spectra
    /// fine enough (8192 points) to tell semitones apart down low. Each bin's energy is shared between the two
    /// nearest pitch classes; each frame counts the same, quiet ones not at all.
    static func key(_ mono: [Float], sampleRate: Double) -> (name: String, confidence: Double)? {
        let size = 8_192, half = size / 2
        guard mono.count >= size, let setup = vDSP_create_fftsetup(13, FFTRadix(kFFTRadix2)) else { return nil }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        let binWidth = sampleRate / Double(size)
        // for each bin: the lower pitch class and the share that goes to the next one up
        var lower = [Int](repeating: -1, count: half), share = [Double](repeating: 0, count: half)
        for bin in 1..<half {
            let frequency = Double(bin) * binWidth
            guard frequency >= 60, frequency <= 2_500 else { continue }
            let midi = 69 + 12 * log2(frequency / 440)
            lower[bin] = ((Int(midi.rounded(.down)) % 12) + 12) % 12
            share[bin] = midi - midi.rounded(.down)
        }
        var frames: [[Double]] = []
        var real = [Float](repeating: 0, count: half), imaginary = [Float](repeating: 0, count: half)
        var power = [Float](repeating: 0, count: half), windowed = [Float](repeating: 0, count: size)
        var start = 0
        while start + size <= mono.count {
            mono.withUnsafeBufferPointer { vDSP_vmul($0.baseAddress! + start, 1, window, 1, &windowed, 1, vDSP_Length(size)) }
            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    windowed.withUnsafeBufferPointer {
                        $0.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half)) }
                    }
                    vDSP_fft_zrip(setup, &split, 1, 13, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &power, 1, vDSP_Length(half))
                }
            }
            var local = [Double](repeating: 0, count: 12)
            for bin in 1..<half where lower[bin] >= 0 {
                let energy = Double(power[bin])
                local[lower[bin]] += energy * (1 - share[bin])
                local[(lower[bin] + 1) % 12] += energy * share[bin]
            }
            frames.append(local)
            start += size / 2
        }
        let totals = frames.map { $0.reduce(0, +) }
        let loudest = totals.max() ?? 0
        guard loudest > 0 else { return nil }
        var chroma = [Double](repeating: 0, count: 12)
        for (index, frame) in frames.enumerated() where totals[index] > loudest * 0.02 {
            for pitch in 0..<12 { chroma[pitch] += frame[pitch] / totals[index] }
        }
        func correlation(_ a: [Double], _ b: [Double]) -> Double {
            let meanA = a.reduce(0, +) / 12, meanB = b.reduce(0, +) / 12
            var top = 0.0, left = 0.0, right = 0.0
            for index in 0..<12 {
                top += (a[index] - meanA) * (b[index] - meanB)
                left += pow(a[index] - meanA, 2)
                right += pow(b[index] - meanB, 2)
            }
            return left > 0 && right > 0 ? top / sqrt(left * right) : 0
        }
        var results: [(name: String, score: Double)] = []
        for root in 0..<12 {
            let rotated = (0..<12).map { chroma[($0 + root) % 12] }
            results.append((names[root], correlation(rotated, majorProfile)))
            results.append((names[root] + "m", correlation(rotated, minorProfile)))
        }
        results.sort { $0.score > $1.score }
        let confidence = min(max((results[0].score - results[1].score) * 5, 0), 1) * max(results[0].score, 0)
        return (results[0].name, confidence)
    }

    // MARK: - Frequency content

    /// Where an encoder's low-pass shows: a cliff of at least 15 dB within 1 kHz above 8 kHz, after which the
    /// level stays at least 10 dB lower up to the top. Nil when there is no such cliff (content goes up to the
    /// top), from the louder frames only.
    static func cutoff(_ spectra: [[Float]], sampleRate: Double) -> Double? {
        guard let bins = spectra.first?.count, bins > 8 else { return nil }
        let energies = spectra.map { vDSP.sum($0) }
        let loudest = energies.max() ?? 0
        let used = spectra.indices.filter { energies[$0] > loudest * 0.05 }
        guard !used.isEmpty else { return nil }
        var average = [Float](repeating: 0, count: bins)
        for index in used { vDSP.add(average, vDSP.multiply(spectra[index], spectra[index]), result: &average) }
        let binWidth = sampleRate / Double(bins * 2)
        // 250 Hz bands from 8 kHz to the top
        let bandWidth = 250.0
        var levels: [Double] = []
        var frequency = 8_000.0
        while frequency + bandWidth < sampleRate / 2 - bandWidth {
            let first = Int(frequency / binWidth), last = max(Int((frequency + bandWidth) / binWidth), first + 1)
            let power = average[first..<min(last, bins)].reduce(0, +) / Float(max(last - first, 1)) / Float(used.count)
            levels.append(10 * log10(max(Double(power), 1e-20)))
            frequency += bandWidth
        }
        guard levels.count > 8 else { return nil }
        var best: (band: Int, drop: Double)?
        for band in 0..<(levels.count - 4) {
            let drop = levels[band] - levels[(band + 2)...(band + 4)].max()!
            let after = levels[(band + 4)...].max()!
            guard drop >= 15, after < levels[band] - 10 else { continue }
            if best == nil || drop > best!.drop { best = (band, drop) }
        }
        guard let best else { return nil }
        return 8_000 + Double(best.band + 1) * bandWidth
    }

    // MARK: - Duplicates

    /// Band energies (8 bands, 100 Hz–8 kHz, in dB as 0...255) at 128 places spread over the file, mono. Two
    /// encodings of the same track give nearly the same picture.
    static func fingerprint(_ file: AVAudioFile, total: Int, sampleRate: Double) -> [UInt8] {
        let size = 4_096, half = size / 2
        let log2n = vDSP_Length(log2(Float(size)))
        guard total > size, let setup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else { return [] }
        defer { vDSP_destroy_fftsetup(setup) }
        var window = [Float](repeating: 0, count: size)
        vDSP_hann_window(&window, vDSP_Length(size), Int32(vDSP_HANN_NORM))
        let binWidth = sampleRate / Double(size)
        let edges = (0...fingerprintBands).map { 100 * pow(80, Double($0) / Double(fingerprintBands)) }   // 100 Hz…8 kHz
        var picture: [UInt8] = []
        picture.reserveCapacity(fingerprintFrames * fingerprintBands)
        var real = [Float](repeating: 0, count: half), imaginary = [Float](repeating: 0, count: half)
        var magnitudes = [Float](repeating: 0, count: half)
        for frame in 0..<fingerprintFrames {
            let start = Int(Double(total - size) * (0.01 + 0.98 * Double(frame) / Double(fingerprintFrames - 1)))
            var samples = readMono(file, from: start, count: size)
            if samples.count < size { samples += [Float](repeating: 0, count: size - samples.count) }
            vDSP.multiply(samples, window, result: &samples)
            real.withUnsafeMutableBufferPointer { realPointer in
                imaginary.withUnsafeMutableBufferPointer { imaginaryPointer in
                    var split = DSPSplitComplex(realp: realPointer.baseAddress!, imagp: imaginaryPointer.baseAddress!)
                    samples.withUnsafeBufferPointer {
                        $0.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) {
                            vDSP_ctoz($0, 2, &split, 1, vDSP_Length(half))
                        }
                    }
                    vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                    vDSP_zvmags(&split, 1, &magnitudes, 1, vDSP_Length(half))
                }
            }
            for band in 0..<fingerprintBands {
                let first = max(Int(edges[band] / binWidth), 1)
                // A band that starts above the file's Nyquist frequency (an 8 kHz file has nothing over 4 kHz) is silent.
                guard first < half else {
                    picture.append(0)
                    continue
                }
                let last = min(max(Int(edges[band + 1] / binWidth), first + 1), half)
                let energy = magnitudes[first..<last].reduce(0, +)
                let decibels = 10 * log10(max(Double(energy), 1e-12))
                picture.append(UInt8(min(max((decibels + 40) * 2, 0), 255)))
            }
        }
        return picture
    }

    /// How alike two pictures are (Pearson correlation, −1...1).
    static func similarity(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        let x = a.map(Double.init), y = b.map(Double.init)
        let meanX = x.reduce(0, +) / Double(x.count), meanY = y.reduce(0, +) / Double(y.count)
        var top = 0.0, left = 0.0, right = 0.0
        for index in x.indices {
            top += (x[index] - meanX) * (y[index] - meanY)
            left += pow(x[index] - meanX, 2)
            right += pow(y[index] - meanY, 2)
        }
        return left > 0 && right > 0 ? top / sqrt(left * right) : 0
    }

    /// From this similarity up, two files of nearly the same length hold the same audio.
    static let duplicateThreshold = 0.97
}
