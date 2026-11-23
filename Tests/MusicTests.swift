import AVFoundation
import Foundation

// Phase 7, Music: tempo, key (from the audio or the name), losslessness, faults, and the same track in other files.

private func writeMono(_ url: URL, seconds: Double, rate: Double = 44_100, _ sample: (Int) -> Float) throws {
    let frames = Int(seconds * rate)
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
    ]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for index in 0..<frames { buffer.floatChannelData![0][index] = sample(index) }
    try file.write(from: buffer)
}

/// The same audio as an AAC file (as an MP3 or iTunes copy of a WAV would be).
private func encodeAAC(_ source: URL, to destination: URL) throws {
    let input = try AVAudioFile(forReading: source)
    let settings: [String: Any] = [
        AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: input.processingFormat.sampleRate,
        AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 128_000,
    ]
    let output = try AVAudioFile(forWriting: destination, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 65_536)!
    while input.framePosition < input.length {
        try input.read(into: buffer)
        try output.write(from: buffer)
    }
}

/// A sum of equal sines from 60 Hz up to `top`, with fixed random phases: flat content that stops at `top`.
private func bandNoise(top: Double, rate: Double = 44_100) -> (Int) -> Float {
    var generator = SystemRandomNumberGenerator()
    let partials = stride(from: 60.0, through: top, by: 97).map { ($0, Double.random(in: 0..<(2 * .pi), using: &generator)) }
    let scale = Float(0.5 / sqrt(Double(partials.count)))
    return { index in
        let time = Double(index) / rate
        return scale * Float(partials.reduce(0) { $0 + sin(2 * .pi * $1.0 * time + $1.1) })
    }
}

private func testMusicAnalyzer(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("music")
    defer { try? FileManager.default.removeItem(at: dir) }
    let rate = 44_100.0

    // 120 BPM: a short burst every half second.
    let clicks = dir.appendingPathComponent("clicks.wav")
    try writeMono(clicks, seconds: 20) { index in
        let inBeat = index % Int(rate / 2)
        return inBeat < 400 ? Float(sin(Double(index) * 0.9)) * Float(exp(-Double(inBeat) / 80)) * 0.8 : 0
    }
    let beat = MusicAnalyzer.analyze(url: clicks)?.info
    check(abs((beat?.bpm ?? 0) - 120) <= 1, "tempo of a 120 BPM click: \(beat?.bpm ?? 0)")
    check((beat?.bpmConfidence ?? 0) > 0.3, "and it is clear: \(beat?.bpmConfidence ?? 0)")

    // A minor: Am, Dm, E (with its G#), two seconds each, round and round.
    let chords = dir.appendingPathComponent("chords.wav")
    let progression: [[Double]] = [[220, 261.63, 329.63, 440], [146.83, 293.66, 349.23, 440], [164.81, 207.65, 329.63, 493.88]]
    try writeMono(chords, seconds: 24) { index in
        let time = Double(index) / rate
        let chord = progression[Int(time / 2) % 3]
        return Float(chord.reduce(0) { $0 + sin(2 * .pi * $1 * time) } * 0.15)
    }
    let key = MusicAnalyzer.analyze(url: chords)?.info
    equal(key?.key ?? "", "Am", "key of an A minor progression")
    equal(key?.camelot ?? "", "8A", "is 8A on the Camelot wheel")
    equal(key?.keyName ?? "", "A minor", "spelled out")

    // Content that stops at 16 kHz in a lossless file: probably made from a lossy one. Up to 21 kHz: genuine.
    let cut = dir.appendingPathComponent("cut.wav")
    try writeMono(cut, seconds: 6, bandNoise(top: 16_000))
    let cutInfo = MusicAnalyzer.analyze(url: cut)?.info
    if case .suspect(let cutoff) = cutInfo?.losslessness(format: "wav", sampleRate: rate, bitDepth: 32) {
        check(abs(cutoff - 16_000) < 600, "the cliff is found near 16 kHz: \(cutoff)")
    } else {
        check(false, "a WAV that stops at 16 kHz is suspect: \(String(describing: cutInfo?.cutoff))")
    }
    let full = dir.appendingPathComponent("full.wav")
    try writeMono(full, seconds: 6, bandNoise(top: 21_000))
    check(MusicAnalyzer.analyze(url: full)?.info.losslessness(format: "wav", sampleRate: rate, bitDepth: 32) == .genuine,
          "content up to the top is genuine")
    equal(MusicInfo().losslessness(format: "mp3", sampleRate: rate, bitDepth: nil), .lossyFormat, "an MP3 is lossy by format")

    // Faults: clipping, DC offset, silence at the start.
    let faulty = dir.appendingPathComponent("faulty.wav")
    try writeMono(faulty, seconds: 8) { index in
        let time = Double(index) / rate
        guard time >= 3 else { return 0 }
        return min(max(Float(sin(2 * .pi * 100 * time)) * 1.5 + 0.05, -1), 1)
    }
    let faults = MusicAnalyzer.analyze(url: faulty)?.info
    check((faults?.clipping ?? 0) > 100, "clipping is counted: \(faults?.clipping ?? 0)")
    check(abs((faults?.leadingSilence ?? 0) - 3) < 0.05, "3 s of silence at the start: \(faults?.leadingSilence ?? 0)")
    check(faults?.faults.contains { $0.hasPrefix("Clipping") } == true, "listed as a fault")

    // The same audio as WAV and AAC is alike; another track is not.
    let aac = dir.appendingPathComponent("chords.m4a")
    try encodeAAC(chords, to: aac)
    guard let wavPicture = MusicAnalyzer.analyze(url: chords)?.fingerprint,
          let aacPicture = MusicAnalyzer.analyze(url: aac)?.fingerprint,
          let otherPicture = MusicAnalyzer.analyze(url: full)?.fingerprint else {
        throw TestFailure(description: "no pictures")
    }
    equal(wavPicture.count, MusicAnalyzer.fingerprintFrames * MusicAnalyzer.fingerprintBands, "picture size")
    let same = MusicAnalyzer.similarity(wavPicture, aacPicture)
    check(same >= MusicAnalyzer.duplicateThreshold, "WAV and AAC of the same audio are alike: \(same)")
    let other = MusicAnalyzer.similarity(wavPicture, otherPicture)
    check(other < MusicAnalyzer.duplicateThreshold, "another sound is not: \(other)")
}

