import Foundation
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
let base = "/private/tmp/claude-501/harness/q"
let schema = URL(fileURLWithPath: CommandLine.arguments[1])
let dbURL = URL(fileURLWithPath: "\(base)/lib.db")
try? FileManager.default.removeItem(at: dbURL)
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
p.arguments = [dbURL.path, ".read \(base)/v1.sql"]; try p.run(); p.waitUntilExit()

let db = try DatabaseManager(url: dbURL, schemaURL: schema)
let repo = SoundRepository(db: db)
check(try db.query("PRAGMA user_version") { Int($0.int(0)) }[0] == 8, "migrated v1 -> v8")
check(try repo.presets().isEmpty, "no presets initially")

let a = FilterState(disabledLibraries: ["1|Foley"], tags: ["wood"], categories: ["DOOR"], starredOnly: true)
try repo.savePreset(name: "  Doors only ", state: a)
var list = try repo.presets()
check(list.count == 1 && list[0].name == "Doors only" && list[0].state == a, "saved and read back (name trimmed)")

let b = FilterState(disabledLibraries: [], tags: [], categories: [], starredOnly: false)
try repo.savePreset(name: "DOORS ONLY", state: b)
list = try repo.presets()
check(list.count == 1 && list[0].state == b, "same name (any case) replaces, no duplicate")

try repo.savePreset(name: "Starred", state: FilterState(starredOnly: true))
check(try repo.presets().map(\.name) == ["Doors only", "Starred"], "ordered by name")
check(try repo.presets().first { $0.name == "Starred" }!.state.starredOnly, "starred preset state")

try repo.deletePreset(list[0].id)
check(try repo.presets().map(\.name) == ["Starred"], "deleted")

// a preset row with unreadable JSON must not break the list
try db.run("INSERT INTO filter_presets(name, filters, created_at) VALUES('Broken','not json',0)")
check(try repo.presets().count == 2, "corrupt preset tolerated")

let fresh = try DatabaseManager(url: URL(fileURLWithPath: "\(base)/new.db"), schemaURL: schema)
check(try fresh.query("PRAGMA user_version") { Int($0.int(0)) }[0] == 8, "fresh install is v8")
check(try SoundRepository(db: fresh).presets().isEmpty, "fresh has presets table")
