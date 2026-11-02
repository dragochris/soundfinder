import AVFoundation
import Foundation

// Tests for path-independent sound identity: moving and renaming files and folders keeps every
// relation, vanished files become "missing" instead of being deleted, and two live files with the
// same content are never merged. Built and run by Tests/run.sh; real WAV files in temporary
// folders, real SQLite databases, the same indexer/repository the app uses.

struct StoredRow {
    let path: String
    let rootID: Int64
    let fingerprint: String
    let fileID: Int64
    let volumeID: String
    let missing: Bool
    let size: Int64
    let modified: Double
}

/// A throw-away library: temp folder, database, repository and indexer.
final class Env {
    let dir: URL
    let root: URL
    let dbURL: URL
    let db: DatabaseManager
    let repo: SoundRepository
    let indexer: LibraryIndexer

    init(schema: URL) throws {
        dir = try makeTempDirectory("identity")
        root = dir.appendingPathComponent("music")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        dbURL = dir.appendingPathComponent("library.sqlite")
        db = try DatabaseManager(url: dbURL, schemaURL: schema)
        repo = SoundRepository(db: db)
        indexer = LibraryIndexer(repository: repo)
    }

    deinit { try? FileManager.default.removeItem(at: dir) }

    func url(_ relative: String, in base: URL? = nil) -> URL {
        (base ?? root).appendingPathComponent(relative)
    }

    func wav(
        _ relative: String, seed: Int, frames: Int = 22_050, in base: URL? = nil,
        sampleRate: Double = 22_050, channels: Int = 1, bitDepth: Int = 16, float: Bool = false
    ) throws {
        try writeWAV(
            url(relative, in: base), seed: seed, frames: frames,
            sampleRate: sampleRate, channels: channels, bitDepth: bitDepth, float: float)
    }

    func move(_ from: String, to: String, in base: URL? = nil) throws {
        let destination = url(to, in: base)
        try FileManager.default.createDirectory(
            at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: url(from, in: base), to: destination)
    }

    func copy(_ from: String, to: String) throws {
        try FileManager.default.copyItem(at: url(from), to: url(to))
    }

    func remove(_ relative: String, in base: URL? = nil) throws {
        try FileManager.default.removeItem(at: url(relative, in: base))
    }

    @discardableResult
    func scan(_ folder: URL? = nil) async throws -> IndexSummary {
        try await indexer.index(folder: folder ?? root)
    }

    func all() throws -> [Sound] {
        try repo.search(SearchQuery(), filters: SearchFilters(), limit: 100_000)
    }

    func sound(path: String) throws -> Sound? {
        try all().first { $0.path == path }
    }

    func sound(_ relative: String) throws -> Sound? {
        try sound(path: url(relative).path)
    }

    /// The sound at `relative`, or a test failure.
    func require(_ relative: String) throws -> Sound {
        guard let sound = try sound(relative) else {
            let known = try all().map(\.path).joined(separator: ", ")
            throw TestFailure(description: "no sound at \(url(relative).path); library has: \(known)")
        }
        return sound
    }

    func row(_ id: Int64) throws -> StoredRow {
        guard let row = try db.query(
            "SELECT path, root_id, fingerprint, file_id, volume_id, missing, file_size, file_mtime FROM sounds WHERE id = ?",
            [.int(id)],
            map: {
                StoredRow(
                    path: $0.text(0), rootID: $0.int(1), fingerprint: $0.text(2), fileID: $0.int(3),
                    volumeID: $0.text(4), missing: $0.int(5) != 0, size: $0.int(6), modified: $0.double(7))
            }).first else { throw TestFailure(description: "no row \(id)") }
        return row
    }

    func rowExists(_ id: Int64) throws -> Bool {
        try db.query("SELECT 1 FROM sounds WHERE id = ?", [.int(id)]) { _ in true }.count == 1
    }

    func count(_ table: String) throws -> Int {
        try db.query("SELECT COUNT(*) FROM \(table)") { Int($0.int(0)) }[0]
    }

