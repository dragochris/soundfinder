import Foundation
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
let base = "/private/tmp/claude-501/harness/s"
let schema = URL(fileURLWithPath: CommandLine.arguments[1])
let thesaurus = Thesaurus(url: URL(fileURLWithPath: CommandLine.arguments[2]))!

// ---- parser
let known = ["Golden Era Library", "ANNO 1", "Foley"]
var q = SearchQuery.parse("door -metal \"slam dunk\"", knownLibraries: known)
check(q.include == [.word("door"), .phrase(["slam", "dunk"])] && q.exclude == [.word("metal")], "include/exclude/phrase")
q = SearchQuery.parse("golden era library: cat", knownLibraries: known)
check(q.scoped == [.init(library: "Golden Era Library", isExactName: true, term: .word("cat"))] && q.include.isEmpty, "multi-word library resolved: \(q)")
q = SearchQuery.parse("door anno 1: slam", knownLibraries: known)
check(q.include == [.word("door")] && q.scoped.first?.library == "ANNO 1" && q.scoped.first?.term == .word("slam"), "library with number, keeps earlier word: \(q)")
q = SearchQuery.parse("foley:", knownLibraries: known)
check(q.scoped == [.init(library: "Foley", isExactName: true, term: nil)], "library only")
q = SearchQuery.parse("unknownlib:cat", knownLibraries: known)
check(q.scoped.first?.isExactName == false && q.scoped.first?.library == "unknownlib", "unknown library kept as typed")
q = SearchQuery.parse("\"unterminated phrase", knownLibraries: [])
check(q.include == [.phrase(["unterminated", "phrase"])], "unterminated quote")
check(SearchQuery.parse("  - ").isEmpty, "lone dash ignored")

// ---- migration v1 -> v3 and search
let dbURL = URL(fileURLWithPath: "\(base)/lib.db")
let v1 = CommandLine.arguments[3]
try? FileManager.default.removeItem(at: dbURL)
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
p.arguments = [dbURL.path, ".read \(v1)"]; try p.run(); p.waitUntilExit()
let db = try DatabaseManager(url: dbURL, schemaURL: schema)
let repo = SoundRepository(db: db)
check(try db.query("PRAGMA user_version") { Int($0.int(0)) }[0] == 8, "migrated v1 -> v8")
let all = try repo.search(SearchQuery())
check(all.count == 5, "5 sounds after migration")
check(all.first { $0.fileName == "Door slam.wav" }?.library == "ANNO 1", "library derived: \(all.map { $0.library })")
check(all.first { $0.fileName == "Loose.wav" }?.library == "x", "loose file uses root name")

func names(_ text: String, filters: SearchFilters = .init(), th: Thesaurus? = nil) throws -> [String] {
    let libs = try repo.libraries().map(\.name)
    return try repo.search(SearchQuery.parse(text, knownLibraries: libs), filters: filters, thesaurus: th).map(\.fileName).sorted()
}
check(try names("door") == ["Door creak.wav", "Door slam.wav"], "word match")
check(try names("foley") == ["Boom hit.wav", "Door creak.wav"] , "folder name searchable: \(try names("foley"))")
check(try names("door -creak") == ["Door slam.wav"], "exclude")
check(try names("-door").count == 3, "exclude only")
check(try names("\"door slam\"") == ["Door slam.wav"], "phrase")
check(try names("anno 1: door") == ["Door slam.wav"], "library-scoped word")
check(try names("foley:").count == 2, "library-only browse")
check(try names("blast").isEmpty, "no synonym without thesaurus")
check(try names("blast", th: thesaurus) == ["Boom hit.wav"], "thesaurus: blast -> boom")
check(try names("expl", th: nil).isEmpty, "unrelated prefix no match")
var f = SearchFilters(); f.disabledLibraries = ["1|ANNO 1"]
check(try names("door", filters: f) == ["Door creak.wav"], "disabled library hidden")
try repo.setStarred(true, for: all.first { $0.fileName == "Boom hit.wav" }!.id)
f = SearchFilters(); f.starredOnly = true
check(try names("", filters: f) == ["Boom hit.wav"], "starred only")

// ---- FTS stays consistent after update/delete
try db.run("UPDATE sounds SET file_name = 'Gate bang.wav' WHERE file_name = 'Door slam.wav'")
check(try names("door") == ["Door creak.wav"] && (try names("gate")) == ["Gate bang.wav"], "rename updates index")
try db.run("DELETE FROM sounds WHERE file_name = 'Gate bang.wav'")
check(try names("gate").isEmpty, "delete updates index")

// ---- did you mean
check(try repo.suggestion(for: "dor") == nil, "too short to correct")
check(try repo.suggestion(for: "creek") == "creak", "creek -> creak: \(String(describing: try repo.suggestion(for: "creek")))")
check(try repo.suggestion(for: "boom hitt") == "boom hit", "keeps good words")
check(try repo.suggestion(for: "door") == nil, "known word untouched")
check(try repo.suggestion(for: "-creek \"x\" foley:") == nil, "operators untouched")

// ---- fresh install
let fresh = try DatabaseManager(url: URL(fileURLWithPath: "\(base)/new.db"), schemaURL: schema)
check(try fresh.query("PRAGMA user_version") { Int($0.int(0)) }[0] == 8, "fresh install is v8")
