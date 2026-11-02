import Foundation
import AVFoundation

func writeWav(_ url: URL, seconds: Double) throws {
    let fmt = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    let f = try AVAudioFile(forWriting: url, settings: fmt.settings)
    let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(44100 * seconds))!
    buf.frameLength = buf.frameCapacity
    try f.write(from: buf)
}
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }

let tmp = URL(fileURLWithPath: "/private/tmp/claude-501/harness/data")
try? FileManager.default.removeItem(at: tmp)
let sub = tmp.appendingPathComponent("lib/sub")
try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
try writeWav(tmp.appendingPathComponent("lib/a.wav"), seconds: 1)
try writeWav(sub.appendingPathComponent("b.wav"), seconds: 0.5)
try "x".write(to: tmp.appendingPathComponent("lib/notes.txt"), atomically: true, encoding: .utf8)
try "junk".write(to: tmp.appendingPathComponent("lib/broken.mp3"), atomically: true, encoding: .utf8)
try FileManager.default.createSymbolicLink(at: tmp.appendingPathComponent("link"), withDestinationURL: tmp.appendingPathComponent("lib"))

let db = try DatabaseManager(url: tmp.appendingPathComponent("t.sqlite"),
                             schemaURL: URL(fileURLWithPath: CommandLine.arguments[1]))
let repo = SoundRepository(db: db)
let indexer = LibraryIndexer(repository: repo)
let lib = tmp.appendingPathComponent("lib")

var s = try await indexer.index(folder: lib)
check(s == IndexSummary(added: 3, updated: 0, removed: 0, unchanged: 0), "first scan adds 3 audio files (txt ignored, broken mp3 kept): \(s)")
check(try repo.totalCount() == 3, "3 rows")
let d = try repo.search("a").first { $0.fileName == "a.wav" }
check(d != nil && abs(d!.duration! - 1.0) < 0.01, "duration read")
check(try repo.search("broken").first?.duration == nil, "unreadable file indexed with nil duration")

s = try await indexer.index(folder: lib)
check(s == IndexSummary(added: 0, updated: 0, removed: 0, unchanged: 3), "rescan: nothing changes: \(s)")

s = try await indexer.index(folder: tmp.appendingPathComponent("link"))
check(try repo.totalCount() == 3 && s.added == 0, "same folder via symlink adds no duplicates: \(s)")

try writeWav(lib.appendingPathComponent("a.wav"), seconds: 2)
try writeWav(lib.appendingPathComponent("c.wav"), seconds: 0.2)
s = try await indexer.index(folder: lib)
check(s.updated == 1 && s.added == 1 && s.unchanged == 2, "modified + new detected: \(s)")
check(try repo.totalCount() == 4, "4 rows, no duplicates")
let a2 = try repo.search("a").first { $0.fileName == "a.wav" }!; check(abs(a2.duration! - 2.0) < 0.01, "duration updated in place")

try FileManager.default.removeItem(at: sub.appendingPathComponent("b.wav"))
s = try await indexer.index(folder: lib)
let n = try repo.totalCount(); check(s.removed == 1 && n == 3, "deleted file pruned: \(s)")

let moved = tmp.appendingPathComponent("lib_gone")
try FileManager.default.moveItem(at: lib, to: moved)
do { _ = try await indexer.index(folder: lib); check(false, "missing folder should throw") }
catch { check(try repo.totalCount() == 3, "missing folder throws and keeps rows") }
