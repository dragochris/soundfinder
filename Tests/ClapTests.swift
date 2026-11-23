import AVFoundation
import Foundation

// CLAP: what the audio model is given (the log-mel picture, the windows of a file), the tokenizer, the compact points
// and their ranking, the verified download, the stored points. The models themselves are not part of the tests: they
// are downloaded only when the person asks.

/// The same deterministic sound as the reference: tones and a linear congruential noise.
private func referenceSound(_ count: Int) -> [Float] {
    var state: UInt32 = 12_345
    return (0..<count).map { index in
        state = state &* 1_664_525 &+ 1_013_904_223
        let noise = Double(state) / 4_294_967_296 - 0.5
        let time = Double(index) / 48_000
        return Float(0.3 * sin(2 * .pi * 440 * time) + 0.2 * sin(2 * .pi * 5_000 * time) + 0.05 * noise)
    }
}

/// The picture against values worked out separately (float64 FFT, Slaney mel bank written from its definition, as
/// the model's training used): frames 0…1000 of a 10 s sound, and a 3.3 s one repeated to fill the window.
private func testClapMel(_ ctx: Context) async throws {
    let expected: [(count: Int, frame: Int, values: [Float])] = [
        (480_000, 0, [4.90652, -16.96120, -27.26759]),
        (480_000, 500, [-24.64886, -27.64386, -29.03454]),
        (480_000, 1_000, [4.73323, -17.85876, -27.74078]),
        (158_400, 660, [-28.70107, -25.55940, -27.58794]),
        (158_400, 990, [-1.49235, -19.85742, -29.84091]),
        (158_400, 1_000, [-100, -100, -100]),
    ]
    var pictures: [Int: [Float]] = [:]
    for item in expected {
        if pictures[item.count] == nil { pictures[item.count] = ClapMel.picture(referenceSound(item.count)) }
        let picture = pictures[item.count]!
        equal(picture.count, ClapMel.frames * ClapMel.bands, "1001 frames × 64 bands")
        let values = [0, 40, 63].map { picture[item.frame * ClapMel.bands + $0] }
        check(zip(values, item.values).allSatisfy { abs($0 - $1) < 0.001 },
              "\(item.count) samples, frame \(item.frame): \(values) is \(item.values)")
    }
    equal(ClapMel.window([]).count, ClapMel.samples, "an empty sound is silence")
}

/// Byte-level BPE on a small vocabulary: merges in their order, a space as "Ġ", `<s>` … `</s>`, padding and mask.
private func testClapTokenizer(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("clap-tokenizer")
    defer { try? FileManager.default.removeItem(at: dir) }
    let vocabulary: [String: Int32] = ["<s>": 0, "<pad>": 1, "</s>": 2, "<unk>": 3, "d": 4, "o": 5, "g": 6, "Ġ": 7,
                                       "do": 8, "dog": 9, "Ġdog": 10, "s": 11, "!": 12]
    try JSONEncoder().encode(vocabulary).write(to: dir.appendingPathComponent("vocab.json"))
    try "#version: 0.2\nd o\ndo g\nĠ dog\n".write(to: dir.appendingPathComponent("merges.txt"), atomically: true, encoding: .utf8)
    let tokenizer = try ClapTokenizer(vocabulary: dir.appendingPathComponent("vocab.json"), merges: dir.appendingPathComponent("merges.txt"))
    let (ids, mask) = tokenizer.encode("dog dogs!")
    equal(ids.count, ClapTokenizer.length, "always 512 ids")
    equal(Array(ids.prefix(6)), [0, 9, 10, 11, 12, 2], "dog · Ġdog · s · ! between <s> and </s>")
    equal(ids[6], ClapTokenizer.pad, "then padding")
    equal(mask.reduce(0, +), 6, "the mask covers the six real tokens")
    equal(tokenizer.encode("x").ids.prefix(3).map { $0 }, [0, 3, 2], "an unknown piece is <unk>")
    let long = tokenizer.encode(String(repeating: "dog ", count: 600))
    equal(long.ids[ClapTokenizer.length - 1], ClapTokenizer.end, "a long text is cut and still ends with </s>")
}

