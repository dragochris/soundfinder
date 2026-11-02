import Foundation

// The "freedom" infrastructure: per-folder settings, proposals that wait for a decision, the log and undo.

/// A catalogue with one root and `count` sounds inserted directly (no files needed).
private func makeCatalog(_ ctx: Context, count: Int = 4) throws -> (dir: URL, db: DatabaseManager, repo: SoundRepository) {
    let dir = try makeTempDirectory("catalog")
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/Volumes/Test/SFX', 1)")
    for index in 1...count {
        try db.run(
            """
            INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, library, folders)
            VALUES(1, ?, ?, 'wav', 1, 1, 1, 'Lib', 'Lib/Rain')
            """,
            [.text("/Volumes/Test/SFX/Lib/Rain/s\(index).wav"), .text("s\(index).wav")])
    }
    return (dir, db, SoundRepository(db: db))
}

private func kinds(_ db: DatabaseManager) throws -> [String] {
    try db.query("SELECT kind FROM sounds ORDER BY id") { $0.text(0) }
}

/// A v10 database gains folder settings, the type column, proposals and the log.
private func testMigrationFromV10(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("catalog-v10")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV10)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 10, "fixture is v10")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/x', 1)")
        try old.run(
            "INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, '/x/a.wav', 'a.wav', 'wav', 1, 1, 1)")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated to the current version")
    equal(try db.query("SELECT settings FROM library_roots") { $0.text(0) }.first ?? "", "{}", "folders start with no own settings")
    equal(try kinds(db), [""], "existing sounds have no type")
    let tables = try db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) }
    check(tables.contains("suggestions") && tables.contains("operations"), "new tables: \(tables)")
}

/// A folder's own choice wins over the app's; with none, the app's setting (or the built-in default) applies.
private func testFolderSettings(_ ctx: Context) async throws {
    let (dir, _, repo) = try makeCatalog(ctx)
    defer { try? FileManager.default.removeItem(at: dir) }
    let defaults = UserDefaults.standard
    let key = Prefs.key(for: .suggestTags)
    let saved = defaults.object(forKey: key)
    defer { defaults.set(saved, forKey: key) }

    defaults.removeObject(forKey: key)
    equal(try repo.isEnabled(.suggestTags, rootID: 1), Automation.suggestTags.builtInDefault, "built-in default")
    defaults.set(true, forKey: key)
    check(try repo.isEnabled(.suggestTags, rootID: 1), "app-wide switch on")
    try repo.setFolderSettings(FolderSettings(overrides: [.suggestTags: false]), for: 1)
    check(try !repo.isEnabled(.suggestTags, rootID: 1), "the folder turned it off")
    check(try repo.isEnabled(.suggestTags, rootID: nil), "no folder: app-wide switch")
    equal(try repo.libraryRoots().first?.settings.overrides[.suggestTags], false, "stored and read back")
    equal(FolderSettings(json: "{\"suggestTags\":true,\"unknown\":false}").overrides, [.suggestTags: true], "unknown keys are ignored")
    try repo.setFolderSettings(FolderSettings(), for: 1)
    check(try repo.isEnabled(.suggestTags, rootID: 1), "back to the app-wide switch")
}

