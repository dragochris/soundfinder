import AVFoundation
import Foundation

// Schema v14 and Phase 5: automation levels, listening for music, Review in blocks, applying to similar sounds,
// and the rules learnt from decisions.

private func addSound(_ db: DatabaseManager, _ folders: String, _ name: String, kind: String = "",
                      inherited: Bool = false, review: Bool = false) throws -> Int64 {
    try db.run(
        """
        INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, library, folders, kind,
                           kind_inherited, kind_review)
        VALUES(1, ?, ?, 'wav', 1, 1, 1, ?, ?, ?, ?, ?)
        """,
        [.text("/R/\(folders.isEmpty ? "" : folders + "/")\(name)"), .text(name),
         .text(folders.split(separator: "/").first.map(String.init) ?? "R"), .text(folders), .text(kind),
         .int(inherited ? 1 : 0), .int(review ? 1 : 0)])
    return try db.query("SELECT last_insert_rowid()") { $0.int(0) }.first ?? 0
}

private func makeRepository(_ ctx: Context, _ name: String) throws -> (URL, DatabaseManager, SoundRepository) {
    let dir = try makeTempDirectory(name)
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    return (dir, db, SoundRepository(db: db))
}

/// A v13 catalogue gains the music scores and the review rules, and keeps what it had.
private func testMigrationFromV13(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("review-v13")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV13)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 13, "fixture is v13")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
        try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind, kind_review) VALUES(1, '/R/a.wav', 'a.wav', 'wav', 1, 1, 1, 'design', 1)")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    let tables = try db.query("SELECT name FROM sqlite_master WHERE type = 'table'") { $0.text(0) }
    check(tables.contains("sound_music") && tables.contains("review_rules"), "the new tables are there")
    equal(try db.query("SELECT kind || ':' || kind_review FROM sounds") { $0.text(0) }, ["design:1"], "the sounds are untouched")
}

/// Each level sets the switches it is about and leaves the others; the switches tell which level they are.
private func testAutomationLevels(_ ctx: Context) async throws {
    equal(AutomationLevel.finderOnly.setting(for: .analysis), false, "Finder only: no analysis")
    equal(AutomationLevel.finderOnly.setting(for: .suggestKind), false, "nor proposals")
    equal(AutomationLevel.finderOnly.setting(for: .suggestTags), false, "tags from folders included")
    equal(AutomationLevel.basic.setting(for: .analysis), true, "Basic: analysis")
    equal(AutomationLevel.basic.setting(for: .suggestCategories), true, "and categories from names")
    equal(AutomationLevel.basic.setting(for: .detectMusic), false, "but no listening")
    equal(AutomationLevel.full.setting(for: .detectMusic), true, "Full: listening")
    check(AutomationLevel.full.setting(for: .watchFolder) == nil, "watching folders is not part of a level")
    check(AutomationLevel.basic.setting(for: .suggestTags) == nil, "tags from folders stay as the user set them")
    for level in AutomationLevel.allCases {
        let switches = Dictionary(uniqueKeysWithValues: Automation.allCases.map { ($0, level.setting(for: $0) ?? false) })
        equal(AutomationLevel.matching { switches[$0] ?? false }, level, "\(level.title) is recognised from its switches")
    }
    check(AutomationLevel.matching { $0 == .detectMusic } == nil, "a mix of one's own is no level")
}

/// A type proposal is made only while the type is open: none, from the folder, or marked to review.
private func testKindProposalsOnlyForOpenTypes(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeRepository(ctx, "review-open")
    defer { try? FileManager.default.removeItem(at: dir) }
    let none = try addSound(db, "A", "a.wav")
    let own = try addSound(db, "A", "b.wav", kind: "foley")
    let inherited = try addSound(db, "A", "c.wav", kind: "foley", inherited: true)
    let review = try addSound(db, "A", "d.wav", kind: "design", review: true)
    let added = try repo.addSuggestions([none, own, inherited, review].map {
        NewSuggestion(soundID: $0, field: .kind, value: "music", confidence: 0.7, source: "t", sourceVersion: 1)
    })
    equal(added, 3, "no type, a folder's type and a type to review get the proposal")
    check(try repo.pendingSuggestions(for: own).isEmpty, "a type of the sound's own is not proposed over")
    equal(try repo.addSuggestions([NewSuggestion(soundID: inherited, field: .kind, value: "foley", confidence: 0.7, source: "t", sourceVersion: 1)]),
          0, "nor the type it already has")
}

