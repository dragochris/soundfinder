import Foundation
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
let schema = URL(fileURLWithPath: CommandLine.arguments[1])
// 1. migrate a v1 database
let db = try DatabaseManager(url: URL(fileURLWithPath: "/private/tmp/claude-501/harness/m/old.db"), schemaURL: schema)
let repo = SoundRepository(db: db)
let v = try db.query("PRAGMA user_version") { Int($0.int(0)) }[0]
check(v == 2, "migrated to version 2")
let cats = try repo.categories()
check(cats.map(\.code) == ["DOOR", "WATR"] && cats[0].count == 1, "existing category carried over: \(cats)")
let door = cats[0].id, water = cats[1].id
let sounds = try repo.search("")
let splash = sounds.first { $0.fileName == "Splash.wav" }!, slam = sounds.first { $0.fileName == "Door slam.wav" }!
// 2. several categories on one sound, filter
try repo.assignCategory(water, to: slam.id)
try repo.assignCategory(water, to: slam.id)   // duplicate ignored
try repo.assignCategory(water, to: splash.id)
check(try repo.categoriesBySound()[slam.id]?.count == 2, "sound has two categories, no duplicate row")
check(try repo.search("", categoryIDs: [door]).map(\.fileName) == ["Door slam.wav"], "filter DOOR")
check(try repo.search("", categoryIDs: [water]).count == 2, "filter WATR")
check(try repo.search("", categoryIDs: [door, water]).count == 2, "DOOR or WATR, sound counted once")
check(try repo.search("splash", categoryIDs: [door]).isEmpty, "text + category combine")
try repo.unassignCategory(water, from: slam.id)
check(try repo.search("", categoryIDs: [water]).map(\.fileName) == ["Splash.wav"], "unassign")
try repo.deleteCategory(water)
check(try repo.categoriesBySound()[splash.id] == nil, "deleting category removes assignments")
// 3. fresh database
let fresh = try DatabaseManager(url: URL(fileURLWithPath: "/private/tmp/claude-501/harness/m/new.db"), schemaURL: schema)
check(try fresh.query("PRAGMA user_version") { Int($0.int(0)) }[0] == 2, "fresh install is v2")
