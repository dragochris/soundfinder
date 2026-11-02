import AVFoundation
import Foundation

/// Non-destructive edits applied when playing, showing or exporting a sound.
/// The original file is never written to: edits always produce a new file.
nonisolated struct EditOptions: Hashable, Sendable {
    var reversed = false
    var normalized = false
    var mono = false
    /// A fixed gain on top (Match Loudness), in dB.
    var gainDB = 0.0

    var isDefault: Bool { !reversed && !normalized && !mono && gainDB == 0 }

    /// Short text for file names, e.g. "reversed, normalized".
    var label: String {
        [reversed ? "reversed" : nil, normalized ? "normalized" : nil, mono ? "mono" : nil,
         gainDB == 0 ? nil : String(format: "%+.1f dB", gainDB)]
            .compactMap { $0 }.joined(separator: ", ")
    }
}

nonisolated enum AudioProcessorError: LocalizedError {
    case unreadable
    case tooLong
    case emptyRegion

    var errorDescription: String? {
        switch self {
        case .unreadable: return String(localized: "The audio file could not be read.")
        case .tooLong: return String(localized: "Editing is limited to sounds shorter than 5 minutes.")
        case .emptyRegion: return String(localized: "The selection is empty.")
        }
    }
}

nonisolated enum AudioProcessor {
    static let maxSeconds = 300.0
    /// Normalize to -1 dBFS peak.
    static let normalizeTarget: Float = 0.891

    /// Renders the sound with `options` applied, optionally keeping only `region` (seconds of the
    /// processed signal), as a 24-bit WAV at `destination`. Runs off the main actor.
    @concurrent
    static func render(
        source: URL, options: EditOptions, region: ClosedRange<Double>?, to destination: URL
    ) async throws {
        try renderSync(source: source, options: options, region: region, to: destination)
    }

    static func renderSync(
        source: URL, options: EditOptions, region: ClosedRange<Double>?, to destination: URL
    ) throws {
        guard let input = try? AVAudioFile(forReading: source), input.length > 0 else {
            throw AudioProcessorError.unreadable
        }
        let format = input.processingFormat
        let rate = format.sampleRate
        let total = Int(input.length)
        guard Double(total) / rate <= maxSeconds else { throw AudioProcessorError.tooLong }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(total)),
              (try? input.read(into: buffer)) != nil, let data = buffer.floatChannelData else {
            throw AudioProcessorError.unreadable
        }
        let frames = Int(buffer.frameLength)
        var channels = (0..<Int(format.channelCount)).map {
            Array(UnsafeBufferPointer(start: data[$0], count: frames))
        }

        if options.mono, channels.count > 1 {
            var mixed = [Float](repeating: 0, count: frames)
            for channel in channels { for index in 0..<frames { mixed[index] += channel[index] } }
            let scale = 1 / Float(channels.count)
            channels = [mixed.map { $0 * scale }]
        }
        if options.reversed {
            for index in channels.indices { channels[index].reverse() }
        }
        if options.normalized {
            var peak: Float = 0
            for channel in channels { for value in channel { peak = max(peak, abs(value)) } }
            if peak > 1e-6 {
                let gain = normalizeTarget / peak
                for index in channels.indices { channels[index] = channels[index].map { $0 * gain } }
            }
        }
        if options.gainDB != 0 {
            let gain = Float(pow(10, options.gainDB / 20))
            for index in channels.indices { channels[index] = channels[index].map { max(-1, min(1, $0 * gain)) } }
        }

        var lower = 0, upper = frames
        if let region {
            lower = min(max(Int((region.lowerBound * rate).rounded()), 0), frames)
            upper = min(max(Int((region.upperBound * rate).rounded()), 0), frames)
            guard upper > lower else { throw AudioProcessorError.emptyRegion }
        }

        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: destination)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: channels.count,
            AVLinearPCMBitDepthKey: 24,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let output = try AVAudioFile(
            forWriting: destination, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let chunk = 32_768
        guard let out = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: AVAudioFrameCount(chunk)),
              let outData = out.floatChannelData else { throw AudioProcessorError.unreadable }

        var position = lower
        while position < upper {
            if Task.isCancelled { throw CancellationError() }
            let count = min(chunk, upper - position)
            for (index, channel) in channels.enumerated() {
                for frame in 0..<count { outData[index][frame] = channel[position + frame] }
            }
            out.frameLength = AVAudioFrameCount(count)
            try output.write(from: out)
            position += count
        }
    }
}

