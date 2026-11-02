import Accelerate
import AVFoundation
import Foundation

/// How a list of sounds is exported to a folder. The originals are never changed: they are copied,
/// or new files are written next to nothing but the destination.
nonisolated enum ExportMode: String, CaseIterable, Identifiable, Sendable {
    /// Byte-for-byte copies.
    case originals
    /// New WAV files at the same loudness (the target LUFS), never above -1 dBTP.
    case matchLoudness
    /// New WAV files with the peak at -1 dBFS.
    case normalize
    /// New files as the sound is (with its edit, in the chosen format), the level unchanged.
    case asItIs

    var id: String { rawValue }

    var title: String {
        switch self {
        case .originals: return String(localized: "Copy the original files")
        case .matchLoudness: return String(localized: "Render at the same loudness")
        case .normalize: return String(localized: "Render normalized to −1 dBFS")
        case .asItIs: return String(localized: "Render as it is (with its edit)")
        }
    }
}

/// The file format of rendered exports: what macOS writes by itself.
nonisolated enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case wav, aiff, caf, aac, alac

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wav: return String(localized: "WAV, 24-bit")
        case .aiff: return String(localized: "AIFF, 24-bit")
        case .caf: return String(localized: "CAF, 32-bit float")
        case .aac: return String(localized: "AAC, 256 kbit/s")
        case .alac: return String(localized: "Apple Lossless (ALAC)")
        }
    }

    var fileExtension: String {
        switch self {
        case .wav: return "wav"
        case .aiff: return "aif"
        case .caf: return "caf"
        case .aac, .alac: return "m4a"
        }
    }

    func settings(sampleRate: Double, channels: Int) -> [String: Any] {
        var settings: [String: Any] = [AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: channels]
        switch self {
        case .wav, .aiff:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 24
            settings[AVLinearPCMIsFloatKey] = false
            settings[AVLinearPCMIsBigEndianKey] = self == .aiff
        case .caf:
            settings[AVFormatIDKey] = kAudioFormatLinearPCM
            settings[AVLinearPCMBitDepthKey] = 32
            settings[AVLinearPCMIsFloatKey] = true
            settings[AVLinearPCMIsBigEndianKey] = false
        case .aac:
            settings[AVFormatIDKey] = kAudioFormatMPEG4AAC
            settings[AVEncoderBitRateKey] = 256_000
        case .alac:
            settings[AVFormatIDKey] = kAudioFormatAppleLossless
            settings[AVEncoderBitDepthHintKey] = 24
        }
        return settings
    }
}

