import Foundation

// Schema v21 and the rooms: Music tags and loop information read from files, the track or sample proposal and
// decision, and the room filters and counts.

private func appendChunk(_ url: URL, id: String, body: Data) throws {
    var data = try Data(contentsOf: url)
    data.append(contentsOf: Array(id.utf8))
    withUnsafeBytes(of: UInt32(body.count).littleEndian) { data.append(contentsOf: $0) }
    data.append(body)
    if body.count % 2 == 1 { data.append(0) }
    let riffSize = UInt32(data.count - 8).littleEndian
    withUnsafeBytes(of: riffSize) { data.replaceSubrange(4..<8, with: $0) }
    try data.write(to: url)
}

private func littleEndian(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

/// A RIFF INFO list with these sub-chunks.
private func info(_ fields: [(String, String)]) -> Data {
    var body = Data("INFO".utf8)
    for (id, value) in fields {
        var text = Data(value.utf8)
        text.append(0)
        body.append(contentsOf: Array(id.utf8))
        body.append(littleEndian(UInt32(text.count)))
        body.append(text)
        if text.count % 2 == 1 { body.append(0) }
    }
    return body
}

@discardableResult
private func addSound(_ db: DatabaseManager, _ name: String, kind: String, role: String = "", guess: String = "",
                      folders: String = "", duration: Double = 10, artist: String = "", album: String = "") throws -> Int64 {
    try db.run(
        """
        INSERT INTO sounds(root_id, path, file_name, format, duration, file_size, file_mtime, added_at, library, folders,
                           kind, music_role, music_role_guess, artist, album)
        VALUES(1, ?, ?, 'wav', ?, 1, 1, 1, 'R', ?, ?, ?, ?, ?, ?)
        """,
        [.text("/R/\(folders)/\(name)"), .text(name), .double(duration), .text(folders), .text(kind), .text(role),
         .text(guess), .text(artist), .text(album)])
    return try db.query("SELECT last_insert_rowid()") { $0.int(0) }.first ?? 0
}

private func makeRepository(_ ctx: Context, _ name: String) throws -> (URL, DatabaseManager, SoundRepository) {
    let dir = try makeTempDirectory(name)
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    return (dir, db, SoundRepository(db: db))
}

private func names(in room: Room?, unclassified: Bool = false, _ repo: SoundRepository) throws -> [String] {
    var filters = SearchFilters()
    filters.room = room
    filters.unclassifiedOnly = unclassified
    return try repo.search(SearchQuery(), filters: filters).map(\.fileName).sorted()
}

/// A v20 catalogue gains the Music columns, and keeps its sounds as they were.
private func testMigrationFromV20(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("rooms-v20")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV20)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 20, "fixture is v20")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
        try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind) VALUES(1, '/R/a.wav', 'a.wav', 'wav', 1, 1, 1, 'music')")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    equal(try db.query("SELECT kind || '|' || music_role || '|' || music_role_guess || '|' || artist || '|' || loop_hint FROM sounds") { $0.text(0) },
          ["music||||0"], "the sound keeps its type and has no role yet")
    check(MetadataReader.version >= 4, "the music tags are read again on the next scan")
}

