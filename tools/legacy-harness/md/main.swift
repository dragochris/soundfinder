import Foundation
import AVFoundation
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
let base = "/private/tmp/claude-501/harness/md"

func le32(_ v: Int) -> [UInt8] { [UInt8(v & 255), UInt8((v >> 8) & 255), UInt8((v >> 16) & 255), UInt8((v >> 24) & 255)] }
func be32(_ v: Int) -> [UInt8] { le32(v).reversed() }
func chunk(_ id: String, _ body: [UInt8], big: Bool = false) -> [UInt8] {
    var out = Array(id.utf8) + (big ? be32(body.count) : le32(body.count)) + body
    if body.count % 2 == 1 { out.append(0) }
    return out
}
func padded(_ s: String, _ n: Int) -> [UInt8] { var b = Array(s.utf8); b += [UInt8](repeating: 0, count: max(0, n - b.count)); return Array(b.prefix(n)) }

// WAV with bext + LIST/INFO + iXML + tiny data chunk
func makeWav(_ name: String, bext: String, originator: String, info: [(String, String)], ixml: String?) -> URL {
    var body = Array("WAVE".utf8)
    var fmt = [UInt8]()
    fmt += [1, 0, 1, 0] + le32(44100) + le32(88200) + [2, 0, 16, 0]
    body += chunk("fmt ", fmt)
    var b = padded(bext, 256) + padded(originator, 32) + [UInt8](repeating: 0, count: 602 - 288)
    body += chunk("bext", b); b = []
    var list = Array("INFO".utf8)
    for (id, value) in info { list += chunk(id, Array(value.utf8) + [0]) }
    body += chunk("LIST", list)
    if let ixml { body += chunk("iXML", Array(ixml.utf8)) }
    body += chunk("data", [UInt8](repeating: 0, count: 4410 * 2))
    let url = URL(fileURLWithPath: "\(base)/\(name).wav")
    try! Data(Array("RIFF".utf8) + le32(body.count) + body).write(to: url)
    return url
}
try? FileManager.default.removeItem(atPath: base + "/lib")
try! FileManager.default.createDirectory(atPath: base + "/lib", withIntermediateDirectories: true)
let w1 = makeWav("lib/full", bext: "Heavy wooden door slam, close mic", originator: "Mario Rossi",
                 info: [("INAM", "Door Slam Heavy"), ("IKEY", "door, wood, slam"), ("ICMT", "from INFO comment")], ixml: nil)
var m = MetadataReader.read(url: w1)
check(m.title == "Door Slam Heavy" && m.designer == "Mario Rossi" && m.keywords == "door, wood, slam", "bext + INFO: \(m)")
check(m.description == "Heavy wooden door slam, close mic", "bext description wins over INFO comment: \(m.description)")

let ix = "<?xml version=\"1.0\"?><BWFXML><USER><USER_TITLE>Rain Loop</USER_TITLE><USER_DESCRIPTION>Soft rain on leaves</USER_DESCRIPTION><USER_DESIGNER>Anna</USER_DESIGNER><USER_KEYWORDS>rain leaves ambience</USER_KEYWORDS></USER></BWFXML>"
let w2 = makeWav("lib/ixml", bext: "", originator: "", info: [], ixml: ix)
m = MetadataReader.read(url: w2)
check(m == EmbeddedMetadata(title: "Rain Loop", description: "Soft rain on leaves", designer: "Anna", keywords: "rain leaves ambience"), "iXML: \(m)")

// AIFF with NAME/AUTH/ANNO
var aiff = Array("AIFF".utf8)
aiff += chunk("COMM", [0, 1] + be32(0) + [0, 16] + [0x40, 0x0E, 0xAC, 0x44, 0, 0, 0, 0, 0, 0], big: true)
aiff += chunk("NAME", Array("Aiff Title".utf8), big: true)
aiff += chunk("AUTH", Array("Aiff Author".utf8), big: true)
aiff += chunk("ANNO", Array("Aiff note".utf8), big: true)
let aurl = URL(fileURLWithPath: "\(base)/lib/t.aiff")
try! Data(Array("FORM".utf8) + be32(aiff.count) + aiff).write(to: aurl)
m = MetadataReader.read(url: aurl)
check(m.title == "Aiff Title" && m.designer == "Aiff Author" && m.description == "Aiff note", "AIFF chunks: \(m)")