/// The types to review become proposals to keep; blocks gather the same proposal per prefix, else per folder;
/// the sure ones are left for the one-step confirmation.
private func testReviewBlocks(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeRepository(ctx, "review-blocks")
    defer { try? FileManager.default.removeItem(at: dir) }
    let review = [try addSound(db, "FX/Hits", "hit 1.wav", kind: "design", review: true),
                  try addSound(db, "FX/Hits", "hit 2.wav", kind: "design", review: true)]
    let coded = [try addSound(db, "Packs/One", "ESM_door.wav"), try addSound(db, "Packs/Two", "ESM_car.wav")]
    let sure = try addSound(db, "Loops", "beat 120bpm.wav")
    try repo.addSuggestions(coded.map { NewSuggestion(soundID: $0, field: .category, value: "ESM", confidence: 0.6, source: "name-prefix", sourceVersion: 2) })
    try repo.addSuggestions([NewSuggestion(soundID: sure, field: .kind, value: "music", confidence: 0.95, source: "names", sourceVersion: 2)])
    try repo.prepareReview()
    try repo.prepareReview()   // twice changes nothing

    let blocks = try repo.reviewBlocks(below: 0.85)
    equal(blocks.count, 2, "two blocks: \(blocks.map(\.id))")
    let kept = blocks.first { $0.field == .kind }
    equal(kept?.value ?? "", "design", "the type to review is proposed to keep")
    equal(kept.map { Set($0.soundIDs) } ?? [], Set(review), "both sounds of the folder")
    check(kept?.scope == .folder(rootID: 1, path: "FX/Hits"), "a block for the folder")
    let prefix = blocks.first { $0.field == .category }
    check(prefix?.scope == .prefix("ESM") && prefix?.count == 2, "names starting ESM_ make one block across folders")
    equal(try repo.confidentSuggestionIDs(atLeast: 0.85).count, 1, "the sure proposal waits for the one-step confirmation")
    check(!blocks.contains { $0.soundIDs.contains(sure) }, "and is not in the blocks")

    // Keeping the type takes the mark away.
    _ = try repo.decide(suggestionIDs: kept?.suggestionIDs ?? [], accept: true)
    equal(try db.query("SELECT kind || ':' || kind_review FROM sounds WHERE id = ?", [.int(review[0])]) { $0.text(0) },
          ["design:0"], "accepted: the type stays, no longer to review")

    equal(Set(try repo.soundIDs(in: .folder(rootID: 1, path: "Packs"))), Set(coded), "a folder's sounds include its subfolders")
    equal(Set(try repo.soundIDs(in: .prefix("ESM"))), Set(coded), "a prefix's sounds are found by name")
}

