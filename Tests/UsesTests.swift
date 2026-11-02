import Foundation

// How many times a sound was used (Open in, dragged out, exported): kept, listed, sorted and in list rules.

private func testMigrationFromV18(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("uses-v18")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV18)
    try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, '/R/a.wav', 'a.wav', 'wav', 1, 1, 1)")
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    let sounds = try SoundRepository(db: db).search(SearchQuery())
    check(sounds.count == 1 && sounds[0].uses == 0 && sounds[0].lastUsed == nil, "a sound never used has no uses")
}

private func testUses(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("uses")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    for name in ["door.wav", "rain.wav", "wind.wav"] {
        try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, ?, ?, 'wav', 1, 1, 1)",
                   [.text("/R/\(name)"), .text(name)])
    }
    let ids = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.fileName, $0.id) })
    let first = Date(timeIntervalSince1970: 1_000), later = Date(timeIntervalSince1970: 2_000)
    try repo.recordUse([ids["door.wav"]!, ids["rain.wav"]!], at: first)
    try repo.recordUse([ids["door.wav"]!, ids["door.wav"]!], at: later)   // the same sound twice in one go counts once
    let sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.fileName, $0) })
    equal(sounds["door.wav"]?.uses ?? -1, 2, "used twice")
    equal(sounds["door.wav"]?.lastUsed, later, "last use kept")
    equal(sounds["rain.wav"]?.uses ?? -1, 1, "used once")
    equal(sounds["wind.wav"]?.uses ?? -1, 0, "never used")

    func matching(_ rule: CollectionRule) throws -> Int { try repo.count(matching: CollectionRules(rules: [rule])) }
    equal(try matching(CollectionRule(field: .uses, op: .greaterThan, value: "1")), 1, "rule: used more than once")
    equal(try matching(CollectionRule(field: .uses, op: .equals, value: "0")), 1, "rule: never used")

    let order = ListSort.sorted(Array(sounds.values), by: "uses", ascending: false).rows.map(\.fileName)
    equal(order.first ?? "", "door.wav", "sorted by uses, most used first")
}

let usesTests: [TestCase] = [
    ("migration from v18", testMigrationFromV18),
    ("uses", testUses),
]