    /// Tag, star, category, playlist, edited metadata and an analysis vector for one sound.
    func decorate(_ id: Int64, tag: String) throws {
        try repo.addTag(named: tag, to: id)
        try repo.setStarred(true, for: id)
        try repo.addCategory(code: "DOOR", label: "Doors")
        guard let category = try repo.categories().first(where: { $0.code == "DOOR" }),
              let playlist = try repo.createPlaylist(named: "Favourites") else {
            throw TestFailure(description: "could not create category/playlist")
        }
        try repo.assignCategory(category.id, to: id)
        try repo.addToPlaylist(playlist, soundIDs: [id])
        try repo.updateMetadata(
            EmbeddedMetadata(title: "Title \(tag)", description: "Desc \(tag)", designer: "Me", keywords: "kw"),
            for: id)
        let vector = [Float](repeating: 0.5, count: AudioFeatures.dimension)
        let levels = SoundLevels(loudness: -21.5, loudnessRange: 3, samplePeak: -2, truePeak: -1.8, rms: -20, centroid: 900, layout: "Mono")
        let results = try repo.pendingAnalysis().filter { $0.id == id }.map {
            SoundAnalyzer.Result(item: $0, vector: vector, levels: levels, preview: nil)
        }
        try repo.saveAnalysis(results)
    }

    /// Everything the user attached to a sound, as one comparable line.
    func relations(_ id: Int64) throws -> String {
        guard let sound = try all().first(where: { $0.id == id }) else { return "<no such sound>" }
        let tags = (try repo.tagsBySound()[id] ?? []).map(\.name).sorted()
        let categories = (try repo.categoriesBySound()[id] ?? []).map(\.code).sorted()
        var playlists: [String] = []
        for playlist in try repo.playlists() {
            var filters = SearchFilters()
            filters.playlistID = playlist.id
            if try repo.search(SearchQuery(), filters: filters).contains(where: { $0.id == id }) {
                playlists.append(playlist.name)
            }
        }
        let features = try repo.features(for: id) != nil
        let loudness = try repo.levels(for: id)?.loudness.map { String($0) } ?? "none"
        return "tags=\(tags) categories=\(categories) playlists=\(playlists) starred=\(sound.starred) "
            + "title=\(sound.title) edited=\(sound.metadataEdited) features=\(features) loudness=\(loudness)"
    }

    func isPendingAnalysis(_ id: Int64) throws -> Bool {
        try repo.pendingAnalysis().contains { $0.id == id }
    }

    func found(_ text: String) throws -> [Sound] {
        try repo.search(SearchQuery.parse(text, knownLibraries: []))
    }
}

private func makeEnv(_ schema: URL) throws -> Env { try Env(schema: schema) }

// MARK: - Tests

/// Move a file to another folder and give it another name.
private func testMoveFile(_ ctx: Context) async throws {
    let env = try makeEnv(ctx.schema)
    try env.wav("Pack/Doors/slam.wav", seed: 1)
    try env.wav("Pack/other.wav", seed: 2)
    let first = try await env.scan()
    equal(first.added, 2, "first scan adds both files")

    let slam = try env.require("Pack/Doors/slam.wav")
    try env.decorate(slam.id, tag: "wood")
    let before = try env.relations(slam.id)
    check(before.contains("features=true"), "analysis stored")
    check(try !env.isPendingAnalysis(slam.id), "analysis is current before the move")
    let fingerprint = try env.row(slam.id).fingerprint
    check(!fingerprint.isEmpty, "fingerprint is stored for a scanned file")

    try env.move("Pack/Doors/slam.wav", to: "Pack/Wood/heavy-slam.wav")
    let summary = try await env.scan()
    equal(summary.moved, 1, "one file moved")
    equal(summary.added, 0, "no new row")
    equal(summary.missing, 0, "nothing marked missing")
    equal(try env.all().count, 2, "still two sounds")

    let moved = try env.require("Pack/Wood/heavy-slam.wav")
    equal(moved.id, slam.id, "the sound keeps its id")
    equal(moved.fileName, "heavy-slam.wav", "file name follows the move")
    equal(moved.folders, "Pack/Wood", "folders follow the move")
    equal(try env.relations(moved.id), before, "tags, star, category, playlist, edited metadata, analysis kept")
    check(try !env.isPendingAnalysis(moved.id), "analysis still current after the move")
    equal(try env.row(moved.id).fingerprint, fingerprint, "fingerprint unchanged")
    check(try env.found("heavy").map(\.id) == [moved.id], "search finds the new name")
    check(try env.found("doors").isEmpty, "search no longer finds the old folder")
}