// corrupt / empty files must not crash
try! Data([0x52, 0x49, 0x46, 0x46, 0xFF, 0xFF, 0xFF, 0xFF, 0x57, 0x41, 0x56, 0x45, 0x62, 0x65, 0x78, 0x74, 0xFF, 0xFF, 0xFF, 0xFF]).write(to: URL(fileURLWithPath: "\(base)/lib/bad.wav"))
check(MetadataReader.read(url: URL(fileURLWithPath: "\(base)/lib/bad.wav")) == EmbeddedMetadata(), "corrupt wav -> empty")
check(MetadataReader.read(url: URL(fileURLWithPath: "\(base)/nope.wav")) == EmbeddedMetadata(), "missing file -> empty")

// ---- integration: migration v1 -> v7, scan seeds metadata, edits survive rescans
let schema = URL(fileURLWithPath: CommandLine.arguments[1])
let oldURL = URL(fileURLWithPath: "\(base)/old.db")
try? FileManager.default.removeItem(at: oldURL)
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
p.arguments = [oldURL.path, ".read \(base)/v1.sql"]; try p.run(); p.waitUntilExit()
let old = try DatabaseManager(url: oldURL, schemaURL: schema)
check(try old.query("PRAGMA user_version") { Int($0.int(0)) }[0] == 8, "migrated v1 -> v8")
let oldRepo = SoundRepository(db: old)
check(try oldRepo.search(SearchQuery.parse("door")).count == 2, "search still works after FTS rebuild")

// the two RIFF files have real (silent) audio? make them readable by AVAudioFile: they have 16-bit mono 44.1k PCM
let dbURL = URL(fileURLWithPath: "\(base)/new.db")
try? FileManager.default.removeItem(at: dbURL)
let db = try DatabaseManager(url: dbURL, schemaURL: schema)
let repo = SoundRepository(db: db)
let indexer = LibraryIndexer(repository: repo)
_ = try await indexer.index(folder: URL(fileURLWithPath: base + "/lib"))
func find(_ q: String) throws -> [String] { try repo.search(SearchQuery.parse(q)).map(\.fileName).sorted() }
check(try find("wooden") == ["full.wav"], "description is searchable")
check(try find("anna") == ["ixml.wav"], "designer is searchable")
check(try find("ambience") == ["ixml.wav"], "keywords are searchable")
let full = try repo.search(SearchQuery.parse("full")).first!
check(full.displayName == "Door Slam Heavy" && full.title == "Door Slam Heavy", "displayName uses embedded title")

try repo.updateMetadata(EmbeddedMetadata(title: "My Door", description: "edited text", designer: "Me", keywords: "custom"), for: full.id)
let e1 = try find("edited"), e2 = try find("wooden")
check(e1 == ["full.wav"] && e2.isEmpty, "edit replaces searchable text")
// touch the file so the scanner re-reads it
try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: base + "/lib/full.wav")
let summary = try await indexer.index(folder: URL(fileURLWithPath: base + "/lib"))
let after = try repo.search(SearchQuery.parse("full")).first!
check(summary.updated >= 1 && after.title == "My Door" && after.description == "edited text" && after.metadataEdited, "rescan keeps user edits")

try repo.revertMetadata(MetadataReader.read(url: full.url), for: full.id)
let reverted = try repo.search(SearchQuery.parse("full")).first!
let w3 = try find("wooden")
check(reverted.title == "Door Slam Heavy" && !reverted.metadataEdited && w3 == ["full.wav"], "revert restores file metadata and index")

// metadata version bump forces a re-read without file changes
try db.run("UPDATE sounds SET meta_version = 0")
let known = try repo.knownFiles(rootID: 1)
check(known.values.allSatisfy { $0.metaVersion == 0 }, "knownFiles exposes meta_version")
