import AVFoundation
import Foundation

// Phase 7, round 2: tempo and key by hand, edits (trim, fades, gain, normalize) with their history, export formats
// and the key shift while listening.

private func makeCatalogue(_ ctx: Context, _ name: String) throws -> (URL, DatabaseManager, SoundRepository) {
    let dir = try makeTempDirectory(name)
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    try db.run("INSERT INTO sounds(root_id, path, file_name, format, duration, file_size, file_mtime, added_at, kind) VALUES(1, '/R/loop.wav', 'loop.wav', 'wav', 4, 1, 1, 1, 'music')")
    return (dir, db, SoundRepository(db: db))
}

private func testTempoAndKeyByHand(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeCatalogue(ctx, "by-hand")
    defer { try? FileManager.default.removeItem(at: dir) }
    try repo.saveMusicAnalysis([(1, 1, MusicAnalyzer.Result(info: MusicInfo(bpm: 64, bpmConfidence: 0.4, key: "C"), fingerprint: []))])
    let undo = try repo.setTempoAndKey(bpm: 128, key: "Am", for: 1)
    var music = try repo.search(SearchQuery()).first?.music
    check(music?.bpm == 128 && music?.bpmByHand == true, "the tempo set by hand wins: \(String(describing: music?.bpm))")
    equal(music?.camelot ?? "", "8A", "and the key")
    // a new analysis does not overwrite it
    try repo.saveMusicAnalysis([(1, 1, MusicAnalyzer.Result(info: MusicInfo(bpm: 70, key: "G"), fingerprint: []))])
    music = try repo.search(SearchQuery()).first?.music
    check(music?.bpm == 128 && music?.key == "Am", "analysing again keeps what was set by hand")
    equal(try repo.count(matching: CollectionRules(rules: [CollectionRule(field: .bpm, op: .greaterThan, value: "100")])), 1, "rules see it")
    try repo.log("music", "test", undo: undo)
    if let operation = try repo.lastUndoableOperation() { _ = try repo.undoOperation(operation.id) }
    music = try repo.search(SearchQuery()).first?.music
    check(music?.bpm == 70 && music?.bpmByHand == false, "undo goes back to the analysis: \(String(describing: music?.bpm))")
    _ = db
    equal(MusicAnalyzer.transpose("Am", by: 2), "Bm", "Am up two semitones")
    equal(MusicAnalyzer.transpose("C", by: -1), "B", "C down one")
}

private func testEditsKeptWithHistory(_ ctx: Context) async throws {
    let (dir, _, repo) = try makeCatalogue(ctx, "edits")
    defer { try? FileManager.default.removeItem(at: dir) }
    let first = EditRecipe(start: 0.5, end: 3, fadeIn: 0.1)
    let second = EditRecipe(gainDB: -6, normalize: true)
    equal(EditRecipe(json: first.json), first, "kept as JSON")
    check(EditRecipe().isEmpty && EditRecipe().json.isEmpty, "no edit is nothing")
    equal(first.summary, "Trim 0.50–3.00 s, fade in 0.10 s", "summary")
    _ = try repo.setEdit(first, for: 1)
    let undo = try repo.setEdit(second, for: 1)
    equal(try repo.edits()[1], second, "the current edit")
    equal(try repo.editHistory(of: 1).compactMap { EditRecipe(json: $0.recipe) }, [first], "the earlier one is in the history")
    try repo.log("edit", "test", undo: undo)
    if let operation = try repo.lastUndoableOperation() { _ = try repo.undoOperation(operation.id) }
    equal(try repo.edits()[1], first, "undo brings the earlier edit back")
    _ = try repo.setEdit(nil, for: 1)
    check(try repo.edits().isEmpty, "back to the original")
}

private func testEditRenderAndFormats(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("edit-render")
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("flat.wav")
    try writeConstantWAV(source, values: [0.4, 0.4], frames: 44_100 * 2)
    func read(_ url: URL) throws -> (frames: Int, rate: Double, channels: Int, samples: [Float]) {
        let file = try AVAudioFile(forReading: url)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return (Int(buffer.frameLength), file.processingFormat.sampleRate, Int(file.processingFormat.channelCount),
                Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))))
    }

    let trimmed = try read(try await SpatialRenderer.renderEdit(source: source, recipe: EditRecipe(start: 0.5, end: 1.5, fadeIn: 0.1, fadeOut: 0.1)))
    equal(trimmed.frames, 44_100, "start 0.5 to end 1.5 is one second")
    check(abs(trimmed.samples[0]) < 0.01 && abs(trimmed.samples[22_050] - 0.4) < 0.001, "faded in, full in the middle")
    check(abs(trimmed.samples[trimmed.frames - 1]) < 0.01, "faded out")
    let normalized = try read(try await SpatialRenderer.renderEdit(source: source, recipe: EditRecipe(gainDB: -6.0206, normalize: true)))
    check(abs(normalized.samples[1_000] - 0.891 / 2) < 0.002, "normalized to −1 dBFS, then −6 dB: \(normalized.samples[1_000])")
    let original = try read(source)
    check(original.samples[0] == 0.4 && original.frames == 88_200, "the original is untouched")

    for format in ExportFormat.allCases {
        let destination = dir.appendingPathComponent("out-\(format.rawValue).\(format.fileExtension)")
        check(Exporter.render(source, to: destination, gainDecibels: 0, mono: false, format: format), "\(format.title) is written")
        let back = try read(destination)
        check(back.channels == 2 && abs(back.frames - 88_200) < 3_000, "\(format.title) reads back: \(back.frames) frames, \(back.channels) channels")
    }
}

/// Shifting the key by an octave doubles the frequency, at the same speed.
private func testKeyShift(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("key-shift")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("tone.wav")
    do {
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false]
        let file = try AVAudioFile(forWriting: url, settings: settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 88_200)!
        buffer.frameLength = 88_200
        for index in 0..<88_200 { buffer.floatChannelData![0][index] = Float(0.5 * sin(2 * .pi * 440 * Double(index) / 44_100)) }
        try file.write(from: buffer)
    }
    func crossings(_ samples: [Float]) -> Int {
        zip(samples, samples.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
    }
    let engine = offlineEngine()
    try engine.load(url: url)
    try engine.play(from: 0)
    let plain = try await render(engine, frames: 44_100)
    engine.stop()
    engine.pitchShift = 1_200
    try engine.play(from: 0)
    let shifted = try await render(engine, frames: 44_100)
    engine.stop()
    let a = crossings(Array(plain[0][22_050...])), b = crossings(Array(shifted[0][22_050...]))
    check(abs(Double(b) / Double(max(a, 1)) - 2) < 0.1, "an octave up doubles the frequency: \(a) → \(b) cycles")
}

private func testMigrationFromV17(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("edits-v17")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    _ = try DatabaseManager(url: url, schemaURL: ctx.schemaV17)
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    let tables = try db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) }
    check(tables.contains("music_overrides") && tables.contains("edits"), "the new tables are there")
}

let editTests: [TestCase] = [
    ("migration from v17", testMigrationFromV17),
    ("tempo and key by hand", testTempoAndKeyByHand),
    ("edits kept with history", testEditsKeptWithHistory),
    ("edit render and export formats", testEditRenderAndFormats),
    ("key shift", testKeyShift),
]