/// Rename a folder: every file in it is "new" by path, none is new by content.
private func testRenameFolder(_ ctx: Context) async throws {
    let env = try makeEnv(ctx.schema)
    for number in 1...3 { try env.wav("Pack A/take\(number).wav", seed: 10 + number) }
    try env.wav("Untouched/keep.wav", seed: 99)
    try await env.scan()

    var before: [String: (Int64, String)] = [:]
    for number in 1...3 {
        let sound = try env.require("Pack A/take\(number).wav")
        try env.decorate(sound.id, tag: "tag\(number)")
        before["take\(number).wav"] = (sound.id, try env.relations(sound.id))
    }

    try env.move("Pack A", to: "Renamed Pack")
    let summary = try await env.scan()
    equal(summary.moved, 3, "three files moved")
    equal(summary.added, 0, "no new rows")
    equal(summary.missing, 0, "nothing missing")
    equal(try env.all().count, 4, "four sounds in total")

    for (name, saved) in before {
        let sound = try env.require("Renamed Pack/\(name)")
        equal(sound.id, saved.0, "\(name) keeps its id")
        equal(sound.library, "Renamed Pack", "\(name) library follows the folder")
        equal(try env.relations(sound.id), saved.1, "\(name) keeps its relations")
    }
    equal(try env.found("renamed").count, 3, "search finds the files by the new folder name")
    equal(try env.repo.libraries().map(\.name).sorted(), ["Renamed Pack", "Untouched"], "libraries follow the rename")
}

/// Identical content must never merge two files that both exist.
private func testDuplicateContent(_ ctx: Context) async throws {
    // A copy next to the original is a second sound, not the same one.
    do {
        let env = try makeEnv(ctx.schema)
        try env.wav("a.wav", seed: 5)
        try await env.scan()
        let original = try env.require("a.wav")
        try env.decorate(original.id, tag: "orig")
        let originalRelations = try env.relations(original.id)

        try env.copy("a.wav", to: "b.wav")
        let summary = try await env.scan()
        equal(summary.added, 1, "the copy is a new sound")
        equal(summary.moved, 0, "the copy is not a move")
        let copy = try env.require("b.wav")
        check(copy.id != original.id, "two distinct ids")
        equal(try env.row(copy.id).fingerprint, try env.row(original.id).fingerprint, "same content, same fingerprint")
        equal(try env.relations(original.id), originalRelations, "original untouched")
        check(try env.relations(copy.id).contains("tags=[]"), "copy has none of the original's tags")

        let again = try await env.scan()
        equal(again.unchanged, 2, "rescan leaves both alone")
        equal(try env.all().count, 2, "still two sounds")

        // The original goes away: its row turns missing, the live copy is not touched or merged.
        try env.remove("a.wav")
        let afterDelete = try await env.scan()
        equal(afterDelete.missing, 1, "one sound missing")
        equal(afterDelete.moved, 0, "the live copy is not mistaken for the moved original")
        equal(try env.all().count, 2, "both rows kept")
        check(try env.row(original.id).missing, "original row is missing")
        check(try !env.row(copy.id).missing, "copy row is live")
        equal(try env.row(copy.id).path, env.url("b.wav").path, "copy still at its own path")
        equal(try env.relations(original.id), originalRelations, "missing original keeps its relations")
        check(try env.relations(copy.id).contains("tags=[]"), "copy still has no tags")
        try await env.scan()
        equal(try env.all().count, 2, "a later rescan changes nothing")
        check(try env.row(original.id).missing, "original is still missing")
    }

    // One of two identical live files moves: only the file that moved follows.
    do {
        let env = try makeEnv(ctx.schema)
        try env.wav("a.wav", seed: 6)
        try env.copy("a.wav", to: "b.wav")
        try await env.scan()
        let a = try env.require("a.wav"), b = try env.require("b.wav")
        try env.decorate(a.id, tag: "A")
        try env.repo.addTag(named: "B", to: b.id)

        try env.move("a.wav", to: "sub/c.wav")
        let summary = try await env.scan()
        equal(summary.moved, 1, "one move")
        equal(summary.added, 0, "no new row")
        equal(try env.require("sub/c.wav").id, a.id, "moved file keeps A's row")
        equal(try env.require("b.wav").id, b.id, "the other copy keeps its row")
        check(try env.relations(b.id).contains("tags=[\"B\"]"), "B keeps only its own tag")
    }

    // A folder holding two identical files is renamed: each file gets its own row back.
    do {
        let env = try makeEnv(ctx.schema)
        try env.wav("X/a.wav", seed: 7)
        try env.copy("X/a.wav", to: "X/b.wav")
        try await env.scan()
        let a = try env.require("X/a.wav"), b = try env.require("X/b.wav")
        try env.repo.addTag(named: "A", to: a.id)
        try env.repo.addTag(named: "B", to: b.id)

        try env.move("X", to: "Y")
        let summary = try await env.scan()
        equal(summary.moved, 2, "both files moved")
        equal(try env.require("Y/a.wav").id, a.id, "a.wav keeps its row")
        equal(try env.require("Y/b.wav").id, b.id, "b.wav keeps its row")
    }

    // Of two identical files one is deleted and the other renamed: the volume + inode decides who
    // inherits what (neither new name matches either old name).
    do {
        let env = try makeEnv(ctx.schema)
        try env.wav("X/a.wav", seed: 8)
        try env.copy("X/a.wav", to: "X/b.wav")
        try await env.scan()
        let a = try env.require("X/a.wav"), b = try env.require("X/b.wav")
        try env.repo.addTag(named: "A", to: a.id)
        try env.repo.addTag(named: "B", to: b.id)
        guard try env.row(b.id).fileID != 0, !(try env.row(b.id).volumeID.isEmpty) else {
            print("    (skipped: this volume gives no file identity)")
            return
        }

        try env.remove("X/a.wav")
        try env.move("X/b.wav", to: "X/c.wav")
        let summary = try await env.scan()
        equal(summary.moved, 1, "the renamed file moved")
        equal(summary.missing, 1, "the deleted file is missing")
        equal(try env.require("X/c.wav").id, b.id, "c.wav is B's row")
        check(try env.row(a.id).missing, "A is the missing one")
    }
}

