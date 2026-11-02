import Foundation

// Schema v15 and Phase 6: what scans changed (for Library Health), a folder that is not connected, and the search
// for missing files in a folder.

/// A v14 catalogue gains the moment a sound last changed, 0 for every sound already there.
private func testMigrationFromV14(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("health-v14")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV14)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 14, "fixture is v14")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
        try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, '/R/a.wav', 'a.wav', 'wav', 1, 1, 1)")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    equal(try db.query("SELECT changed_at FROM sounds") { $0.double(0) }, [0], "nothing counts as changed")
}

/// A scan remembers which sounds it found changed or moved; the counts and the filters see them; a folder on a
/// disk that is not there is reported as such and its sounds are left alone.
private func testScanChanges(_ ctx: Context) async throws {
    let env = try Env(schema: ctx.schema)
    try env.wav("a.wav", seed: 1)
    try env.wav("b.wav", seed: 2)
    try env.wav("c.wav", seed: 3)
    try await env.scan()
    let since = Date()
    try await Task.sleep(for: .milliseconds(20))

    try env.wav("a.wav", seed: 11, frames: 30_000)   // changed
    try env.move("b.wav", to: "Sub/b moved.wav")       // moved
    try env.wav("d.wav", seed: 4)                       // new
    let summary = try await env.scan()
    equal(summary.updated, 1, "one changed")
    equal(summary.moved, 1, "one moved")
    equal(summary.added, 1, "one new")
    equal(try env.repo.changedCount(since: since), 2, "changed and moved count as changed")
    equal(try env.repo.addedCount(since: since), 1, "the new one counts as new")
    var filters = SearchFilters()
    filters.changedAfter = since
    equal(Set(try env.repo.search(SearchQuery(), filters: filters).map(\.fileName)), ["a.wav", "b moved.wav"], "the filter lists them")

    var threw = false
    do { _ = try await env.indexer.index(folder: env.dir.appendingPathComponent("unplugged")) } catch IndexError.folderNotFound { threw = true }
    check(threw, "a folder that is not there is reported as not found")
    equal(try env.repo.missingCount(), 0, "and nothing is marked missing")
}

/// The search for missing files: same name and size, or renamed but the same content; a file with the same
/// name but other content is not taken; each file is used once.
private func testMissingFinder(_ ctx: Context) async throws {
    let env = try Env(schema: ctx.schema)
    for (name, seed) in [("door.wav", 1), ("rain.wav", 2), ("wind.wav", 3), ("twin.wav", 4)] { try env.wav(name, seed: seed) }
    try await env.scan()
    let elsewhere = env.dir.appendingPathComponent("music/Moved")
    try env.move("door.wav", to: "Moved/door.wav")                 // same name
    try env.move("rain.wav", to: "Moved/Deep/heavy rain.wav")      // renamed
    try env.remove("wind.wav")
    try env.wav("Moved/wind.wav", seed: 99)                         // same name, other sound
    try env.remove("twin.wav")
    // mark them missing without the scan finding the moves (as when the files went elsewhere)
    try env.db.run("UPDATE sounds SET missing = 1")
    let wanted = try env.repo.missingWanted()
    equal(wanted.count, 4, "four missing")

    let matches = MissingFinder.find(wanted, in: elsewhere)
    let found = Dictionary(uniqueKeysWithValues: matches.map { (env.repo.fileName(of: $0.soundID), $0) })
    equal(found["door.wav"]?.url.lastPathComponent ?? "", "door.wav", "found by name and size")
    check(found["door.wav"]?.renamed == false, "not renamed")
    equal(found["rain.wav"]?.url.lastPathComponent ?? "", "heavy rain.wav", "found by its content under another name")
    check(found["rain.wav"]?.renamed == true, "renamed")
    check(found["wind.wav"] == nil, "the same name with other content is not it")
    check(found["twin.wav"] == nil, "a file that is gone stays missing")
    equal(Set(matches.map(\.url)).count, matches.count, "each file is used once")

    for match in matches { try await env.indexer.relocate(soundID: match.soundID, to: match.url) }
    equal(try env.repo.missingCount(), 2, "relocating them leaves the other two missing")
}

extension SoundRepository {
    fileprivate func fileName(of soundID: Int64) -> String {
        (try? db.query("SELECT file_name FROM sounds WHERE id = ?", [.int(soundID)]) { $0.text(0) }.first) ?? ""
    }
}

let healthTests: [TestCase] = [
    ("migration from v14", testMigrationFromV14),
    ("scan changes", testScanChanges),
    ("missing files search", testMissingFinder),
]