/// The proposal comes from the file's metadata first; names next; the length is only a weak clue.
private func testGuess(_ ctx: Context) async throws {
    func guess(_ name: String, folders: String = "", duration: Double? = 20, artist: String = "", album: String = "",
               genre: String = "", loop: MusicRole.LoopHint = .none) -> MusicRole.Guess {
        MusicRole.guess(MusicRole.Clues(fileName: name, folders: folders, duration: duration, artist: artist,
                                        album: album, genre: genre, loopHint: loop))
    }
    equal(guess("Groove.wav", duration: 400, artist: "X", album: "Y", loop: .loop),
          MusicRole.Guess(role: .sample, confidence: 0.9, source: "loop info"), "the file says loop: a sample, whatever else")
    equal(guess("Groove.wav", loop: .oneShot).role, .sample, "a one-shot is a sample")
    equal(guess("Sunrise.mp3", duration: 30, artist: "Bonobo", album: "Migration"),
          MusicRole.Guess(role: .track, confidence: 0.85, source: "file tags"), "artist and album: a track, even short")
    equal(guess("Sunrise.mp3", artist: "Bonobo", album: "Migration", genre: "Electronic").confidence, 0.9,
          "a genre makes it surer")
    equal(guess("Sunrise.mp3", artist: "Bonobo").confidence, 0.7, "artist alone: less sure")
    equal(guess("DH_Bass_Loop_124.mp3", artist: "Loopmasters", album: "Deep House").role, .sample,
          "a sample pack's tags do not make a loop a track")
    equal(guess("Kick 03.wav", folders: "Drums").role, .sample, "sample words in the name")
    equal(guess("Lounge", folders: "Packs/Kits", duration: 300).role, .sample, "or in the folders")
    equal(guess("Ride.wav", folders: "Drums/One Shots").role, .sample, "one shot, in two words")
    equal(guess("Fade.m4a", folders: "DJ-Kicks (John Talabot)", duration: 400).role, .track,
          "kicks in an album's folder is not a sample")
    equal(guess("Titoli.m4a", folders: "Red Hot Shot - Piero Piccioni", duration: 200, artist: "Piero Piccioni", album: "Red Hot Shot").role,
          .track, "nor shot")
    equal(guess("Kick Hard.wav", duration: 2).role, .sample, "kick in the file name still is")
    equal(guess("Clap My Heart.mp3", duration: 400).role, .track, "a sample word in a long file's name is a title")
    equal(guess("Purple Hat.mp3", duration: 178).role, .track, "also a weak one")
    equal(guess("02 - Foster The People - Pumped Up Kicks.m4a", duration: 240).role, .track,
          "unless the name is Artist - Title")
    equal(guess("DHS - Soul Stems 120bpm.wav", folders: "Packs/Deep House Stems", duration: 240).role, .sample,
          "a sample folder wins over Artist - Title")
    equal(guess("DHS - Soul Stems 120bpm.wav", duration: 20).role, .sample, "and so do sample words in a short file")
    equal(guess("03 - Daft Punk - Revolution 909.m4a", artist: "Daft Punk", album: "Homework").role, .track,
          "but not over tags and Artist - Title together")
    equal(guess("Bonobo - Kerala (Original Mix).mp3", duration: 5).role, .track, "Artist - Title: a track")
    equal(guess("Kerala Radio Edit.mp3").role, .track, "release words")
    equal(guess("Untitled.wav", genre: "House").role, .track, "a genre alone")
    equal(guess("Untitled.wav", duration: 30), MusicRole.Guess(role: .sample, confidence: 0.5, source: "length"),
          "nothing else: short is a sample, unsure")
    equal(guess("Untitled.wav", duration: 300).role, .track, "and long a track")
    check(guess("Untitled.wav", duration: 300).confidence < 0.85, "the length alone is never sure enough to confirm in one go")
}

/// Artist, album and genre from RIFF INFO, and the ACID and sampler chunks.
private func testReadingMusicTags(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("rooms-tags")
    defer { try? FileManager.default.removeItem(at: dir) }

    let tagged = dir.appendingPathComponent("tagged.wav")
    try writeWAV(tagged, seed: 1)
    try appendChunk(tagged, id: "LIST", body: info([("IART", "Bonobo"), ("IPRD", "Migration"), ("IGNR", "Electronic")]))
    var metadata = MetadataReader.read(url: tagged)
    equal([metadata.artist, metadata.album, metadata.genre], ["Bonobo", "Migration", "Electronic"], "INFO tags")
    equal(metadata.designer, "Bonobo", "the artist is still the designer, as before")
    equal(metadata.loopHint, .none, "no loop information")

    let oneShot = dir.appendingPathComponent("oneshot.wav")
    try writeWAV(oneShot, seed: 2)
    try appendChunk(oneShot, id: "acid", body: littleEndian(1) + Data(count: 20))
    equal(MetadataReader.read(url: oneShot).loopHint, .oneShot, "ACID one-shot")

    let loop = dir.appendingPathComponent("loop.wav")
    try writeWAV(loop, seed: 3)
    try appendChunk(loop, id: "acid", body: littleEndian(0) + Data(count: 20))
    equal(MetadataReader.read(url: loop).loopHint, .loop, "ACID loop")

    let sampler = dir.appendingPathComponent("sampler.wav")
    try writeWAV(sampler, seed: 4)
    var smpl = Data(count: 28)
    smpl.append(littleEndian(1))
    smpl.append(Data(count: 4 + 24))
    try appendChunk(sampler, id: "smpl", body: smpl)
    metadata = MetadataReader.read(url: sampler)
    equal(metadata.loopHint, .loop, "sampler loop points")

    let noLoops = dir.appendingPathComponent("noloops.wav")
    try writeWAV(noLoops, seed: 5)
    try appendChunk(noLoops, id: "smpl", body: Data(count: 36))
    equal(MetadataReader.read(url: noLoops).loopHint, .none, "a sampler chunk with no loops says nothing")
}