/// A deleted file keeps its sound, marked missing, until the user removes it.
private func testDeleteFile(_ ctx: Context) async throws {
    let env = try makeEnv(ctx.schema)
    try env.wav("a.wav", seed: 21)
    try env.wav("b.wav", seed: 22)
    try env.wav("c.wav", seed: 23)
    try await env.scan()
    let a = try env.require("a.wav"), b = try env.require("b.wav"), c = try env.require("c.wav")
    try env.decorate(a.id, tag: "keepme")
    try env.decorate(c.id, tag: "doomed")
    let before = try env.relations(a.id)
    check(try env.isPendingAnalysis(b.id), "b (never analysed) still waits for analysis")

    try env.remove("a.wav")
    try env.remove("b.wav")
    try env.remove("c.wav")
    let summary = try await env.scan()
    equal(summary.missing, 3, "all three marked missing")
    equal(summary.moved, 0, "nothing moved")
    let listed = try env.all()
    equal(listed.count, 3, "missing sounds are still listed")
    check(listed.allSatisfy(\.missing), "and flagged missing")
    equal(try env.repo.missingCount(), 3, "missingCount")
    equal(try env.repo.totalCount(), 3, "totalCount keeps them")
    equal(try env.relations(a.id), before, "relations kept while missing")
    check(try !env.isPendingAnalysis(b.id), "a missing file is not queued for analysis")
    check(try env.found("keepme").map(\.id) == [a.id], "a missing sound is still searchable")
    var onlyMissing = SearchFilters()
    onlyMissing.missingOnly = true
    equal(try env.repo.search(SearchQuery(), filters: onlyMissing).count, 3, "missing filter")
    let rescan = try await env.scan()
    equal(rescan.missing, 0, "already-missing rows are not counted again")

    // The file comes back at its old path: the row is live again, same id, relations intact.
    try env.wav("a.wav", seed: 21)
    let restored = try await env.scan()
    equal(restored.moved, 0, "reappearing at the same path is not a move")
    equal(restored.added, 0, "and not a new sound")
    check(try !env.row(a.id).missing, "row is live again")
    equal(try env.relations(a.id), before, "relations intact after it came back")
    equal(try env.repo.missingCount(), 2, "b and c are still missing")
    equal(try env.count("sound_tags"), 2, "tags of a and c before removal")
    equal(try env.count("playlist_sounds"), 2, "playlist entries of a and c before removal")
    equal(try env.count("sound_features"), 2, "analysis of a and c before removal")

    // Explicit removal deletes only missing sounds, together with what hangs on them.
    let removed = try env.repo.removeMissing()
    equal(removed, 2, "two sounds removed")
    check(try !env.rowExists(b.id) && !env.rowExists(c.id), "b and c are gone")
    check(try env.rowExists(a.id), "a stays")
    equal(try env.count("sound_tags"), 1, "c's tag link cascaded away")
    equal(try env.count("playlist_sounds"), 1, "c's playlist entry cascaded away")
    equal(try env.count("sound_features"), 1, "c's analysis cascaded away")
    equal(try env.repo.missingCount(), 0, "nothing missing any more")
}