/// A point fits in 516 bytes and comes back close; the index ranks like exact cosines.
private func testClapPoints(_ ctx: Context) async throws {
    var generator = SystemRandomNumberGenerator()
    func point() -> [Float] { Clap.normalized((0..<Clap.dimension).map { _ in Float.random(in: -1...1, using: &generator) })! }
    let points = (0..<300).map { _ in point() }
    let data = Clap.data(from: points[0])
    equal(data.count, 4 + Clap.dimension, "516 bytes")
    let back = Clap.vector(from: data) ?? []
    let cosine = zip(back, points[0]).reduce(0) { $0 + $1.0 * $1.1 }
    check(cosine > 0.999, "it comes back nearly the same: \(cosine)")
    check(Clap.vector(from: Data([1, 2, 3])) == nil, "a broken blob is no point")
    check(Clap.normalized([Float](repeating: 0, count: Clap.dimension)) == nil, "silence of numbers has no direction")

    let index = ClapIndex(entries: points.enumerated().map { (Int64($0.offset), Clap.data(from: $0.element)) } + [(999, Data([0]))])
    equal(index.count, 300, "a broken entry is left out")
    let query = point()
    let scores = index.scores(query)
    var worst: Float = 0
    for (offset, point) in points.enumerated() {
        let exact = zip(point, query).reduce(Float(0)) { $0 + $1.0 * $1.1 }
        worst = max(worst, abs((scores[Int64(offset)] ?? 9) - exact))
    }
    check(worst < 0.01, "scores are cosines: worst error \(worst)")
    equal(index.scores([1, 2]).count, 0, "a point of the wrong size finds nothing")
}

/// What the model hears of a file: one window for a short sound (past its leading silence), two over 15 s, three
/// over 30 s, all at 48 kHz; any rate is brought to 48 kHz.
private func testClapWindows(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("clap-windows")
    defer { try? FileManager.default.removeItem(at: dir) }
    func write(_ name: String, seconds: Double, rate: Double, silence: Double = 0) throws -> URL {
        let url = dir.appendingPathComponent(name)
        let file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false])
        let frames = Int(seconds * rate)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for index in 0..<frames {
            let value: Float = Double(index) < silence * rate ? 0 : 0.3 * Float(sin(Double(index) * 0.05))
            buffer.floatChannelData![0][index] = value
            buffer.floatChannelData![1][index] = value
        }
        try file.write(from: buffer)
        return url
    }
    let short = Clap.windows(url: try write("short.wav", seconds: 5, rate: 44_100, silence: 2)) ?? []
    equal(short.count, 1, "a short sound: one window")
    check(abs((short.first?.count ?? 0) - 144_000) < 200, "its 3 s after the silence, at 48 kHz: \(short.first?.count ?? 0)")
    check((short.first?.prefix(2_000).map(abs).max() ?? 0) > 0.1, "starting where the sound starts, not in the 2 s of silence")
    equal(Clap.windows(url: try write("medium.wav", seconds: 20, rate: 48_000))?.map(\.count), [480_000, 480_000], "20 s: start and end")
    equal(Clap.windows(url: try write("long.wav", seconds: 40, rate: 22_050))?.count, 3, "40 s: start, middle and end")
    let low = Clap.windows(url: try write("phone.wav", seconds: 2, rate: 8_000))?.first?.count ?? 0
    check(abs(low - 96_000) < 200, "8 kHz brought to 48 kHz: \(low)")
    check(Clap.windows(url: dir.appendingPathComponent("none.wav")) == nil, "no file, no windows")
}

