import Foundation
import AVFoundation
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }

let sr = 44100.0
func write(_ name: String, seconds: Double, channels: Int = 1, gen: (Int) -> Float) -> URL {
    let url = URL(fileURLWithPath: "/private/tmp/claude-501/harness/f/\(name).wav")
    let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: AVAudioChannelCount(channels))!
    let n = Int(seconds * sr)
    do {
        let file = try! AVAudioFile(forWriting: url, settings: fmt.settings)
        let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n))!
        buf.frameLength = AVAudioFrameCount(n)
        for c in 0..<channels { for i in 0..<n { buf.floatChannelData![c][i] = gen(i) } }
        try! file.write(from: buf)
    }
    return url
}
func sine(_ hz: Double, _ amp: Float = 0.5) -> (Int) -> Float { { Float(sin(2 * .pi * hz * Double($0) / sr)) * amp } }
var seed: UInt64 = 42
func rnd() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(Int64(bitPattern: seed >> 11) % 2000 - 1000) / 1000 }

let files: [(String, URL)] = [
    ("low1", write("low1", seconds: 1.0, gen: sine(110))),
    ("low2", write("low2", seconds: 1.3, gen: sine(120, 0.45))),
    ("high", write("high", seconds: 1.0, gen: sine(6000))),
    ("noise", write("noise", seconds: 1.0) { _ in rnd() * 0.5 }),
    ("noise2", write("noise2", seconds: 0.9) { _ in rnd() * 0.4 }),
    ("click", write("click", seconds: 1.0) { $0 < 300 ? rnd() * 0.9 : 0 }),
    ("silence", write("silence", seconds: 1.0) { _ in 0 }),
    ("stereo", write("stereo", seconds: 1.0, channels: 2, gen: sine(110))),
]
var vectors: [String: [Float]] = [:]
for (name, url) in files {
    let v = AudioFeatures.extract(url: url)
    check(v != nil && v!.count == AudioFeatures.dimension, "\(name): vector of \(AudioFeatures.dimension)")
    check(v!.allSatisfy { $0.isFinite }, "\(name): all values finite")
    vectors[name] = v!
}
check(AudioFeatures.extract(url: URL(fileURLWithPath: "/nope.wav")) == nil, "unreadable -> nil")

func idx(_ n: String) -> Int64 { Int64(files.firstIndex { $0.0 == n }!) }
let index = SimilarityIndex(entries: files.map { (idx($0.0), vectors[$0.0]!) })
func ranking(_ name: String) -> [String] {
    index.rank(vectors[name]!).map { files[Int($0.id)].0 }
}
let low = ranking("low1")
check(low.first == "low1" || low[1] == "low1", "reference ranks at the top")
let pos = { (n: String) in low.firstIndex(of: n)! }
check(pos("low2") < pos("high") && pos("low2") < pos("noise"), "low sine: other low sine is closer than high sine / noise: \(low)")
check(pos("stereo") < pos("high"), "stereo copy of the same sine is close: \(low)")
let nz = ranking("noise")
check(nz.firstIndex(of: "noise2")! < nz.firstIndex(of: "low1")!, "noise: other noise closer than a sine: \(nz)")
check(index.rank(vectors["low1"]!).first!.score == 100, "self score 100")
check(index.rank([1, 2, 3]).isEmpty, "wrong-length reference -> empty")
check(SimilarityIndex(entries: []).isEmpty, "empty index")

// storage round trip
let data = SimilarityIndex.data(from: vectors["low1"]!)
check(SimilarityIndex.vector(from: data) == vectors["low1"]!, "blob round trip")

// persistence through the database
let schema = URL(fileURLWithPath: CommandLine.arguments[1])
let dbURL = URL(fileURLWithPath: "/private/tmp/claude-501/harness/f/db.sqlite")
try? FileManager.default.removeItem(at: dbURL)
let db = try DatabaseManager(url: dbURL, schemaURL: schema)
let repo = SoundRepository(db: db)
try db.run("INSERT INTO library_roots(path, added_at) VALUES('/r', 0)")
for (i, f) in files.enumerated() {
    try db.run("INSERT INTO sounds(id, root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(?, 1, ?, ?, 'wav', 1, 5, 0)",
               [.int(Int64(i)), .text(f.1.path), .text(f.0 + ".wav")])
}
check(try repo.pendingAnalysis().count == files.count, "all pending initially")
let pending = try repo.pendingAnalysis()
try repo.saveFeatures(pending.map { ($0, vectors[files[Int($0.id)].0]) })
check(try repo.pendingAnalysis().isEmpty, "none pending after save")
check(try repo.allFeatures().count == files.count, "all features load")
check(try repo.features(for: idx("low1")) == vectors["low1"], "single vector read")
try db.run("UPDATE sounds SET file_mtime = 6 WHERE id = 0")
check(try repo.pendingAnalysis().map(\.id) == [0], "changed file becomes pending again")
try repo.saveFeatures([(pending[0], nil)])
check(try repo.pendingAnalysis().isEmpty == false, "failed analysis recorded for old mtime")
let failedItem = SoundRepository.PendingAnalysis(id: 0, path: pending[0].path, modified: 6)
try repo.saveFeatures([(failedItem, nil)])
check(try repo.pendingAnalysis().isEmpty, "failed analysis not retried until the file changes")
check(try repo.allFeatures().count == files.count - 1, "failed vector excluded from index")
check(try repo.features(for: 0) == nil, "failed vector reads as nil")
try db.run("DELETE FROM sounds WHERE id = 1")
check(try db.query("SELECT COUNT(*) FROM sound_features WHERE sound_id = 1") { $0.int(0) }[0] == 0, "features cascade with the sound")

// ---- parallel analyzer
let batch = files.enumerated().map { SoundRepository.PendingAnalysis(id: Int64($0.offset), path: $0.element.1.path, modified: 5) }
let analyzed = await FeatureAnalyzer.analyze(batch + [SoundRepository.PendingAnalysis(id: 99, path: "/missing.wav", modified: 0)])
check(analyzed.count == files.count + 1, "analyzer returns every item")
check(analyzed.first { $0.item.id == 99 }!.vector == nil, "unreadable file -> nil vector")
check(zip(analyzed.dropLast(), files).allSatisfy { $0.0.vector == vectors[$0.1.0] }, "parallel results match sequential, in order")