/// Rewriting a file at the same path keeps the sound, refreshes its facts, queues re-analysis.
private func testEditInPlace(_ ctx: Context) async throws {
    let env = try makeEnv(ctx.schema)
    try env.wav("edit.wav", seed: 31, frames: 22_050)
    try await env.scan()
    let sound = try env.require("edit.wav")
    try env.decorate(sound.id, tag: "edited")
    let before = try env.relations(sound.id)
    let old = try env.row(sound.id)
    check(try !env.isPendingAnalysis(sound.id), "analysis current before the edit")

    try env.wav("edit.wav", seed: 32, frames: 44_100)
    try setModified(env.url("edit.wav"), secondsFromNow: 100)
    let summary = try await env.scan()
    equal(summary.updated, 1, "updated in place")
    equal(summary.moved, 0, "not a move")
    equal(summary.added, 0, "not a new sound")
    equal(summary.missing, 0, "not missing")
    equal(try env.all().count, 1, "one sound")

    let edited = try env.require("edit.wav")
    equal(edited.id, sound.id, "same id")
    let now = try env.row(sound.id)
    check(now.fingerprint != old.fingerprint, "fingerprint follows the new content")
    check(now.size > old.size, "size follows the new content")
    check(now.modified != old.modified, "mtime follows the new content")
    equal(try env.relations(sound.id), before, "relations kept")
    check(try env.isPendingAnalysis(sound.id), "stale analysis is queued again")
    check((edited.duration ?? 0) > 1.5, "duration follows the new content")
}

/// A folder that cannot be reached (unmounted drive) keeps all its sounds, none turns missing.
private func testUnmountedRoot(_ ctx: Context) async throws {
    let env = try makeEnv(ctx.schema)
    try env.wav("a.wav", seed: 41)
    try env.wav("deep/b.wav", seed: 42)
    try await env.scan()
    let a = try env.require("a.wav")
    try env.decorate(a.id, tag: "offline")
    let before = try env.relations(a.id)

    let away = env.dir.appendingPathComponent("music-unmounted")
    try FileManager.default.moveItem(at: env.root, to: away)
    var threw = false
    do { try await env.scan() } catch IndexError.folderNotFound { threw = true }
    check(threw, "scanning an unreachable folder throws folderNotFound")
    equal(try env.all().count, 2, "sounds kept")
    check(try env.all().allSatisfy { !$0.missing }, "none marked missing")
    equal(try env.relations(a.id), before, "relations kept")

    try FileManager.default.moveItem(at: away, to: env.root)
    let back = try await env.scan()
    equal(back.unchanged, 2, "everything is found unchanged when the folder is back")
    equal(back.missing, 0, "nothing missing")
}

/// Files that move between two scanned folders keep their sound, whichever folder is scanned first.
private func testMoveBetweenRoots(_ ctx: Context) async throws {
    for sourceFirst in [true, false] {
        let env = try makeEnv(ctx.schema)
        let rootA = env.root.appendingPathComponent("A")
        let rootB = env.root.appendingPathComponent("B")
        try env.wav("x.wav", seed: 51, in: rootA)
        try env.wav("anchor.wav", seed: 52, in: rootB)
        try await env.scan(rootA)
        try await env.scan(rootB)
        let x = try env.require("A/x.wav")
        try env.decorate(x.id, tag: "traveller")
        let before = try env.relations(x.id)
        let rootAID = try env.row(x.id).rootID

        try env.move("A/x.wav", to: "B/lib/x.wav")
        let label = sourceFirst ? "source scanned first" : "destination scanned first"
        let order = sourceFirst ? [rootA, rootB] : [rootB, rootA]
        var summaries: [IndexSummary] = []
        for folder in order { summaries.append(try await env.scan(folder)) }

        equal(summaries.map(\.moved).reduce(0, +), 1, "\(label): exactly one move")
        equal(summaries.map(\.added).reduce(0, +), 0, "\(label): no new row")
        let now = try env.require("B/lib/x.wav")
        equal(now.id, x.id, "\(label): same id")
        check(try env.row(x.id).rootID != rootAID, "\(label): the row belongs to the new root")
        check(try !env.row(x.id).missing, "\(label): not missing")
        equal(try env.relations(x.id), before, "\(label): relations kept")
        equal(try env.all().count, 2, "\(label): two sounds")
    }
}