/// Proposals place Music sounds and go to Review; a decision wins; saying no to one is choosing the other; undo.
private func testRoles(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeRepository(ctx, "rooms-roles")
    defer { try? FileManager.default.removeItem(at: dir) }
    let song = try addSound(db, "Kerala.mp3", kind: "music", duration: 300, artist: "Bonobo", album: "Migration")
    let kick = try addSound(db, "Kick.wav", kind: "music", duration: 1)
    try addSound(db, "Rain.wav", kind: "foley")

    let items = try repo.pendingRoleItems()
    equal(items.map(\.soundID).sorted(), [song, kick], "only Music sounds with no proposal yet")
    try repo.storeRoleGuesses(items.map { ($0.soundID, MusicRole.guess($0.clues)) })
    equal(try repo.pendingRoleItems().count, 0, "worked out once")
    try repo.storeRoleGuesses([(kick, MusicRole.Guess(role: .sample, confidence: 0.9, source: "loop info"))])
    equal(try repo.pendingSuggestions(for: kick).map(\.confidence), [0.9], "worked out again: the proposal takes the new confidence")
    equal(try names(in: .club, repo), ["Kerala.mp3"], "the proposal places the track in Club")
    equal(try names(in: .studio, repo), ["Kick.wav"], "and the kick in Studio")
    let pending = try repo.pendingSuggestions(for: song)
    equal(pending.map { "\($0.field.rawValue)=\($0.value)" }, ["role=track"], "the proposal waits in Review")

    // no to "track" is "sample"
    let undo = try repo.decide(suggestionIDs: pending.map(\.id), accept: false)
    equal(try repo.roleState(of: song), "sample", "rejecting track makes it a sample")
    equal(try names(in: .club, repo), [], "and it leaves Club")
    try repo.apply(undo)
    equal(try repo.roleState(of: song), "", "undo takes the decision back")
    equal(try repo.pendingSuggestions(for: song).count, 1, "and the proposal is pending again")
    equal(try names(in: .club, repo), ["Kerala.mp3"], "back in Club by the proposal")

    // deciding by hand settles the proposal
    let set = try repo.setRole(.sample, soundIDs: [kick])
    equal(try repo.pendingSuggestions(for: kick).count, 0, "the matching proposal is settled")
    try repo.apply(set)
    equal(try repo.roleState(of: kick), "", "undone")
    equal(try repo.pendingSuggestions(for: kick).count, 1, "and its proposal is pending again")

    // a changed file is looked at again, a decision is not proposed over
    try repo.setRole(.track, soundIDs: [song])
    try db.run("UPDATE sounds SET music_role_guess = '' WHERE id IN (?, ?)", [.int(song), .int(kick)])
    equal(try repo.pendingRoleItems().map(\.soundID), [kick], "a decided sound is not proposed again")
    try repo.storeRoleGuesses([(song, MusicRole.Guess(role: .sample, confidence: 0.9, source: "loop info"))])
    equal(try repo.pendingSuggestions(for: song).count, 0, "no proposal over the user's decision")
    equal(try names(in: .club, repo), ["Kerala.mp3"], "the decision wins over the proposal")
}

/// Each room holds the sounds of its types; sounds with no type are only under Import's "To Classify".
private func testRoomFilters(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeRepository(ctx, "rooms-filters")
    defer { try? FileManager.default.removeItem(at: dir) }
    try addSound(db, "Track.mp3", kind: "music", role: "track")
    try addSound(db, "Guessed.mp3", kind: "music", guess: "track")
    try addSound(db, "Loop.wav", kind: "music", role: "sample", guess: "track")
    try addSound(db, "New.wav", kind: "music")
    try addSound(db, "Steps.wav", kind: "foley")
    try addSound(db, "Whoosh.wav", kind: "design")
    try addSound(db, "Crushed.wav", kind: "processed")
    try addSound(db, "Unknown.wav", kind: "")

    equal(try names(in: .club, repo), ["Guessed.mp3", "Track.mp3"], "Club: tracks, decided or proposed")
    equal(try names(in: .studio, repo), ["Loop.wav", "New.wav"], "Studio: samples, and Music not worked out yet")
    equal(try names(in: .cinema, repo), ["Crushed.wav", "Steps.wav", "Whoosh.wav"], "Cinema: the other three types")
    equal(try names(in: nil, repo).count, 8, "All: every sound")
    equal(try names(in: .importing, repo).count, 8, "Import narrows nothing by itself")
    equal(try names(in: nil, unclassified: true, repo), ["Unknown.wav"], "To Classify: no type yet")
    equal(try repo.roomCounts(), ["club": 2, "studio": 2, "cinema": 3, "": 1], "counts per room")
    check(Room.allCases.filter { $0.holds(kind: .music, role: .track) } == [.club], "a track lives in Club only")
    check(Room.cinema.holds(kind: .processed, role: nil) && !Room.studio.holds(kind: .foley, role: nil), "holds matches the SQL")
}

let roomTests: [TestCase] = [
    ("migration from v20", testMigrationFromV20),
    ("track or sample proposal", testGuess),
    ("music tags and loop information", testReadingMusicTags),
    ("track or sample decisions", testRoles),
    ("room filters and counts", testRoomFilters),
]
