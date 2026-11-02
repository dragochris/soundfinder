import Foundation
import AVFoundation
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
let base = "/private/tmp/claude-501/harness/pl"
let schema = URL(fileURLWithPath: CommandLine.arguments[1])

// ---- migration v1 -> v5 keeps data
let oldURL = URL(fileURLWithPath: "\(base)/old.db")
try? FileManager.default.removeItem(at: oldURL)
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
p.arguments = [oldURL.path, ".read \(base)/v1.sql"]; try p.run(); p.waitUntilExit()
let old = try DatabaseManager(url: oldURL, schemaURL: schema)
check(try old.query("PRAGMA user_version") { Int($0.int(0)) }[0] == 8, "migrated v1 -> v8")
check(try SoundRepository(db: old).totalCount() == 5, "rows kept, none hidden")

// ---- real files through the indexer
func wav(_ u: URL) throws {
    let f = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
    let file = try AVAudioFile(forWriting: u, settings: f.settings)
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4410)!; b.frameLength = 4410
    try file.write(from: b)
}
let root = URL(fileURLWithPath: "\(base)/lib")
try? FileManager.default.removeItem(at: root)
try FileManager.default.createDirectory(at: root.appendingPathComponent("Pack"), withIntermediateDirectories: true)
for n in ["alpha", "bravo", "charlie", "delta"] { do { try wav(root.appendingPathComponent("Pack/\(n).wav")) } }

let dbURL = URL(fileURLWithPath: "\(base)/new.db")
try? FileManager.default.removeItem(at: dbURL)
let db = try DatabaseManager(url: dbURL, schemaURL: schema)
let repo = SoundRepository(db: db)
let indexer = LibraryIndexer(repository: repo)
_ = try await indexer.index(folder: root)
func list(_ f: SearchFilters = .init(), _ q: String = "") throws -> [String] {
    try repo.search(SearchQuery.parse(q), filters: f).map { $0.fileName.replacingOccurrences(of: ".wav", with: "") }
}
let all = try repo.search(SearchQuery())
let id = Dictionary(uniqueKeysWithValues: all.map { ($0.fileName.replacingOccurrences(of: ".wav", with: ""), $0.id) })
check(all.count == 4, "4 files indexed")

// ---- hide / restore
try repo.setHidden(true, soundIDs: [id["bravo"]!])
check(try list() == ["alpha", "charlie", "delta"], "hidden clip leaves the list")
let tc = try repo.totalCount(), hc = try repo.hiddenCount()
check(tc == 3 && hc == 1, "counts exclude hidden")
check(try repo.libraries().first?.count == 3, "library count excludes hidden")
var f = SearchFilters(); f.hiddenOnly = true
check(try list(f) == ["bravo"], "hidden-only view")
check(try list(.init(), "bravo").isEmpty, "hidden clip not found by search")
_ = try await indexer.index(folder: root)
check(try repo.hiddenCount() == 1, "rescan keeps it hidden")
try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)], ofItemAtPath: root.appendingPathComponent("Pack/bravo.wav").path)
let s = try await indexer.index(folder: root)
let hc2 = try repo.hiddenCount()
check(s.updated == 1 && hc2 == 1, "changed hidden file updated in place, still hidden")
try repo.setHidden(false, soundIDs: [id["bravo"]!])
check(try list().count == 4, "restore")

// ---- playlists
let pl = try repo.createPlaylist(named: " Doors ")!
check(try repo.createPlaylist(named: "doors") == pl, "same name (any case) is the same playlist")
try repo.addToPlaylist(pl, soundIDs: [id["delta"]!, id["alpha"]!, id["charlie"]!])
try repo.addToPlaylist(pl, soundIDs: [id["alpha"]!])  // already there
var pf = SearchFilters(); pf.playlistID = pl
check(try list(pf) == ["delta", "alpha", "charlie"], "playlist keeps insertion order, no duplicate: \(try list(pf))")
let inPl = try list(pf, "a")
check(inPl == ["alpha"], "search within playlist is a prefix match: \(inPl)")
check(try list(pf, "charlie") == ["charlie"], "text narrows playlist")
check(try repo.playlists().first?.count == 3, "playlist count")
try repo.setHidden(true, soundIDs: [id["alpha"]!])
let plc = try repo.playlists().first?.count, plv = try list(pf)
check(plc == 2 && plv == ["delta", "charlie"], "hidden clip leaves playlist view and count")
try repo.removeFromPlaylist(pl, soundIDs: [id["delta"]!])
check(try list(pf) == ["charlie"], "remove from playlist")
let n3 = try list().count
check(n3 == 3, "library unaffected by playlist removal (alpha still hidden)")

let other = try repo.createPlaylist(named: "Water")!
do { try repo.renamePlaylist(other, to: "DOORS"); check(false, "rename clash should throw") }
catch { check(true, "rename to existing name refused") }
try repo.renamePlaylist(other, to: "Rain")
check(try repo.playlists().map(\.name) == ["Doors", "Rain"], "rename + order by name")
try repo.deletePlaylist(pl)
let names = try repo.playlists().map(\.name), n4 = try list().count
check(names == ["Rain"] && n4 == 3, "delete playlist keeps sounds")
let rows = try db.query("SELECT COUNT(*) FROM playlist_sounds") { $0.int(0) }[0]
check(rows == 0, "playlist rows cascade")