/// "Relocate…": point a missing sound at a file, with and without that file already indexed.
private func testRelocate(_ ctx: Context) async throws {
    let env = try makeEnv(ctx.schema)
    try env.wav("a.wav", seed: 61)
    try env.wav("b.wav", seed: 62)
    try await env.scan()
    let a = try env.require("a.wav")
    try env.decorate(a.id, tag: "orig")
    let b = try env.require("b.wav")

    try env.remove("a.wav")
    try await env.scan()
    check(try env.row(a.id).missing, "a is missing")

    // Case 1: the user picks a file the scan has not seen yet.
    try env.wav("Elsewhere/renamed-by-hand.wav", seed: 63)
    try await env.indexer.relocate(soundID: a.id, to: env.url("Elsewhere/renamed-by-hand.wav"))
    var row = try env.row(a.id)
    equal(row.path, env.url("Elsewhere/renamed-by-hand.wav").path, "path updated")
    check(!row.missing, "no longer missing")
    check(try env.relations(a.id).contains("tags=[\"orig\"]"), "relations kept")
    let afterScan = try await env.scan()
    equal(afterScan.added, 0, "the next scan does not add it a second time")
    equal(try env.all().count, 2, "two sounds")

    // Case 2: the picked file was already indexed as a separate sound: the two are folded.
    try env.remove("Elsewhere/renamed-by-hand.wav")
    try await env.scan()
    check(try env.row(a.id).missing, "missing again")
    try env.wav("Moved/fresh.wav", seed: 64)
    try await env.scan()
    let fresh = try env.require("Moved/fresh.wav")
    try env.repo.addTag(named: "fresh-tag", to: fresh.id)
    try await env.indexer.relocate(soundID: a.id, to: env.url("Moved/fresh.wav"))
    check(try !env.rowExists(fresh.id), "the duplicate row is gone")
    row = try env.row(a.id)
    equal(row.path, env.url("Moved/fresh.wav").path, "the missing sound took over the path")
    let relations = try env.relations(a.id)
    check(relations.contains("fresh-tag") && relations.contains("orig"), "both tags kept: \(relations)")
    equal(try env.all().count, 2, "two sounds")

    // Errors: outside every library folder, not audio.
    let outside = env.dir.appendingPathComponent("outside.wav")
    try writeWAV(outside, seed: 65)
    var outsideError = false
    do { try await env.indexer.relocate(soundID: b.id, to: outside) } catch IndexError.notInLibrary { outsideError = true }
    check(outsideError, "a file outside the library folders is refused")
    let text = env.url("notes.txt")
    try Data("hello".utf8).write(to: text)
    var textError = false
    do { try await env.indexer.relocate(soundID: b.id, to: text) } catch IndexError.notAudioFile { textError = true }
    check(textError, "a non-audio file is refused")
    equal(try env.row(b.id).path, env.url("b.wav").path, "refused relocations change nothing")
}

/// Rows from a v8 database keep everything through the migration, and gain identity on the next scan.
private func testMigrationFromV8(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("identity-v8")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("music")
    let fileA = root.appendingPathComponent("Pack/a.wav")
    let fileB = root.appendingPathComponent("Pack/b.wav")
    try writeWAV(fileA, seed: 71)
    try writeWAV(fileB, seed: 72)
    let dbURL = dir.appendingPathComponent("library.sqlite")

    // A database exactly as v8 left it.
    do {
        let old = try DatabaseManager(url: dbURL, schemaURL: ctx.schemaV8)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 8, "fixture is a v8 database")
        check(try old.query("PRAGMA table_info(sounds)") { $0.text(1) }.contains("missing") == false, "v8 has no missing column")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES(?, 1)", [.text(root.path)])
        for (file, version) in [(fileA, MetadataReader.version), (fileB, 0)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
            let size = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            try old.run(
                """
                INSERT INTO sounds(root_id, path, file_name, format, duration, sample_rate, channels,
                                   file_size, file_mtime, added_at, library, folders, starred, meta_version)
                VALUES(1, ?, ?, 'wav', 1.0, 22050, 1, ?, ?, 1, 'Pack', 'Pack', 1, ?)
                """,
                [.text(file.path), .text(file.lastPathComponent), .int(size), .double(modified), .int(Int64(version))])
        }
        try old.run("INSERT INTO tags(name) VALUES('legacy')")
        try old.run("INSERT INTO sound_tags(sound_id, tag_id) VALUES(1, 1), (2, 1)")
        try old.run("INSERT INTO playlists(name, created_at) VALUES('Old list', 1)")
        try old.run("INSERT INTO playlist_sounds(playlist_id, sound_id, position, added_at) VALUES(1, 1, 1, 1), (1, 2, 2, 1)")
    }

    // Opening it with the current code migrates it.
    let db = try DatabaseManager(url: dbURL, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated to the current version")
    let columns = try db.query("PRAGMA table_info(sounds)") { $0.text(1) }
    for column in ["volume_id", "file_id", "fingerprint", "missing", "bit_depth"] {
        check(columns.contains(column), "column \(column) exists after migration")
    }
    let migrated = try repo.search(SearchQuery())
    equal(migrated.count, 2, "rows survive the migration")
    check(migrated.allSatisfy { !$0.missing && $0.starred }, "existing rows are live and keep their star")
    equal(try db.query("SELECT COUNT(*) FROM sounds WHERE fingerprint = ''") { Int($0.int(0)) }[0], 2,
          "identity is empty until a scan")
    equal(try repo.tagsBySound().values.flatMap { $0 }.count, 2, "tags survive")

    // The next scan fills in identity: one row is unchanged (identity only), one is re-read.
    let indexer = LibraryIndexer(repository: repo)
    let summary = try await indexer.index(folder: root)
    equal(summary.unchanged, 1, "an unchanged row is only given an identity")
    equal(summary.updated, 1, "a row with an older metadata version is re-read")
    equal(summary.added, 0, "no new rows")
    equal(summary.moved, 0, "nothing moved")
    equal(summary.missing, 0, "nothing missing")
    let ids = try repo.search(SearchQuery()).map(\.id).sorted()
    equal(ids, [1, 2], "ids unchanged")
    equal(try db.query("SELECT COUNT(*) FROM sounds WHERE fingerprint != '' AND file_id != 0") { Int($0.int(0)) }[0], 2,
          "both rows now have an identity")

    // And from then on a rename is recognised even though the database is an upgraded one.
    try FileManager.default.createDirectory(
        at: root.appendingPathComponent("Renamed"), withIntermediateDirectories: true)
    try FileManager.default.moveItem(at: fileA, to: root.appendingPathComponent("Renamed/a-new.wav"))
    let afterMove = try await indexer.index(folder: root)
    equal(afterMove.moved, 1, "post-migration move recognised")
    equal(afterMove.added, 0, "no new row")
    let moved = try repo.search(SearchQuery()).first { $0.fileName == "a-new.wav" }
    equal(moved?.id ?? 0, 1, "keeps its old id")
    check((try repo.tagsBySound()[1] ?? []).map(\.name) == ["legacy"], "keeps its tag")
}