/// Decisions become rules: a "no" is not proposed again there, a "yes" is proposed for every sound there.
private func testLearnedRules(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeRepository(ctx, "review-rules")
    defer { try? FileManager.default.removeItem(at: dir) }
    try repo.saveRule(.kind, scope: .folder(rootID: 1, path: "Drums"), value: "music", accepted: true)
    try repo.saveRule(.tag, scope: .prefix("FF"), value: "Footsteps", accepted: false)
    try repo.saveRule(.tag, scope: .prefix("FF"), value: "Footsteps", accepted: false)   // the same rule once
    let rules = try repo.reviewRules()
    equal(rules.count, 2, "rules kept")

    let items = [
        SuggestionEngine.Item(soundID: 1, fileName: "kick.wav", folders: "Drums/Kicks", duration: 1),
        SuggestionEngine.Item(soundID: 2, fileName: "FF_walk.wav", folders: "Foley", duration: 1),
        SuggestionEngine.Item(soundID: 3, fileName: "rain.wav", folders: "Ambience", duration: 1),
    ]
    let engine = [
        NewSuggestion(soundID: 1, field: .kind, value: "design", confidence: 0.6, source: "names", sourceVersion: 2),
        NewSuggestion(soundID: 2, field: .tag, value: "footsteps", confidence: 0.6, source: "folder-names", sourceVersion: 2),
        NewSuggestion(soundID: 3, field: .kind, value: "foley", confidence: 0.7, source: "names", sourceVersion: 2),
    ]
    let result = SuggestionEngine.applying(rules, to: engine, items: items, rootID: 1, fields: [.kind, .tag])
    let first = result.filter { $0.soundID == 1 }
    equal(first.map(\.value), ["music"], "a subfolder follows the folder's yes, replacing the other type")
    equal(first.first?.confidence ?? 0, SuggestionEngine.learnedConfidence, "and is sure")
    check(!result.contains { $0.soundID == 2 }, "a no for the prefix is not proposed again (in any case)")
    equal(result.filter { $0.soundID == 3 }.map(\.value), ["foley"], "elsewhere nothing changes")
    check(SuggestionEngine.applying(rules, to: engine, items: items, rootID: 2, fields: [.kind, .tag]).contains { $0.soundID == 1 && $0.value == "design" },
          "a folder rule belongs to its own scanned folder")
    check(!SuggestionEngine.applying(rules, to: engine, items: items, rootID: 1, fields: [.tag]).contains { $0.soundID == 1 && $0.value == "music" },
          "a rule for a field that is switched off proposes nothing")
}

/// Listening: scores are kept, music gets a proposal, the rest does not; a sound already listened to, or with a
/// type of its own, is not listened to again.
private func testListeningForMusic(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeRepository(ctx, "review-music")
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = try addSound(db, "Mixed", "song.wav")
    let birds = try addSound(db, "Mixed", "birds.wav", kind: "design", review: true)
    let own = try addSound(db, "Mixed", "mine.wav", kind: "foley")
    equal(Set(try repo.pendingMusic(rootIDs: [1]).map(\.id)), [song, birds], "open types are waiting to be listened to")
    check(try repo.pendingMusic(rootIDs: []).isEmpty, "nothing where listening is off")
    let proposed = try repo.saveMusic([(id: song, modified: 1, score: 0.9), (id: birds, modified: 1, score: 0.1)])
    equal(proposed, 1, "one sounds like music")
    equal(try repo.pendingSuggestions(for: song).map { "\($0.value) \($0.confidence)" }, ["music 0.9"], "proposed with the classifier's confidence")
    check(try repo.pendingSuggestions(for: birds).isEmpty, "the other is not")
    check(try repo.pendingMusic(rootIDs: [1]).isEmpty, "both are done")
    _ = own

    // The classifier itself, on a file: a score between 0 and 1; nothing for a file that is not there.
    let url = dir.appendingPathComponent("tone.wav")
    try writeConstantWAV(url, values: [0.2, 0.2], frames: 44_100 * 3)
    if let score = MusicDetector.score(url: url) {
        check(score >= 0 && score <= 1, "a score from 0 to 1: \(score)")
    } else {
        check(false, "the sound classifier gives a score")
    }
    check(MusicDetector.score(url: dir.appendingPathComponent("gone.wav")) == nil, "no score for a missing file")
}

let reviewTests: [TestCase] = [
    ("migration from v13", testMigrationFromV13),
    ("automation levels", testAutomationLevels),
    ("type proposals only for open types", testKindProposalsOnlyForOpenTypes),
    ("review blocks", testReviewBlocks),
    ("learned rules", testLearnedRules),
    ("listening for music", testListeningForMusic),
]
