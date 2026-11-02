import AVFoundation
import Foundation

// The bench: entries and decisions, regions, what the check finds, slate names, and Print's work on files.

private func testMigrationFromV19(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("bench-v19")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    _ = try DatabaseManager(url: url, schemaURL: ctx.schemaV19)
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    let tables = try db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) }
    check(tables.contains("bench") && tables.contains("regions"), "the bench and the regions")
}

private func testBenchCatalogue(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("bench")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    for name in ["a.wav", "b.wav", "c.wav"] {
        try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, ?, ?, 'wav', 1, 1, 1)",
                   [.text("/R/\(name)"), .text(name)])
    }
    let ids = try repo.search(SearchQuery()).map(\.id).sorted()
    try repo.addToBench(Array(ids.prefix(2)))
    try repo.addToBench([ids[0]])   // twice: still once
    equal(try repo.benchEntries().count, 2, "two on the bench")
    equal(try repo.benchCount(), 2, "both to decide")
    try repo.setDecision(.discard, for: ids[0])
    try repo.setDecision(.keep, for: ids[1])
    equal(try repo.benchCount(), 0, "decided")
    equal(Set(try repo.search(SearchQuery()).map(\.id)), [ids[1], ids[2]], "discarded is hidden, the file untouched")
    try repo.setDecision(.keep, for: ids[0])
    equal(try repo.search(SearchQuery()).count, 3, "and comes back when kept")
    try repo.setSlate("door wood take three", for: ids[0])
    equal(try repo.benchEntries().first { $0.soundID == ids[0] }?.slate ?? "", "door wood take three", "the slate heard")

    try repo.setRegions([SoundRegion(id: 0, soundID: ids[0], start: 2, end: 3, name: "B", keep: false),
                         SoundRegion(id: 0, soundID: ids[0], start: 0, end: 1, name: "A", keep: true),
                         SoundRegion(id: 0, soundID: ids[0], start: 5, end: 5, name: "empty", keep: true)], for: ids[0])
    let regions = try repo.regions(of: ids[0])
    equal(regions.map(\.name), ["A", "B"], "in time order, empty ones left out")
    equal(regions.map(\.keep), [true, false], "kept or left out")
    try repo.removeFromBench([ids[0]])
    equal(try repo.benchEntries().map(\.soundID), [ids[1]], "taken off the bench")
    try repo.deleteSounds([ids[2]])
    check(try repo.search(SearchQuery()).allSatisfy { $0.id != ids[2] }, "deleted from the catalogue")
}

/// A mono 32-bit float WAV of these samples.
private func writeSamples(_ url: URL, _ samples: [Float], rate: Double = 48_000) throws {
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                   AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false]
    let file = try AVAudioFile(forWriting: url, settings: settings)
    let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    for (index, value) in samples.enumerated() { buffer.floatChannelData![0][index] = value }
    try file.write(from: buffer)
}

private func testBenchChecker(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("bench-check")
    defer { try? FileManager.default.removeItem(at: dir) }
    // 2 s silence, 1 s take, 2 s silence, 1.5 s take, 0.5 s silence
    let takes = dir.appendingPathComponent("takes.wav")
    try writeSine(takes, segments: [(2, -300), (1, -12), (2, -300), (1.5, -12), (0.5, -300)], channels: 1)
    let found = BenchChecker.check(url: takes)
    equal(found?.takes.count ?? 0, 2, "two takes between the silences")
    if let first = found?.takes.first, let second = found?.takes.last {
        check(abs(first.lowerBound - 1.9) < 0.06 && abs(first.upperBound - 3.1) < 0.06, "first take with its margin: \(first)")
        check(abs(second.lowerBound - 4.9) < 0.06 && abs(second.upperBound - 6.6) < 0.06, "second take: \(second)")
    }
    check(abs((found?.leadingSilence ?? 0) - 2) < 0.06, "silence at the start: \(found?.leadingSilence ?? 0)")
    check(found?.issues.count == 2, "silence at the start and the takes are reported: \(found?.issues ?? [])")

    let one = dir.appendingPathComponent("one.wav")
    try writeSine(one, segments: [(1, -12)], channels: 1)
    let clean = BenchChecker.check(url: one)
    check(clean?.takes.isEmpty == true, "one piece: no takes")
    check(clean?.issues.isEmpty == true, "nothing to report on a clean sound: \(clean?.issues ?? [])")

    let hot = dir.appendingPathComponent("hot.wav")
    try writeSamples(hot, (0..<48_000).map { index in index % 100 < 5 ? 1.0 : Float(sin(Double(index) / 10)) * 0.5 + 0.05 })
    let loud = BenchChecker.check(url: hot)
    check((loud?.clippedSamples ?? 0) > 2_000, "clipping counted: \(loud?.clippedSamples ?? 0)")
    check(abs(loud?.dcOffset ?? 0) > 0.01, "DC offset seen: \(loud?.dcOffset ?? 0)")

    let quiet = dir.appendingPathComponent("quiet.wav")
    try writeSine(quiet, segments: [(1, -40)], channels: 1)
    check((BenchChecker.check(url: quiet)?.peak ?? 0) < -30 && BenchChecker.check(url: quiet)?.issues.count == 1, "very low level")
}