/// The fingerprint itself: head, tail and size count; the middle of a large file does not.
private func testFingerprint(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("identity-fp")
    defer { try? FileManager.default.removeItem(at: dir) }

    var bytes = [UInt8](repeating: 0, count: 300_000)
    for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ index >> 8) }
    let file = dir.appendingPathComponent("big.bin")
    func write(_ data: [UInt8]) throws { try Data(data).write(to: file) }

    try write(bytes)
    let base = FileIdentity.fingerprint(of: file)
    check(base.hasPrefix("300000:"), "fingerprint starts with the size: \(base)")

    var middle = bytes; middle[150_000] ^= 0xFF
    try write(middle)
    equal(FileIdentity.fingerprint(of: file), base, "a change in the middle of a large file is not seen")

    var head = bytes; head[10] ^= 0xFF
    try write(head)
    check(FileIdentity.fingerprint(of: file) != base, "a change in the first 64 KB is seen")

    var tail = bytes; tail[299_990] ^= 0xFF
    try write(tail)
    check(FileIdentity.fingerprint(of: file) != base, "a change in the last 64 KB is seen")

    try write(Array(bytes.prefix(299_999)))
    check(FileIdentity.fingerprint(of: file) != base, "a different size is seen")

    var small = [UInt8](repeating: 7, count: 1_000)
    try write(small)
    let smallPrint = FileIdentity.fingerprint(of: file)
    small[500] = 8
    try write(small)
    check(FileIdentity.fingerprint(of: file) != smallPrint, "a small file is hashed whole")

    try write([])
    equal(FileIdentity.fingerprint(of: file), "", "an empty file has no fingerprint")
    equal(FileIdentity.fingerprint(of: dir.appendingPathComponent("nope.bin")), "", "an unreadable file has none")

    // Identity survives a rename.
    try write(bytes)
    let before = FileIdentity.read(url: file)
    let renamed = dir.appendingPathComponent("renamed.bin")
    try FileManager.default.moveItem(at: file, to: renamed)
    let after = FileIdentity.read(url: renamed)
    equal(after, before, "volume, inode and fingerprint are unchanged by a rename")
    check(after.fileID != 0, "an inode is reported")
}

/// Empty files all look alike, so they are never treated as one file that moved.
private func testEmptyFilesAreNotMatched(_ ctx: Context) async throws {
    let env = try makeEnv(ctx.schema)
    try Data().write(to: env.url("empty1.wav"))
    try await env.scan()
    let first = try env.require("empty1.wav")
    try env.remove("empty1.wav")
    try Data().write(to: env.url("empty2.wav"))
    let summary = try await env.scan()
    equal(summary.added, 1, "the second empty file is new")
    equal(summary.moved, 0, "not a move")
    equal(summary.missing, 1, "the first one is missing")
    check(try env.row(first.id).missing, "first row missing")
}