/// Sample packs say tempo and key in the name; the name wins over the audio.
/// Files sampled at 8 or 11.025 kHz have nothing above their Nyquist frequency, where the upper bands of the
/// duplicate picture used to start: the analysis crashed the app (Range requires lowerBound <= upperBound).
private func testMusicAnalyzerLowSampleRates(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("music-low-rate")
    defer { try? FileManager.default.removeItem(at: dir) }
    let bands = MusicAnalyzer.fingerprintBands
    for rate in [8_000.0, 11_025.0, 22_050.0] {
        let url = dir.appendingPathComponent("noise-\(Int(rate)).wav")
        try writeMono(url, seconds: 3, rate: rate) { _ in Float.random(in: -0.3...0.3) }
        guard let picture = MusicAnalyzer.analyze(url: url)?.fingerprint else {
            check(false, "\(Int(rate)) Hz file analysed")
            continue
        }
        equal(picture.count, MusicAnalyzer.fingerprintFrames * bands, "\(Int(rate)) Hz: the picture has every band of every frame")
        for band in 0..<bands {
            let lowEdge = 100 * pow(80, Double(band) / Double(bands))
            let values = stride(from: band, to: picture.count, by: bands).map { picture[$0] }
            if lowEdge >= rate / 2 {
                check(values.allSatisfy { $0 == 0 }, "\(Int(rate)) Hz: band \(band) (from \(Int(lowEdge)) Hz) is above Nyquist and stays silent")
            } else {
                check(values.contains { $0 > 0 }, "\(Int(rate)) Hz: band \(band) (from \(Int(lowEdge)) Hz) carries the noise")
            }
        }
    }
}

