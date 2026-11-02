import Foundation

// Schema v13: four types, folder types the sounds inherit, lists that are playlists and smart collections at
// once, categories from a code at the start of a file name, and the sidebar's folder tree.

/// A v12 catalogue: Cinema becomes Foley/Field, Effects becomes Sound design (to review), Musical stays Music;
/// smart collections become smart lists, their type rules renamed.
private func testMigrationFromV12(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("structure-v12")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV12)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 12, "fixture is v12")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/x', 1)")
        for (index, kind) in ["cinema", "effects", "music", ""].enumerated() {
            try old.run(
                "INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind) VALUES(1, ?, ?, 'wav', 1, 1, 1, ?)",
                [.text("/x/\(index).wav"), .text("\(index).wav"), .text(kind)])
        }
        try old.run("INSERT INTO suggestions(sound_id, field, value, confidence, source, source_version, created_at) VALUES(4, 'kind', 'effects', 0.8, 't', 1, 1)")
        try old.run("INSERT INTO playlists(name, created_at) VALUES('Rain', 1)")
        let rules = CollectionRules(rules: [CollectionRule(field: .kind, op: .equals, value: "cinema")])
        try old.run("INSERT INTO smart_collections(name, rules, created_at) VALUES('Rain', ?, 2)", [.text(rules.json)])
        try old.run("INSERT INTO smart_collections(name, rules, created_at) VALUES('Long', '{}', 3)")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    equal(try db.query("SELECT kind || ':' || kind_review FROM sounds ORDER BY id") { $0.text(0) },
          ["foley:0", "design:1", "music:0", ":0"], "Cinema → Foley/Field, Effects → Sound design to review, Music stays")
    let sounds = try repo.search(SearchQuery())
    equal(sounds.map { $0.kind?.title ?? "–" }, ["Foley/Field", "Sound design", "Music", "–"], "read back as the new types")
    check(sounds[1].kindToReview && !sounds[0].kindToReview, "the old Effects are marked to review")
    equal(try repo.pendingSuggestions(for: 4).map(\.value), ["design"], "a pending proposal is renamed too")
    let lists = try repo.playlists()
    equal(lists.map { "\($0.name) \($0.smart)" }, ["Long true", "Rain false", "Rain (Smart) true"], "smart collections are smart lists; a clashing name gets a suffix")
    equal(lists.first { $0.name == "Rain (Smart)" }?.rules.rules.first?.value ?? "", "foley", "a type rule uses the new name")
    let tables = try db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) }
    check(!tables.contains("smart_collections") && tables.contains("folders"), "smart_collections gone, folders added")
    equal(SoundKind(stored: "effects"), .design, "an old name read from a log or a rule")
}

private func insertSound(_ db: DatabaseManager, _ folders: String, _ name: String, kind: String = "") throws -> Int64 {
    try db.run(
        """
        INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, library, folders, kind)
        VALUES(1, ?, ?, 'wav', 1, 1, 1, ?, ?, ?)
        """,
        [.text("/R/\(folders.isEmpty ? "" : folders + "/")\(name)"), .text(name),
         .text(folders.split(separator: "/").first.map(String.init) ?? "R"), .text(folders), .text(kind)])
    return try db.query("SELECT last_insert_rowid()") { $0.int(0) }.first ?? 0
}