nonisolated extension AudioProcessor {
    /// How much of each channel goes to the left (0) and right (1) side when a surround file is folded
    /// down to stereo. Order assumed: L R C LFE Ls Rs (Lb Rb); the LFE is left out.
    static func downmixWeights(channels: Int) -> [(left: Float, right: Float)] {
        let centre: Float = 0.7071
        var weights = [(left: Float, right: Float)](repeating: (0, 0), count: channels)
        for channel in 0..<channels {
            switch (channels, channel) {
            case (_, 0): weights[channel] = (1, 0)
            case (_, 1): weights[channel] = (0, 1)
            case (3, 2), (5, 2), (6, 2), (7, 2), (8, 2): weights[channel] = (centre, centre)
            case (6, 3), (7, 3), (8, 3): weights[channel] = (0, 0)   // LFE
            case (4, 2), (5, 3), (6, 4), (7, 4), (8, 4), (8, 6): weights[channel] = (centre, 0)
            case (4, 3), (5, 4), (6, 5), (7, 5), (8, 5), (8, 7): weights[channel] = (0, centre)
            case (7, 6): weights[channel] = (0.5, 0.5)
            default: weights[channel] = channel % 2 == 0 ? (1, 0) : (0, 1)
            }
        }
        // Keep the sum from growing with the number of channels.
        let total = weights.reduce(Float(0)) { $0 + max($1.left, $1.right) }
        let scale = 1 / max(total, 1).squareRoot()
        return weights.map { ($0.left * scale, $0.right * scale) }
    }

    /// Folds a file with more than two channels down to a stereo 32-bit float WAV, in chunks, so
    /// any length works. The player plays this copy: the mixers cannot place unlabelled surround channels.
    static func downmixToStereo(source: URL, destination: URL, weights given: [(left: Float, right: Float)]? = nil) throws {
        guard let input = try? AVAudioFile(forReading: source), input.length > 0 else {
            throw AudioProcessorError.unreadable
        }
        let format = input.processingFormat
        let channels = Int(format.channelCount)
        let weights = given.flatMap { $0.count == channels ? $0 : nil } ?? downmixWeights(channels: channels)

        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let partial = destination.appendingPathExtension("part")
        try? FileManager.default.removeItem(at: partial)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
        ]
        do {
            let output = try AVAudioFile(forWriting: partial, settings: settings)
            let chunk: AVAudioFrameCount = 32_768
            guard let read = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
                  let write = AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: chunk),
                  let writeData = write.floatChannelData else { throw AudioProcessorError.unreadable }
            while input.framePosition < input.length {
                if Task.isCancelled { throw CancellationError() }
                try input.read(into: read, frameCount: chunk)
                let frames = Int(read.frameLength)
                guard frames > 0, let readData = read.floatChannelData else { break }
                for frame in 0..<frames {
                    var left: Float = 0, right: Float = 0
                    for channel in 0..<channels {
                        let value = readData[channel][frame]
                        left += value * weights[channel].left
                        right += value * weights[channel].right
                    }
                    writeData[0][frame] = left
                    writeData[1][frame] = right
                }
                write.frameLength = AVAudioFrameCount(frames)
                try output.write(from: write)
            }
        } catch {
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        // The file only gets its final name once it is complete, so a half-written copy is never played.
        try? FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: partial, to: destination)
    }

    @concurrent
    static func downmix(source: URL, to destination: URL) async throws {
        try downmixToStereo(source: source, destination: destination)
    }
}

/// Where rendered copies live: a temporary folder, cleaned of old files at launch.
nonisolated enum ProcessedFiles {
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("SoundFinderProcessed", isDirectory: true)
    }

    static func removeOldFiles(olderThan age: TimeInterval = 24 * 3600) {
        let fileManager = FileManager.default
        guard let items = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        for item in items {
            let modified = (try? item.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let modified, Date().timeIntervalSince(modified) > age {
                try? fileManager.removeItem(at: item)
            }
        }
    }

    /// A stable location for this sound/edits/region, named after the sound so a DAW shows a
    /// sensible clip name. A changed source file gets a new folder.
    static func destination(source: URL, options: EditOptions, region: ClosedRange<Double>?) -> URL {
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        let regionText = region.map { String(format: "%.3f-%.3f", $0.lowerBound, $0.upperBound) } ?? "all"
        let key = "\(source.path)|\(modified)|\(size)|\(options.label)|\(regionText)"

        var parts = [options.label].filter { !$0.isEmpty }
        if let region { parts.append(String(format: "%.2f–%.2f s", region.lowerBound, region.upperBound)) }
        let suffix = parts.isEmpty ? "" : " (" + parts.joined(separator: ", ") + ")"
        let stem = source.deletingPathExtension().lastPathComponent
        return directory
            .appendingPathComponent(fnv1a(key), isDirectory: true)
            .appendingPathComponent(stem + suffix + ".wav")
    }

    /// Where the stereo fold-down of a surround file is kept (a changed source gets a new folder). `variant` tells
    /// a mixdown of the user's own or a binaural render apart from the standard fold-down.
    static func downmixDestination(source: URL, variant: String = "", suffix: String = "stereo") -> URL {
        let attributes = try? FileManager.default.attributesOfItem(atPath: source.path)
        let modified = (attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        return directory
            .appendingPathComponent(fnv1a("\(source.path)|\(modified)|\(size)|stereo-downmix\(variant)"), isDirectory: true)
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent + " (\(suffix)).wav")
    }

    /// FNV-1a: a hash that stays the same between launches (unlike Swift's `hashValue`).
    private static func fnv1a(_ text: String) -> String {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return String(hash, radix: 16)
    }
}