/// Samples that are not numbers, infinite or far over full scale (broken 32-bit float files, like the "NaN.wav" test
/// files) crashed the analysis, and their average could not be stored, which would have lost the whole batch.
private func testMusicAnalyzerBrokenSamples(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("music-broken")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    func tone(_ index: Int) -> Float { 0.4 * Float(sin(2 * Double.pi * 440 * Double(index) / 44_100)) }
    let cases: [(name: String, sample: (Int) -> Float)] = [
        ("nan", { _ in .nan }),
        ("infinite", { $0.isMultiple(of: 2) ? .infinity : -.infinity }),
        ("huge", { $0.isMultiple(of: 3) ? 3e38 : -3e38 }),
        ("some-nan", { $0.isMultiple(of: 10_000) ? .nan : tone($0) }),
        ("one-infinite", { $0 == 30_000 ? .infinity : tone($0) }),
    ]
    for (offset, item) in cases.enumerated() {
        let url = dir.appendingPathComponent("\(item.name).wav")
        try writeMono(url, seconds: 3, item.sample)
        guard let result = MusicAnalyzer.analyze(url: url) else {
            check(false, "\(item.name): analysed")
            continue
        }
        equal(result.fingerprint.count, MusicAnalyzer.fingerprintFrames * MusicAnalyzer.fingerprintBands, "\(item.name): a whole picture")
        let info = result.info
        check([info.bpm ?? 0, info.bpmConfidence, info.keyConfidence, info.cutoff ?? 0, info.dcOffset, info.leadingSilence, info.trailingSilence]
            .allSatisfy(\.isFinite), "\(item.name): only numbers: \(info)")
        let id = Int64(offset + 1)
        try db.run(
            """
            INSERT INTO sounds(id, root_id, path, file_name, format, duration, file_size, file_mtime, added_at, kind)
            VALUES(?, 1, ?, ?, 'wav', 3, 1, 1, 1, 'music')
            """,
            [.int(id), .text(url.path), .text(url.lastPathComponent)])
        do { try repo.saveMusicAnalysis([(id, 1, result)]) } catch { check(false, "\(item.name): saved: \(error)") }
    }
    check(try repo.pendingMusicAnalysis(rootIDs: [1]).isEmpty, "all of them kept, none tried again")

    // a few broken samples do not hide the sound around them
    let clean = dir.appendingPathComponent("clean.wav")
    try writeMono(clean, seconds: 3) { tone($0) }
    let reference = MusicAnalyzer.analyze(url: clean)?.fingerprint ?? []
    let damaged = MusicAnalyzer.analyze(url: dir.appendingPathComponent("one-infinite.wav"))?.fingerprint ?? []
    check(MusicAnalyzer.similarity(reference, damaged) > 0.9, "one broken sample leaves the picture: \(MusicAnalyzer.similarity(reference, damaged))")
}

/// A file that could not be read is not tried again on every pass, but it is once each time the app runs: 4 770 tracks
/// of the development library had failed while their disk or its permission was missing, and read well later.
private func testMusicFailedRetried(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("music-retry")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    for name in ["ok.wav", "failed.m4a"] {
        try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind) VALUES(1, ?, ?, 'wav', 1, 1, 1, 'music')",
                   [.text("/R/\(name)"), .text(name)])
    }
    try repo.saveMusicAnalysis([(1, 1, MusicAnalyzer.Result(info: MusicInfo(bpm: 120), fingerprint: [])), (2, 1, nil)])
    equal(try repo.pendingMusicAnalysis(rootIDs: [1]).count, 0, "a failed file waits")
    equal(try repo.pendingMusicAnalysis(rootIDs: [1], retryFailed: true).map(\.id), [2], "until the run that tries the failed ones again")
}

private func testTempoAndKeyFromName(_ ctx: Context) async throws {
    func read(_ name: String) -> String {
        let found = MusicAnalyzer.tempoAndKey(inFileName: name)
        return "\(found.bpm.map { String(Int($0)) } ?? "-") \(found.key ?? "-")"
    }
    equal(read("Trap Loop 17 - 140 BPM D# Min.wav"), "140 Ebm", "140 BPM, D# minor (as Eb minor)")
    equal(read("SD_hook_Close_128_Fm.wav"), "128 Fm", "underscores")
    equal(read("Vocal Chop 10 (97bpm) G#min Wet.wav"), "97 Abm", "(97bpm) G#min")
    equal(read("Arp Loop 39 - A Min 110 BPM.wav"), "110 Am", "key before tempo")
    equal(read("Guitar Loop 14 - 140 BPM D# Maj.wav"), "140 Eb", "major")
    equal(read("Door_A.wav"), "- -", "a take letter is not a key")
    equal(read("Rain 1999.wav"), "- -", "a year is not a tempo")
}