/// A folder's type reaches the sounds inside that have none of their own; the nearest typed folder wins;
/// removing a type lets them fall back; a sound's own type always wins; everything can be undone.
private func testFolderKinds(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("folder-kinds")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    let a = try insertSound(db, "Lib/A", "a.wav")
    let b = try insertSound(db, "Lib/B", "b.wav")
    let z = try insertSound(db, "Lib", "z.wav")
    let loose = try insertSound(db, "", "loose.wav")
    let own = try insertSound(db, "Lib/A", "own.wav", kind: "music")
    func kinds() throws -> [String] {
        try db.query("SELECT kind || (CASE kind_inherited WHEN 1 THEN '~' ELSE '' END) FROM sounds ORDER BY id") { $0.text(0) }
    }

    let undoLib = try repo.setFolderKind(.foley, rootID: 1, path: "Lib")
    equal(try kinds(), ["foley~", "foley~", "foley~", "", "music"], "the folder's sounds inherit; its own type wins; outside nothing")
    try repo.setFolderKind(.music, rootID: 1, path: "Lib/B")
    equal(try kinds(), ["foley~", "music~", "foley~", "", "music"], "the nearer folder wins")
    try repo.setFolderKind(.design, rootID: 1, path: "")
    equal(try kinds(), ["foley~", "music~", "foley~", "design~", "music"], "the root's type reaches the loose file")
    try repo.apply(undoLib)
    equal(try kinds(), ["design~", "music~", "design~", "design~", "music"], "undo: without Lib's type they fall back to the root's")

    try repo.setKind(.processed, soundIDs: [a])
    equal(try kinds()[0], "processed", "a type of its own")
    let undoOwn = try repo.setKind(nil, soundIDs: [a])
    equal(try kinds()[0], "design~", "removing it: the folder's type again")
    try repo.apply(undoOwn)
    equal(try kinds()[0], "processed", "undo puts the own type back")
    let undoInherited = try repo.setKind(.music, soundIDs: [b])
    try repo.apply(undoInherited)
    equal(try kinds()[1], "music~", "undo puts an inherited type back as inherited")

    try repo.setFolderKind(nil, rootID: 1, path: "")
    try repo.setFolderKind(nil, rootID: 1, path: "Lib/B")
    equal(try kinds(), ["processed", "", "", "", "music"], "no typed folder left: nothing inherited")
    equal(try db.query("SELECT COUNT(*) FROM folders") { Int($0.int(0)) }.first ?? -1, 0, "a folder row that says nothing goes")

    try repo.setFolderDisplayName("  My SFX ", rootID: 1, path: "")
    try repo.setFolderIcon("star", rootID: 1, path: "Lib")
    equal(try repo.folderEntries().map { "\($0.path)|\($0.displayName)|\($0.icon)" }, ["|My SFX|", "Lib||star"], "names and icons")
    try repo.setFolderDisplayName("", rootID: 1, path: "")
    equal(try repo.folderEntries().count, 1, "an empty name goes back to the folder's")

    try repo.setFolderKind(.foley, rootID: 1, path: "Lib")
    equal(try repo.kindCounts(), ["foley": 2, "processed": 1, "music": 1, "": 1], "counts per type")
    var filters = SearchFilters()
    filters.kind = .foley
    equal(try repo.search(SearchQuery(), filters: filters).map(\.fileName), ["b.wav", "z.wav"], "the sidebar's type filter")
    check(try repo.search(SearchQuery(), filters: filters).allSatisfy(\.kindInherited), "read back as inherited")
    _ = (z, loose, own)

    equal(SoundRepository.nearestKind(folders: "A/B/C", typed: ["A": "foley", "": "music"]), "foley", "nearest parent")
    equal(SoundRepository.nearestKind(folders: "X/Y", typed: ["A": "foley", "": "music"]), "music", "the root")
    equal(SoundRepository.nearestKind(folders: "AB/C", typed: ["A": "foley"]), "", "a name that only starts the same is not a parent")
}

/// A new file scanned into a typed folder takes the folder's type.
private func testScanInheritsKind(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("scan-kind")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    let root = dir.appendingPathComponent("SFX")
    try writeWAV(root.appendingPathComponent("Rain/one.wav"), seed: 1)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    let rootID = try db.query("SELECT id FROM library_roots") { $0.int(0) }.first ?? 0
    try repo.setFolderKind(.foley, rootID: rootID, path: "Rain")
    try writeWAV(root.appendingPathComponent("Rain/Heavy/two.wav"), seed: 2)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    equal(try repo.search(SearchQuery()).map { "\($0.fileName) \($0.kind?.rawValue ?? "-") \($0.kindInherited)" },
          ["one.wav foley true", "two.wav foley true"], "the new file in a subfolder inherits on the scan")
}