/// Proposals change nothing until accepted; groups are decided in one go; a "no" is not asked again;
/// everything can be undone through the log.
private func testSuggestions(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeCatalog(ctx)
    defer { try? FileManager.default.removeItem(at: dir) }
    let historyWas = UserDefaults.standard.object(forKey: Prefs.keepHistory)
    UserDefaults.standard.set(true, forKey: Prefs.keepHistory)
    defer { UserDefaults.standard.set(historyWas, forKey: Prefs.keepHistory) }

    var proposals: [NewSuggestion] = []
    for id in Int64(1)...4 {
        proposals.append(NewSuggestion(soundID: id, field: .kind, value: "foley", confidence: id <= 3 ? 0.9 : 0.4, source: "test", sourceVersion: 1))
        proposals.append(NewSuggestion(soundID: id, field: .tag, value: "Rain", confidence: 0.8, source: "folder-names", sourceVersion: 1))
    }
    proposals.append(NewSuggestion(soundID: 1, field: .kind, value: "design", confidence: 0.3, source: "test", sourceVersion: 1))
    equal(try repo.addSuggestions(proposals), 9, "stored")
    equal(try repo.addSuggestions(proposals), 0, "the same proposals are not stored twice")
    equal(try kinds(db), ["", "", "", ""], "nothing is applied while pending")
    equal(try repo.pendingSuggestionCount(), 9, "pending")

    let groups = try repo.suggestionGroups()
    equal(groups.first?.count ?? 0, 4, "largest group first")
    check(groups.contains { $0.field == .kind && $0.value == "foley" && $0.count == 4 }, "type group")
    equal(try repo.suggestionGroups(minimumConfidence: 0.5).first { $0.value == "foley" }?.count ?? 0, 3, "confidence threshold")

    // Accept "Foley/Field" for the confident ones only.
    let confident = try repo.pendingSuggestionIDs(field: .kind, value: "foley", minimumConfidence: 0.5)
    let undo = try repo.decide(suggestionIDs: confident, accept: true)
    let logID = try repo.log("suggestion", "Type Foley/Field accepted for 3 sounds", undo: undo)
    equal(try kinds(db), ["foley", "foley", "foley", ""], "applied to the three")
    equal(try repo.pendingSuggestions(for: 1).filter { $0.field == .kind }.count, 0, "the other type proposed for sound 1 is set aside")

    // Reject the tag for everyone: not applied, and not proposed again.
    let rain = try repo.pendingSuggestionIDs(field: .tag, value: "Rain")
    _ = try repo.decide(suggestionIDs: rain, accept: false)
    equal(try repo.tagsBySound().count, 0, "a rejected tag is not added")
    equal(try repo.addSuggestions(proposals.filter { $0.field == .tag }), 0, "a rejected proposal is not made again")

    // Undo the accepted type through the log.
    check(logID != nil, "logged")
    check(try repo.lastUndoableOperation()?.id == logID, "the last undoable operation")
    check(try repo.undoOperation(logID!), "undone")
    equal(try kinds(db), ["", "", "", ""], "types back to empty")
    check(try repo.pendingSuggestions(for: 1).contains { $0.value == "design" }, "the set-aside proposal is pending again")
    check(try !repo.undoOperation(logID!), "an operation is undone once")
    check(try repo.operations().first?.isUndone == true, "marked undone in the log")

    // A tag proposal for a sound that already has the tag is skipped.
    try repo.addTag(named: "Wind", to: 2)
    equal(try repo.addSuggestions([NewSuggestion(soundID: 2, field: .tag, value: "wind", confidence: 1, source: "t", sourceVersion: 1)]), 0,
          "the sound already has it (case-insensitive)")

    // Accepting a tag adds it; undoing removes it and the tag itself once unused.
    try repo.addSuggestions([NewSuggestion(soundID: 3, field: .tag, value: "Thunder", confidence: 0.7, source: "t", sourceVersion: 1)])
    let thunder = try repo.decide(suggestionIDs: try repo.pendingSuggestionIDs(field: .tag, value: "Thunder"), accept: true)
    equal(try repo.tagsBySound()[3]?.map(\.name) ?? [], ["Thunder"], "tag added")
    try repo.apply(thunder)
    check(try repo.tags().allSatisfy { $0.name != "Thunder" }, "tag removed again, and deleted when unused")

    // Accepting a category creates it if needed.
    try repo.addSuggestions([NewSuggestion(soundID: 4, field: .category, value: "WATRRain", confidence: 0.9, source: "ucs", sourceVersion: 1)])
    _ = try repo.decide(suggestionIDs: try repo.pendingSuggestionIDs(field: .category, value: "WATRRain"), accept: true)
    equal(try repo.categoriesBySound()[4]?.map(\.code) ?? [], ["WATRRain"], "category assigned")
}

/// The log keeps what was done; with history off nothing is kept.
private func testOperationsLog(_ ctx: Context) async throws {
    let (dir, _, repo) = try makeCatalog(ctx)
    defer { try? FileManager.default.removeItem(at: dir) }
    let historyWas = UserDefaults.standard.object(forKey: Prefs.keepHistory)
    defer { UserDefaults.standard.set(historyWas, forKey: Prefs.keepHistory) }

    UserDefaults.standard.set(true, forKey: Prefs.keepHistory)
    try repo.log("scan", "Scanned SFX: 4 added")
    try repo.log("error", "File not found: /x.wav", isError: true)
    try repo.log("star", "Starred 2 sounds", undo: .setStarred([1: false, 2: false]))
    equal(try repo.operations().count, 3, "three entries")
    equal(try repo.operations(errorsOnly: true).map(\.summary), ["File not found: /x.wav"], "errors only")
    check(try repo.logText().contains("ERROR\tFile not found"), "exported as text")

    try repo.setStarred(true, for: 1)
    try repo.setStarred(true, for: 2)
    let last = try repo.lastUndoableOperation()
    equal(last?.summary ?? "", "Starred 2 sounds", "undoable entry")
    check(try repo.undoOperation(last!.id), "undo")
    check(try repo.search(SearchQuery()).allSatisfy { !$0.starred }, "stars removed")

    UserDefaults.standard.set(false, forKey: Prefs.keepHistory)
    check(try repo.log("scan", "not kept") == nil, "history off: nothing recorded")
    try repo.clearLog()
    equal(try repo.operations().count, 0, "log cleared")
}

/// The UCS list is read from the user's CSV; a CatID at the start of a file name is recognised.
private func testUCS(_ ctx: Context) async throws {
    let csv = "Category,SubCategory,CatID,CatShort\nDOORS,WOOD,DOORWood,DOOR\nWATER,RAIN,\"WATRRain\",WATR\n"
    let entries = UCSCategories.parse(csv)
    equal(entries.count, 2, "two entries")
    equal(entries["DOORWOOD"]?.label ?? "", "DOORS – WOOD", "label")
    equal(UCSCategories.catID(inFileName: "DOORWood_Heavy slam_ABC_XYZ.wav", entries: entries), "DOORWood", "CatID found")
    equal(UCSCategories.catID(inFileName: "doorwood-creak.wav", entries: entries), "DOORWood", "case-insensitive")
    check(UCSCategories.catID(inFileName: "Door slam.wav", entries: entries) == nil, "an ordinary name is not a CatID")
    equal(UCSCategories.parse("no,header\n1,2").count, 0, "a file without a CatID column gives nothing")
}

let catalogTests: [TestCase] = [
    ("migration from v10", testMigrationFromV10),
    ("folder settings", testFolderSettings),
    ("suggestions", testSuggestions),
    ("operations log and undo", testOperationsLog),
    ("UCS list", testUCS),
]