private func testSlateNames(_ ctx: Context) async throws {
    equal(SlateListener.name(from: "door wood take three."), "Door wood take three", "a name from what was said")
    equal(SlateListener.name(from: "rain/roof: night"), "Rain roof  night", "no characters a file name cannot have")
    equal(SlateListener.name(from: ""), "", "nothing heard, no name")
}

private func testBenchPrint(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("bench-print")
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("session.wav")
    try writeSine(source, segments: [(1, -12), (1, -300), (2, -12)], channels: 1)
    let original = try Data(contentsOf: source)
    let regions = [SoundRegion(id: 1, soundID: 1, start: 0, end: 1, name: "Take one", keep: true),
                   SoundRegion(id: 2, soundID: 1, start: 1, end: 2, name: "Gap", keep: false),
                   SoundRegion(id: 3, soundID: 1, start: 2, end: 4, name: "", keep: true)]
    let printed = await BenchPrinter.writeRegions(regions, of: source, targetLoudness: -20)
    equal(printed.written, 2, "the kept regions, not the other")
    check(printed.failed.isEmpty, "nothing failed: \(printed.failed)")
    let one = dir.appendingPathComponent("Take one.wav"), three = dir.appendingPathComponent("session 3.wav")
    check(FileManager.default.fileExists(atPath: one.path) && FileManager.default.fileExists(atPath: three.path), "named after the region, or the file")
    if let file = try? AVAudioFile(forReading: three) {
        check(abs(Double(file.length) / file.fileFormat.sampleRate - 2) < 0.01, "the region's length")
        equal(file.fileFormat.settings[AVLinearPCMBitDepthKey] as? Int ?? 0, 24, "24-bit WAV")
    } else {
        check(false, "the region file reads back")
    }
    equal(try Data(contentsOf: source), original, "the recording itself is untouched")
    let again = await BenchPrinter.writeRegions([regions[0]], of: source, targetLoudness: -20)
    check(again.written == 1 && FileManager.default.fileExists(atPath: dir.appendingPathComponent("Take one 2.wav").path), "never over a file")

    // an edit written into the file: the original goes to the trash (here a folder of the test, not the real Trash)
    let trash = dir.appendingPathComponent("Trash")
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    let edited = try await BenchPrinter.replaceWithEdit(source, recipe: EditRecipe(start: 2), targetLoudness: -20) { url in
        try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
    }
    equal(edited.lastPathComponent, "session.wav", "in its place, under its name")
    equal(try Data(contentsOf: trash.appendingPathComponent("session.wav")), original, "the original kept in the trash, whole")
    if let file = try? AVAudioFile(forReading: edited) {
        check(abs(Double(file.length) / file.fileFormat.sampleRate - 2) < 0.01, "trimmed: \(Double(file.length) / file.fileFormat.sampleRate) s")
    } else {
        check(false, "the edited file reads back")
    }
}

let benchTests: [TestCase] = [
    ("migration from v19", testMigrationFromV19),
    ("bench in the catalogue", testBenchCatalogue),
    ("bench check", testBenchChecker),
    ("slate names", testSlateNames),
    ("bench print", testBenchPrint),
]