/// Stored, read back with the sound, found by the rules; duplicates grouped best first.
private func testMusicCatalogue(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("music-catalogue")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    func add(_ name: String, format: String, bitDepth: Int?, size: Int64, kind: String = "music") throws -> Int64 {
        try db.run(
            """
            INSERT INTO sounds(root_id, path, file_name, format, duration, sample_rate, bit_depth, file_size, file_mtime, added_at, kind)
            VALUES(1, ?, ?, ?, 180, 44100, ?, ?, 1, 1, ?)
            """,
            [.text("/R/\(name)"), .text(name), .text(format), bitDepth.map { .int(Int64($0)) } ?? .null, .int(size), .text(kind)])
        return try db.query("SELECT last_insert_rowid()") { $0.int(0) }.first ?? 0
    }
    let wav = try add("song.wav", format: "wav", bitDepth: 24, size: 47_000_000)
    let mp3 = try add("song.mp3", format: "mp3", bitDepth: nil, size: 7_000_000)
    let other = try add("other.wav", format: "wav", bitDepth: 16, size: 31_000_000)
    let fx = try add("door.wav", format: "wav", bitDepth: 16, size: 1_000, kind: "foley")
    equal(Set(try repo.pendingMusicAnalysis(rootIDs: [1]).map(\.id)), [wav, mp3, other], "only Music waits for the music analysis")
    _ = fx

    var picture = (0..<(MusicAnalyzer.fingerprintFrames * MusicAnalyzer.fingerprintBands)).map { UInt8(($0 * 37) % 200) }
    let result = MusicAnalyzer.Result(info: MusicInfo(bpm: 128, bpmConfidence: 0.8, key: "Am", keyConfidence: 0.6), fingerprint: picture)
    picture[3] = picture[3] &+ 2   // the MP3 is nearly the same
    let near = MusicAnalyzer.Result(info: MusicInfo(bpm: 128, key: "Am", cutoff: 16_000), fingerprint: picture)
    let different = MusicAnalyzer.Result(info: MusicInfo(bpm: 90, key: "C"), fingerprint: picture.reversed())
    try repo.saveMusicAnalysis([(wav, 1, result), (mp3, 1, near), (other, 1, different)])
    check(try repo.pendingMusicAnalysis(rootIDs: [1]).isEmpty, "nothing left to analyse")

    let sounds = try repo.search(SearchQuery())
    let song = sounds.first { $0.id == wav }
    equal(song?.music?.bpm ?? 0, 128, "the tempo comes with the sound")
    equal(song?.music?.camelot ?? "", "8A", "and the key")
    check(song?.qualityText.hasPrefix("Lossless") == true, "a WAV with no cliff is lossless: \(song?.qualityText ?? "")")
    equal(sounds.first { $0.id == mp3 }?.qualityText ?? "", "Lossy", "an MP3 is lossy")

    func matching(_ rule: CollectionRule) throws -> Int { try repo.count(matching: CollectionRules(rules: [rule])) }
    equal(try matching(CollectionRule(field: .bpm, op: .greaterThan, value: "100")), 2, "BPM rule")
    equal(try matching(CollectionRule(field: .musicalKey, op: .equals, value: "Am")), 2, "key rule")

    equal(try repo.duplicateGroups(), [[wav, mp3]], "the WAV and the MP3 are one track; the WAV first")
    check(SoundRepository.qualityRank(format: "wav", sampleRate: 44_100, bitDepth: 16, fileSize: 1, duration: 1, cutoff: 16_000)
          < SoundRepository.qualityRank(format: "flac", sampleRate: 44_100, bitDepth: 16, fileSize: 1, duration: 1, cutoff: nil),
          "a lossless file made from a lossy one ranks below a genuine one")
}

/// A v15 catalogue gains the music analysis.
private func testMigrationFromV15(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("music-v15")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV15)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 15, "fixture is v15")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    check(try db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) }.contains("music_analysis"), "music_analysis is there")
}

let musicTests: [TestCase] = [
    ("migration from v15", testMigrationFromV15),
    ("music analyzer", testMusicAnalyzer),
    ("music analyzer at low sample rates", testMusicAnalyzerLowSampleRates),
    ("music analyzer with broken samples", testMusicAnalyzerBrokenSamples),
    ("failed music files tried again", testMusicFailedRetried),
    ("tempo and key from the name", testTempoAndKeyFromName),
    ("music in the catalogue", testMusicCatalogue),
]
