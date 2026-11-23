import AVFoundation
import Foundation

// Which DJ players play a track, and which USB sticks they read (Models/DJDevices.swift).

private func device(_ id: String) throws -> DJDevice {
    guard let found = DJDevice.byID[id] else { throw TestFailure(description: "no device \(id)") }
    return found
}

private func testDJRules(_ ctx: Context) async throws {
    equal(DJCompatibility.codec(format: "m4a", bitDepth: nil), .aac, "an m4a without bit depth is AAC")
    equal(DJCompatibility.codec(format: "M4A", bitDepth: 16), .alac, "with one it is Apple Lossless")
    equal(DJCompatibility.codec(format: "flac", bitDepth: nil), .flac, "FLAC")
    equal(DJCompatibility.codec(format: "aif", bitDepth: 24), .aiff, "AIFF")
    check(DJCompatibility.codec(format: "ogg", bitDepth: nil) == nil, "a format no player is known to read")

    let cdj3000 = try device("cdj-3000"), nexus = try device("cdj-2000nxs"), xz = try device("xdj-xz"), sc6000 = try device("sc6000")
    check(DJCompatibility.problems(format: "flac", sampleRate: 96_000, bitDepth: 24, on: cdj3000).isEmpty, "CDJ-3000 plays 96 kHz 24-bit FLAC")
    equal(DJCompatibility.problems(format: "flac", sampleRate: 192_000, bitDepth: 24, on: cdj3000), [.sampleRate(192_000)], "not 192 kHz")
    equal(DJCompatibility.problems(format: "wav", sampleRate: 44_100, bitDepth: 32, on: cdj3000), [.bitDepth(32)], "nor 32-bit WAV")
    check(DJCompatibility.problems(format: "m4a", sampleRate: 44_100, bitDepth: nil, on: cdj3000).isEmpty, "AAC plays")
    equal(DJCompatibility.problems(format: "m4a", sampleRate: 96_000, bitDepth: nil, on: cdj3000), [.sampleRate(96_000)], "AAC only up to 48 kHz")

    equal(DJCompatibility.problems(format: "flac", sampleRate: 44_100, bitDepth: 16, on: nexus), [.format(.flac)], "CDJ-2000NXS has no FLAC")
    equal(DJCompatibility.problems(format: "m4a", sampleRate: 44_100, bitDepth: 16, on: nexus), [.format(.alac)], "nor Apple Lossless")
    equal(DJCompatibility.problems(format: "wav", sampleRate: 96_000, bitDepth: 24, on: nexus), [.sampleRate(96_000)], "WAV up to 48 kHz")
    equal(DJCompatibility.problems(format: "wav", sampleRate: 22_050, bitDepth: 16, on: nexus), [.sampleRate(22_050)], "and only 44.1 or 48 kHz")
    check(DJCompatibility.problems(format: "mp3", sampleRate: 44_100, bitDepth: nil, on: nexus).isEmpty, "MP3 plays everywhere")
    check(DJCompatibility.problems(format: "wav", sampleRate: nil, bitDepth: nil, on: nexus).isEmpty, "what is not known is not held against it")

    equal(DJCompatibility.problems(format: "m4a", sampleRate: 44_100, bitDepth: 24, on: xz), [.format(.alac)], "XDJ-XZ: FLAC but no Apple Lossless")
    check(DJCompatibility.problems(format: "flac", sampleRate: 48_000, bitDepth: 24, on: xz).isEmpty, "its FLAC up to 48 kHz")
    check(DJCompatibility.problems(format: "wav", sampleRate: 192_000, bitDepth: 32, on: sc6000).isEmpty, "Engine players go up to 192 kHz and 32-bit")

    var sound = Sound(id: 1, path: "/R/a.flac", fileName: "a.flac", format: "flac", duration: 200, addedAt: Date(), library: "R", folders: "", starred: false)
    sound.sampleRate = 44_100
    sound.bitDepth = 16
    let failing = DJCompatibility.failures(sound, on: [cdj3000, nexus, xz])
    equal(failing.map(\.device.id), ["cdj-2000nxs"], "only the players that cannot play it")
    check(DJCompatibility.failures(sound, on: []).isEmpty, "no players chosen, nothing to say")
    check(!DJCompatibility.describe(.format(.flac)).isEmpty && !DJCompatibility.describe(.sampleRate(96_000)).isEmpty, "each problem is said in words")

    equal(DJDevice.FileSystem(volumeType: "msdos"), .fat, "FAT16/FAT32")
    equal(DJDevice.FileSystem(volumeType: "exfat"), .exfat, "exFAT")
    equal(DJDevice.FileSystem(volumeType: "hfs"), .hfs, "Mac OS Extended")
    equal(DJDevice.FileSystem(volumeType: "apfs"), .apfs, "APFS")
    check(DJDevice.FileSystem(volumeType: "smbfs") == nil, "a network share is no stick")
    let nxs2 = try device("cdj-2000nxs2")
    check(cdj3000.fileSystems.contains(.exfat) && !nxs2.fileSystems.contains(.exfat), "exFAT on the CDJ-3000, not on the NXS2")
    check(DJDevice.all.allSatisfy { !$0.fileSystems.contains(.apfs) && !$0.fileSystems.contains(.ntfs) }, "no player reads APFS or NTFS")
    equal(Set(DJDevice.all.map(\.id)).count, DJDevice.all.count, "every player once")
    equal(DJDevice.chosen(from: "cdj-3000,nothing,xdj-xz").map(\.id), ["cdj-3000", "xdj-xz"], "the choice is kept as ids")
}

/// Apple Lossless and FLAC keep their bit depth in the catalogue (it tells Apple Lossless from AAC in an m4a).
private func testLosslessBitDepth(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("dj-depth")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("Tracks")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    func write(_ name: String, _ settings: [String: Any]) throws {
        let file = try AVAudioFile(forWriting: root.appendingPathComponent(name), settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 44_100)!
        buffer.frameLength = 44_100
        for channel in 0..<Int(file.processingFormat.channelCount) {
            for index in 0..<44_100 { buffer.floatChannelData![channel][index] = Float(0.3 * sin(Double(index) * 0.05)) }
        }
        try file.write(from: buffer)
    }
    try write("lossless.m4a", [AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2,
                               AVEncoderBitDepthHintKey: 24])
    try write("lossy.m4a", [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100.0, AVNumberOfChannelsKey: 2,
                            AVEncoderBitRateKey: 128_000])
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    let sounds = try repo.search(SearchQuery())
    equal(sounds.first { $0.fileName == "lossless.m4a" }?.bitDepth, 24, "Apple Lossless keeps its bit depth")
    check(sounds.first { $0.fileName == "lossy.m4a" }?.bitDepth == nil, "AAC has none")
    equal(sounds.first { $0.fileName == "lossless.m4a" }.flatMap { DJCompatibility.codec(format: $0.format, bitDepth: $0.bitDepth) }, .alac,
          "so it is known as Apple Lossless")
}

let djTests: [TestCase] = [
    ("dj player rules", testDJRules),
    ("lossless bit depth", testLosslessBitDepth),
]