nonisolated enum Exporter {
    struct Item: Sendable {
        let url: URL
        /// The name to give the rendered file (without extension); the file's own when nil.
        var name: String? = nil
        /// What the analysis knows; measured during the export when missing.
        let loudness: Double?
        let truePeak: Double?
        let samplePeak: Double?
    }

    struct Summary: Sendable {
        var written = 0
        var failed: [String] = []
    }

    /// Highest true peak a rendered file may reach.
    static let peakCeiling = -1.0

    @concurrent
    static func export(
        _ items: [Item], to folder: URL, mode: ExportMode, targetLoudness: Double, mono: Bool, extraGainDB: Double = 0,
        format: ExportFormat = .wav, onProgress: @Sendable (Int) -> Void = { _ in }
    ) async -> Summary {
        var summary = Summary()
        var used = Set<String>()
        for item in items {
            if Task.isCancelled { break }
            let ok: Bool
            switch mode {
            case .originals:
                let destination = uniqueURL(in: folder, name: item.url.lastPathComponent, used: &used)
                ok = (try? FileManager.default.copyItem(at: item.url, to: destination)) != nil
            case .matchLoudness, .normalize, .asItIs:
                let name = (item.name ?? item.url.deletingPathExtension().lastPathComponent) + "." + format.fileExtension
                let destination = uniqueURL(in: folder, name: name, used: &used)
                var gain = mode == .asItIs ? 0 : gainDecibels(for: item, mode: mode, target: targetLoudness)
                if mono, mode != .asItIs, let mixedPeak = monoPeak(item.url), mixedPeak > LoudnessMeter.silence {
                    // Summing correlated channels raises the peak by up to 3 dB: the ceiling applies to the mix.
                    gain = mode == .normalize ? peakCeiling - mixedPeak : min(gain, peakCeiling - 0.5 - mixedPeak)
                }
                // the master, when the user chose to apply it, comes on top (samples are clipped at full scale)
                ok = render(item.url, to: destination, gainDecibels: gain + extraGainDB, mono: mono, format: format)
            }
            if ok { summary.written += 1 } else { summary.failed.append(item.url.lastPathComponent) }
            onProgress(summary.written + summary.failed.count)
        }
        return summary
    }

    /// The gain that reaches the target, held back so the result stays under the ceiling.
    static func gainDecibels(for item: Item, mode: ExportMode, target: Double) -> Double {
        var loudness = item.loudness, truePeak = item.truePeak, samplePeak = item.samplePeak
        if (mode == .matchLoudness && loudness == nil) || (mode == .normalize && samplePeak == nil) {
            let measured = LoudnessAnalyzer.measure(url: item.url)
            loudness = loudness ?? measured?.integrated
            truePeak = truePeak ?? measured?.truePeak
            samplePeak = samplePeak ?? measured?.samplePeak
        }
        switch mode {
        case .originals, .asItIs: return 0
        case .normalize:
            guard let samplePeak, samplePeak > LoudnessMeter.silence else { return 0 }
            return peakCeiling - samplePeak
        case .matchLoudness:
            guard let loudness else { return 0 }   // silence stays silence
            var gain = target - loudness
            if let truePeak, truePeak > LoudnessMeter.silence { gain = min(gain, peakCeiling - truePeak) }
            return gain
        }
    }

    /// dBFS peak of the file summed to mono the way `render` sums it; nil when it cannot be read.
    static func monoPeak(_ source: URL) -> Double? {
        guard let input = try? AVAudioFile(forReading: source), input.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 65_536) else { return nil }
        let channels = Int(input.processingFormat.channelCount)
        var peak: Float = 0
        var mix = [Float](repeating: 0, count: 65_536)
        while input.framePosition < input.length {
            do { try input.read(into: buffer, frameCount: 65_536) } catch { break }
            let frames = Int(buffer.frameLength)
            guard frames > 0, let data = buffer.floatChannelData else { break }
            vDSP_vclr(&mix, 1, vDSP_Length(frames))
            for channel in 0..<channels { vDSP_vadd(mix, 1, data[channel], 1, &mix, 1, vDSP_Length(frames)) }
            var top: Float = 0
            vDSP_maxmgv(mix, 1, &top, vDSP_Length(frames))
            peak = max(peak, top / Float(channels).squareRoot())
        }
        return peak > 0 ? 20 * log10(Double(peak)) : LoudnessMeter.silence
    }

    /// Writes a 24-bit WAV of the file with the gain applied (and summed to mono when asked).
    static func render(_ source: URL, to destination: URL, gainDecibels: Double, mono: Bool, format fileFormat: ExportFormat = .wav) -> Bool {
        guard let input = try? AVAudioFile(forReading: source), input.length > 0 else { return false }
        let format = input.processingFormat
        let channels = Int(format.channelCount)
        let outChannels = mono ? 1 : channels
        let settings = fileFormat.settings(sampleRate: format.sampleRate, channels: outChannels)
        guard let output = try? AVAudioFile(forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false),
              let inBuffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536),
              let outBuffer = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 65_536) else {
            try? FileManager.default.removeItem(at: destination)
            return false
        }
        let gain = Float(pow(10, gainDecibels / 20))
        while input.framePosition < input.length {
            if Task.isCancelled { break }
            do { try input.read(into: inBuffer, frameCount: 65_536) } catch { break }
            let frames = Int(inBuffer.frameLength)
            guard frames > 0, let source = inBuffer.floatChannelData, let target = outBuffer.floatChannelData else { break }
            outBuffer.frameLength = AVAudioFrameCount(frames)
            if mono {
                // equal-power sum: a centred stereo sound keeps its loudness
                let scale = gain / Float(channels).squareRoot()
                vDSP_vclr(target[0], 1, vDSP_Length(frames))
                for channel in 0..<channels { vDSP_vadd(target[0], 1, source[channel], 1, target[0], 1, vDSP_Length(frames)) }
                var factor = scale
                vDSP_vsmul(target[0], 1, &factor, target[0], 1, vDSP_Length(frames))
            } else {
                var factor = gain
                for channel in 0..<channels { vDSP_vsmul(source[channel], 1, &factor, target[channel], 1, vDSP_Length(frames)) }
            }
            var low: Float = -1, high: Float = 1
            for channel in 0..<outChannels { vDSP_vclip(target[channel], 1, &low, &high, target[channel], 1, vDSP_Length(frames)) }
            do { try output.write(from: outBuffer) } catch {
                try? FileManager.default.removeItem(at: destination)
                return false
            }
        }
        return true
    }

    /// "Door.wav", then "Door 2.wav", … so nothing in the folder is overwritten.
    static func uniqueURL(in folder: URL, name: String, used: inout Set<String>) -> URL {
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = name
        var number = 2
        while used.contains(candidate.lowercased()) || FileManager.default.fileExists(atPath: folder.appendingPathComponent(candidate).path) {
            candidate = ext.isEmpty ? "\(base) \(number)" : "\(base) \(number).\(ext)"
            number += 1
        }
        used.insert(candidate.lowercased())
        return folder.appendingPathComponent(candidate)
    }
}