/// The download checks every file, keeps a good one across attempts, and puts the model in place only when all are
/// there: a wrong file never becomes a model.
private func testClapInstall(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("clap-install")
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("server", isDirectory: true)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    var files: [Clap.ModelFile] = []
    for (name, text) in [("a.bin", "audio model"), ("tokenizer/vocab.json", "{}")] {
        let url = source.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
        try Data(text.utf8).write(to: url)
        files.append(Clap.ModelFile(path: name, size: Int64(text.utf8.count), sha256: try Clap.sha256(of: url), source: url))
    }
    let folder = dir.appendingPathComponent("Models/CLAP", isDirectory: true)
    final class Seen: @unchecked Sendable { var values: [Double] = [] }
    let seen = Seen()
    try await Clap.install(files: files, into: folder) { seen.values.append($0) }
    check(Clap.isInstalled(in: folder, files: files), "installed")
    equal(seen.values.last ?? 0, 1, "progress ends at 1")
    check(!FileManager.default.fileExists(atPath: folder.path + ".partial"), "no half-done folder left")

    var wrong = files
    wrong[1] = Clap.ModelFile(path: files[1].path, size: files[1].size, sha256: String(repeating: "0", count: 64), source: files[1].source)
    let other = dir.appendingPathComponent("Other/CLAP", isDirectory: true)
    do {
        try await Clap.install(files: wrong, into: other) { _ in }
        check(false, "a file that is not the expected one stops the install")
    } catch {
        check(error is Clap.InstallError, "it says the file is not the expected one: \(error)")
    }
    check(!FileManager.default.fileExists(atPath: other.path), "and no model is put in place")
    check(FileManager.default.fileExists(atPath: other.path + ".partial/a.bin"), "the good file is kept for the next attempt")
    Clap.remove(folder: folder)
    check(!Clap.isInstalled(in: folder, files: files), "removed")
}

/// Points are stored per sound, made again when the file changes, and a file that cannot be read is not retried.
private func testClapCatalogue(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("clap-catalogue")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    for name in ["a.wav", "b.wav", "c.wav"] {
        try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, ?, ?, 'wav', 1, 1, 1)",
                   [.text("/R/\(name)"), .text(name)])
    }
    equal(try repo.pendingClap(rootIDs: [1]).count, 3, "all three wait")
    equal(try repo.pendingClap(rootIDs: []).count, 0, "no folder, nothing")
    let point = Clap.normalized((0..<Clap.dimension).map { Float($0 % 7) - 3 })!
    try repo.saveClap([(1, 1, point), (2, 1, nil)])
    equal(try repo.pendingClap(rootIDs: [1]).map(\.id), [3], "a point, and a file that could not be read, are both kept")
    equal(try repo.clapCount(), 1, "one point")
    equal(try repo.clapEntries().map(\.id), [1], "only real points are compared")
    let stored = try repo.clapVector(for: 1) ?? []
    check(zip(stored, point).reduce(0) { $0 + $1.0 * $1.1 } > 0.999, "the stored point")
    try db.run("UPDATE sounds SET file_mtime = 2 WHERE id = 1")
    equal(try repo.pendingClap(rootIDs: [1]).map(\.id), [1, 3], "a changed file is heard again")
    try db.run("DELETE FROM sounds WHERE id = 1")
    equal(try repo.clapCount(), 0, "a removed sound takes its point with it")
}

/// A v23 catalogue gains the table for the points.
private func testMigrationFromV23(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("clap-v23")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV23)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 23, "fixture is v23")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
        try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, '/R/a.wav', 'a.wav', 'wav', 1, 1, 1)")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    equal(try repo.pendingClap(rootIDs: [1]).count, 1, "the sound waits for its point")
}

let clapTests: [TestCase] = [
    ("clap picture", testClapMel),
    ("clap tokenizer", testClapTokenizer),
    ("clap points and ranking", testClapPoints),
    ("clap windows", testClapWindows),
    ("clap install", testClapInstall),
    ("clap in the catalogue", testClapCatalogue),
    ("migration from v23", testMigrationFromV23),
]
