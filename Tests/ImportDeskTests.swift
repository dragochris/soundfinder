import Foundation

// Import's desk: the history of imports (SoundRepository+Import.swift) and new audio on cards and sticks
// (RemovableAudio.swift).

private func testImportHistory(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("import-history")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    for (name, kind, role) in [("track.mp3", "music", "track"), ("loop.wav", "music", "sample"), ("door.wav", "foley", ""), ("what.wav", "", "")] {
        try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind, music_role) VALUES(1, ?, ?, 'wav', 1, 1, 1, ?, ?)",
                   [.text("/R/" + name), .text(name), .text(kind), .text(role)])
    }

    let pack = try repo.recordImport(title: "Pack", source: "/Users/me/Downloads/Pack", soundIDs: [1, 2, 3, 4], at: Date(timeIntervalSince1970: 1_000))
    _ = try repo.recordImport(title: "Older", source: "/Volumes/CARD", soundIDs: [3], at: Date(timeIntervalSince1970: 500))
    _ = try repo.recordImport(title: "Empty", source: "/x", soundIDs: [], at: Date(timeIntervalSince1970: 2_000))

    var recent = try repo.recentImports()
    equal(recent.map(\.title), ["Pack", "Older"], "newest first; an import with no sounds is not listed")
    equal(recent.first?.total, 4, "four sounds came in")
    equal(recent.first?.rooms, ["club": 1, "studio": 1, "cinema": 1, "": 1], "where they went, room by room ('' = no type yet)")
    equal(recent.first?.source, "/Users/me/Downloads/Pack", "and where from")
    equal(try repo.recentImports(limit: 1).count, 1, "only the last ones")

    try repo.setHidden(true, soundIDs: [4])
    recent = try repo.recentImports()
    equal(recent.first?.total, 3, "a hidden sound is not counted")
    var filters = SearchFilters()
    filters.importID = pack
    equal(Set(try repo.search(SearchQuery(), filters: filters).map(\.id)), [1, 2, 3], "showing an import lists its sounds")

    try db.run("DELETE FROM sounds WHERE id = 3")
    recent = try repo.recentImports()
    equal(recent.map(\.title), ["Pack"], "an import whose sounds are all gone leaves the list")
    equal(recent.first?.total, 2, "a removed sound leaves its import")
}

private func testNewAudioOnCard(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("card")
    defer { try? FileManager.default.removeItem(at: dir) }
    let card = dir.appendingPathComponent("F6_SD")
    let known = card.appendingPathComponent("ZOOM0001.wav")
    try writeWAV(known, seed: 1)
    try writeWAV(card.appendingPathComponent("ZOOM0002.WAV"), seed: 2)
    try writeWAV(card.appendingPathComponent("FOLDER01/take3.wav"), seed: 3)
    try writeWAV(card.appendingPathComponent(".hidden.wav"), seed: 4)
    try Data("notes".utf8).write(to: card.appendingPathComponent("notes.txt"))
    let size = (try FileManager.default.attributesOfItem(atPath: known.path)[.size] as? NSNumber)?.int64Value ?? 0

    let keys: Set<String> = [RemovableAudio.key(name: "zoom0001.WAV", size: size)]
    let found = RemovableAudio.newAudio(in: card, known: keys).map(\.lastPathComponent).sorted()
    equal(found, ["ZOOM0002.WAV", "take3.wav"], "audio not in the library yet, in folders too; hidden files and others left out")
    check(RemovableAudio.newAudio(in: card, known: [], limit: 2).count <= 2, "a big disk is not read to the end")
    check(RemovableAudio.newAudio(in: dir.appendingPathComponent("nothing"), known: []).isEmpty, "a folder that is not there has nothing")

    check(RemovableAudio.holdsLibrary(card, roots: [card.appendingPathComponent("Music").path]), "a disk with a library folder on it is not a card")
    check(RemovableAudio.holdsLibrary(card, roots: [card.path]), "nor one that is a library folder")
    check(!RemovableAudio.holdsLibrary(card, roots: [dir.appendingPathComponent("F6_SD2").path, "/Users/me/Music"]), "another folder does not count")

    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, '/R/ZOOM0001.wav', 'ZOOM0001.wav', 'wav', ?, 1, 1)", [.int(size)])
    let catalogue = try SoundRepository(db: db).knownFileKeys()
    equal(RemovableAudio.newAudio(in: card, known: catalogue).count, 2, "what the catalogue has, by name and size, is not new")
}

/// A v25 catalogue gains the history of imports.
private func testMigrationFromV25(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("import-v25")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV25)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 25, "fixture is v25")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
        try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, '/R/a.wav', 'a.wav', 'wav', 1, 1, 1)")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    _ = try repo.recordImport(title: "a", source: "/R", soundIDs: [1], at: Date())
    equal(try repo.recentImports().first?.total, 1, "imports are remembered")
}

let importDeskTests: [TestCase] = [
    ("import history", testImportHistory),
    ("new audio on cards", testNewAudioOnCard),
    ("migration from v25", testMigrationFromV25),
]
