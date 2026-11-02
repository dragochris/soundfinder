import CryptoKit
import Foundation

/// A small overview of a file's waveform: per-channel peaks over a fixed number of buckets.
nonisolated struct PreviewPeaks: Equatable, Sendable {
    let sampleRate: Double
    let totalFrames: Int
    /// `[channel][bucket]`, -1...1.
    let minimums: [[Float]]
    let maximums: [[Float]]

    var channelCount: Int { minimums.count }
    var bucketCount: Int { minimums.first?.count ?? 0 }

    /// As the player's waveform data, so it can be drawn before the full-resolution peaks are loaded.
    var waveform: WaveformData {
        var peak: Float = 0
        for channel in 0..<channelCount {
            peak = max(peak, -(minimums[channel].min() ?? 0), maximums[channel].max() ?? 0)
        }
        return WaveformData(
            sampleRate: sampleRate, totalFrames: totalFrames, channelCount: channelCount,
            firstFrame: 0, coveredFrames: totalFrames, minimums: minimums, maximums: maximums, peak: peak)
    }

    /// Reduces full-resolution peaks to an overview (the player stores what it loaded this way).
    init(_ data: WaveformData, buckets: Int = PreviewCache.buckets) {
        let count = max(1, min(buckets, data.bucketCount))
        var lows = [[Float]](), highs = [[Float]]()
        for channel in 0..<data.channelCount {
            let columns = data.columns(start: 0, end: data.duration, count: count, channel: channel)
            lows.append(columns.minimums.map { $0.isNaN ? 0 : $0 })
            highs.append(columns.maximums.map { $0.isNaN ? 0 : $0 })
        }
        self.init(sampleRate: data.sampleRate, totalFrames: data.totalFrames, minimums: lows, maximums: highs)
    }

    init(sampleRate: Double, totalFrames: Int, minimums: [[Float]], maximums: [[Float]]) {
        self.sampleRate = sampleRate
        self.totalFrames = totalFrames
        self.minimums = minimums
        self.maximums = maximums
    }
}

/// Overview peaks on disk, so the player and the waveform column show a sound at once. Stored by
/// content (the fingerprint) when it is known, so a moved file keeps its preview. Only a cache: it can
/// be deleted at any time and is rebuilt when a sound is analysed or played.
nonisolated enum PreviewCache {
    static let buckets = 1_024
    private static let magic: [UInt8] = Array("SFPK".utf8)
    private static let formatVersion: UInt8 = 1
    /// Files with more channels are kept with their first eight.
    private static let maxChannels = 8

    /// Tests and throw-away catalogues set their own folder.
    nonisolated(unsafe) static var directoryOverride: URL?

    static var directory: URL {
        if let directoryOverride { return directoryOverride }
        if let custom = ProcessInfo.processInfo.environment["SOUNDFINDER_DATA_DIR"], !custom.isEmpty {
            return URL(fileURLWithPath: custom).appendingPathComponent("Previews", isDirectory: true)
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return caches.appendingPathComponent("SoundFinder/Previews", isDirectory: true)
    }

    /// The fingerprint when there is one; otherwise path and modification date.
    static func key(fingerprint: String, path: String, modified: Double) -> String {
        let source = fingerprint.isEmpty ? "\(path)|\(modified)" : fingerprint
        return SHA256.hash(data: Data(source.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    static func key(for sound: Sound) -> String {
        key(fingerprint: sound.fingerprint, path: sound.path, modified: sound.modified.timeIntervalSince1970)
    }

    private static func url(for key: String) -> URL {
        directory.appendingPathComponent(String(key.prefix(2)), isDirectory: true).appendingPathComponent(key + ".peaks")
    }

    static func store(_ peaks: PreviewPeaks, key: String) {
        let channels = min(peaks.channelCount, maxChannels)
        guard channels > 0, peaks.bucketCount > 0 else { return }
        var data = Data(magic)
        data.append(formatVersion)
        data.append(UInt8(channels))
        withUnsafeBytes(of: UInt32(peaks.bucketCount).littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: peaks.sampleRate.bitPattern.littleEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt64(peaks.totalFrames).littleEndian) { data.append(contentsOf: $0) }
        func byte(_ value: Float) -> UInt8 { UInt8(bitPattern: Int8(max(-127, min(127, (value * 127).rounded())))) }
        for channel in 0..<channels {
            data.append(contentsOf: peaks.minimums[channel].map(byte))
            data.append(contentsOf: peaks.maximums[channel].map(byte))
        }
        let target = url(for: key)
        try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: target, options: .atomic)
    }

    static func load(key: String) -> PreviewPeaks? {
        guard let data = try? Data(contentsOf: url(for: key)), data.count > 26,
              Array(data.prefix(4)) == magic, data[4] == formatVersion else { return nil }
        let bytes = [UInt8](data)
        let channels = Int(bytes[5])
        func integer<T: FixedWidthInteger>(_ offset: Int, _ type: T.Type) -> T {
            var value: T = 0
            for index in 0..<MemoryLayout<T>.size { value |= T(bytes[offset + index]) << (8 * index) }
            return value
        }
        let count = Int(integer(6, UInt32.self))
        let sampleRate = Double(bitPattern: integer(10, UInt64.self))
        let totalFrames = Int(integer(18, UInt64.self))
        let header = 26
        guard channels > 0, count > 0, bytes.count == header + channels * count * 2, sampleRate > 0 else { return nil }
        func value(_ byte: UInt8) -> Float { Float(Int8(bitPattern: byte)) / 127 }
        var lows = [[Float]](), highs = [[Float]]()
        for channel in 0..<channels {
            let start = header + channel * count * 2
            lows.append(bytes[start..<(start + count)].map(value))
            highs.append(bytes[(start + count)..<(start + 2 * count)].map(value))
        }
        return PreviewPeaks(sampleRate: sampleRate, totalFrames: totalFrames, minimums: lows, maximums: highs)
    }

    /// Bytes on disk.
    static func size() -> Int64 {
        guard let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    static func clear() {
        try? FileManager.default.removeItem(at: directory)
    }
}