/// A code in capitals before the first underscore is proposed as a category; a UCS CatID wins when the list knows it.
private func testPrefixCategories(_ ctx: Context) async throws {
    equal(SuggestionEngine.prefixCode(inFileName: "ESM_Door slam.wav"), "ESM", "ESM_")
    equal(SuggestionEngine.prefixCode(inFileName: "FF_hit_02.wav"), "FF", "FF_")
    equal(SuggestionEngine.prefixCode(inFileName: "BBC2_rain.wav"), "BBC2", "letters and digits")
    check(SuggestionEngine.prefixCode(inFileName: "Rain_heavy_01.wav") == nil, "an ordinary word is not a code")
    check(SuggestionEngine.prefixCode(inFileName: "01_take.wav") == nil, "digits alone are not a code")
    check(SuggestionEngine.prefixCode(inFileName: "A_take.wav") == nil, "one letter is too short")
    check(SuggestionEngine.prefixCode(inFileName: "ABCDEFG_take.wav") == nil, "seven is too long")
    check(SuggestionEngine.prefixCode(inFileName: "ESM door.wav") == nil, "no underscore, no code")
    check(SuggestionEngine.prefixCode(inFileName: "ÉSM_door.wav") == nil, "only plain capitals")

    let items = [SuggestionEngine.Item(soundID: 1, fileName: "ESM_Door slam.wav", folders: "Lib", duration: 1),
                 SuggestionEngine.Item(soundID: 2, fileName: "DOORWood_Slam.wav", folders: "Lib", duration: 1)]
    let ucs = UCSCategories.parse("Category,SubCategory,CatID,CatShort\nDOORS,WOOD,DOORWood,DOOR\n")
    let proposals = SuggestionEngine.proposals(for: items, kinds: false, tags: false, categories: true, ucs: ucs)
    equal(proposals.map { "\($0.soundID) \($0.value) \($0.source)" }, ["1 ESM name-prefix", "2 DOORWood ucs-filename"], "prefix and UCS together")
    equal(SuggestionEngine.proposals(for: items, kinds: false, tags: false, categories: false, ucs: ucs).count, 0, "switched off: nothing")

    let dir = try makeTempDirectory("prefix")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    _ = try insertSound(db, "Lib", "ESM_Door slam.wav")
    try repo.addSuggestions([proposals[0]])
    equal(try repo.categoriesBySound()[1]?.count ?? 0, 0, "a proposal changes nothing")
    _ = try repo.decide(suggestionIDs: try repo.pendingSuggestionIDs(field: .category, value: "ESM"), accept: true)
    equal(try repo.categoriesBySound()[1]?.map { "\($0.code) \($0.label)" } ?? [], ["ESM ESM"], "accepted: the category is made and given")
}

/// The sidebar's tree: one node per folder, counts that include subfolders, libraries at the first level.
private func testFolderTree(_ ctx: Context) async throws {
    let counts = [FolderCount(rootID: 1, path: "Lib/A", count: 3), FolderCount(rootID: 1, path: "Lib", count: 1),
                  FolderCount(rootID: 1, path: "Other/Deep/er", count: 2), FolderCount(rootID: 1, path: "", count: 4),
                  FolderCount(rootID: 2, path: "Elsewhere", count: 9), FolderCount(rootID: 1, path: "lib b", count: 1)]
    let tree = FolderNode.tree(rootID: 1, rootPath: "/Volumes/SSD/AUDIO LIBRARY", counts: counts)
    equal(tree.name, "AUDIO LIBRARY", "the root is named after its folder")
    equal(tree.count, 11, "everything in the root, nothing from another")
    equal(tree.children?.map { "\($0.name) \($0.count)" } ?? [], ["Lib 4", "lib b 1", "Other 2"], "first level, in Finder order")
    check(tree.children?.allSatisfy(\.isLibrary) == true && !tree.isLibrary, "the first level are libraries")
    let other = tree.children?.last
    equal(other?.children?.first?.children?.first.map { "\($0.path) \($0.count)" } ?? "", "Other/Deep/er 2", "deep paths")
    check(tree.children?.first?.children?.first?.children == nil, "a folder without subfolders has no children list")
    equal(VolumeKind.of(path: "/no/such/folder"), .unavailable, "a folder that is not there")
    equal(VolumeKind.of(path: NSHomeDirectory()), .local, "the home folder is on this Mac")
}

let structureTests: [TestCase] = [
    ("migration from v12", testMigrationFromV12),
    ("folder types", testFolderKinds),
    ("scan inherits the folder type", testScanInheritsKind),
    ("categories from the name", testPrefixCategories),
    ("folder tree", testFolderTree),
]