/// A v9 database gains bit_depth, and the next scan fills it in for rows read by the older reader.
private func testMigrationFromV9(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("identity-v9")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("music")
    let file = root.appendingPathComponent("a.wav")
    try writeWAV(file, seed: 81, sampleRate: 48_000, channels: 2, bitDepth: 24)
    let dbURL = dir.appendingPathComponent("library.sqlite")

    do {
        let old = try DatabaseManager(url: dbURL, schemaURL: ctx.schemaV9)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 9, "fixture is a v9 database")
        check(try !old.query("PRAGMA table_info(sounds)") { $0.text(1) }.contains("bit_depth"), "v9 has no bit_depth")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES(?, 1)", [.text(root.path)])
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        try old.run(
            """
            INSERT INTO sounds(root_id, path, file_name, format, duration, sample_rate, channels,
                               file_size, file_mtime, added_at, library, folders, meta_version, fingerprint)
            VALUES(1, ?, 'a.wav', 'wav', 0.46, 48000, 2, ?, ?, 1, 'music', '', 1, 'x')
            """,
            [.text(file.path), .int((attributes[.size] as? NSNumber)?.int64Value ?? 0),
             .double((attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)])
    }

    let db = try DatabaseManager(url: dbURL, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated to the current version")
    let before = try repo.search(SearchQuery()).first
    check(before?.bitDepth == nil, "bit depth is empty until the next scan")
    equal(before?.sampleFormat ?? "", "48 kHz", "rate alone is shown while the bit depth is unknown")

    let summary = try await LibraryIndexer(repository: repo).index(folder: root)
    equal(summary.updated, 1, "the row read by the older reader is re-read")
    let after = try repo.search(SearchQuery()).first
    equal(after?.id ?? 0, 1, "same sound")
    equal(after?.bitDepth ?? 0, 24, "bit depth filled in")
    equal(after?.sampleFormat ?? "", "48 kHz · 24 bit", "sample format text")
    equal(after?.channelLabel ?? "", "Stereo", "channel label")
}

/// Sample rate, bit depth and channels are read from the files and shown as text.
private func testAudioFormats(_ ctx: Context) async throws {
    let env = try makeEnv(ctx.schema)
    try env.wav("cd.wav", seed: 91, sampleRate: 44_100, channels: 2, bitDepth: 16)
    try env.wav("hires.wav", seed: 92, sampleRate: 96_000, channels: 2, bitDepth: 24)
    try env.wav("mono.wav", seed: 93, sampleRate: 48_000, channels: 1, bitDepth: 24)
    try env.wav("float.wav", seed: 94, sampleRate: 48_000, channels: 6, bitDepth: 32, float: true)
    try await env.scan()

    let cd = try env.require("cd.wav")
    equal(cd.sampleFormat, "44.1 kHz · 16 bit", "CD quality")
    equal(cd.channelLabel, "Stereo", "stereo")
    let hires = try env.require("hires.wav")
    equal(hires.sampleFormat, "96 kHz · 24 bit", "96/24")
    equal(AudioFormatText.compact(sampleRate: hires.sampleRate, bitDepth: hires.bitDepth), "96|24", "compact readout")
    let mono = try env.require("mono.wav")
    equal(mono.channelLabel, "Mono", "mono")
    equal(mono.bitDepth ?? 0, 24, "24 bit mono")
    let surround = try env.require("float.wav")
    equal(surround.channelLabel, "5.1", "six channels")
    equal(surround.bitDepth ?? 0, 32, "32 bit float")

    equal(AudioFormatText.kilohertz(22_050), "22.05", "22.05 kHz")
    equal(AudioFormatText.kilohertz(88_200), "88.2", "88.2 kHz")
    equal(AudioFormatText.sampleFormat(sampleRate: nil, bitDepth: 24), "", "nothing known")
    equal(AudioFormatText.channels(3), "3 ch", "odd channel count")
    check(hires.sampleFormatSort > cd.sampleFormatSort, "higher rate sorts after lower")
}

// MARK: - List

let identityTests: [TestCase] = [
    ("fingerprint", testFingerprint),
    ("migration from v8", testMigrationFromV8),
    ("migration from v9", testMigrationFromV9),
    ("audio formats", testAudioFormats),
    ("move file", testMoveFile),
    ("rename folder", testRenameFolder),
    ("duplicate content is never merged", testDuplicateContent),
    ("delete file", testDeleteFile),
    ("edit file in place", testEditInPlace),
    ("unmounted folder is protected", testUnmountedRoot),
    ("move between folders", testMoveBetweenRoots),
    ("relocate", testRelocate),
    ("empty files", testEmptyFilesAreNotMatched),
]
