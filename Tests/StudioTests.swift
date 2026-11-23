import Foundation

// Schema v23: Studio's instruments (from names, by listening, decided), loops and one-shots, packs and the project
// key; Cinema's scene and take.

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

@discardableResult
private func addSample(_ db: DatabaseManager, _ name: String, folders: String = "Pack", role: String = "sample") throws -> Int64 {
    try db.run(
        """
        INSERT INTO sounds(root_id, path, file_name, format, duration, file_size, file_mtime, added_at, library, folders, kind, music_role_guess)
        VALUES(1, ?, ?, 'wav', 2, 1, 1, 1, 'R', ?, 'music', ?)
        """, [.text("/R/\(folders)/\(name)"), .text(name), .text(folders), .text(role)])
    return try db.query("SELECT last_insert_rowid()") { $0.int(0) }.first ?? 0
}

/// A v22 catalogue gains the instrument, scene and take, and finds a sound by its scene once migrated.
private func testMigrationFromV22(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("studio-v22")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV22)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 22, "fixture is v22")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
        try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, artist) VALUES(1, '/R/a.wav', 'a.wav', 'wav', 1, 1, 1, 'Bonobo')")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    equal(try repo.search(SearchQuery.parse("bonobo")).count, 1, "the artist is still searched")
    try db.run("UPDATE sounds SET scene = '12A', take = '3'")
    equal(try repo.search(SearchQuery.parse("12A")).count, 1, "the scene is searched")
    let sound = try repo.search(SearchQuery()).first
    equal([sound?.scene, sound?.take], ["12A", "3"], "loaded with the sound")
    check(sound?.instrument == nil && sound?.instrumentDecided == false, "no instrument yet")
}

/// Names say what plays: the file's own name first, two-word names, Italian words, then the folders.
private func testInstrumentNames(_ ctx: Context) async throws {
    func name(_ file: String, _ folders: String = "") -> Instrument? { Instrument.fromNames(fileName: file, folders: folders)?.instrument }
    equal(name("Kick_Hard_01.wav"), .kick, "kick")
    equal(name("Bass Drum 3.wav"), .kick, "a bass drum is a kick, not a bass")
    equal(name("Hi Hat Open.wav"), .hiHat, "hi hat in two words")
    equal(name("Cassa_dritta.wav"), .kick, "Italian: cassa")
    equal(name("Rullante 2.wav"), .snare, "rullante")
    equal(name("Sub_Bass_Am.wav"), .bass, "bass")
    equal(name("Lush Pad C.wav"), .pad, "pad")
    equal(name("Rhodes Chords.wav"), .keys, "keys before chords")
    equal(name("Vox Chop 120.wav"), .vocal, "vocal")
    equal(name("SD_MIDNIGHT_hat_stereo.wav", "PS_Samples/SD/SD_MIDNIGHT_Sample_Pack/Drum One Shots/Hat"), .hiHat,
          "a maker's code (SD_) is not a snare")
    equal(name("SD_AXE_acoustic_winds_130_Am.wav", "SD/SD_AXE_Guitar Sample Pack/Guitar Tonal Loops/Acoustic Guitars"), .guitar,
          "nor is it in the folders when they say more")
    equal(name("BD 04.wav"), .kick, "an abbreviation alone still counts")
    equal(name("Loop 01.wav", "Splice/packs/Deep House/Drum Loops"), .drums, "from the nearest folder")
    equal(Instrument.fromNames(fileName: "Kick.wav", folders: "")?.confidence, 0.85, "the file's own name is surer")
    equal(Instrument.fromNames(fileName: "01.wav", folders: "Kicks")?.confidence, 0.7, "than a folder's")
    check(name("Morning Light.wav", "Ambient") == nil, "nothing when no word says it")
    check(Instrument.classifierLabels.values.allSatisfy { Instrument.allCases.contains($0) }, "every classifier label has an instrument")
}

/// Loop or one-shot: what the file says, then the name, then the length.
private func testShapeAndPack(_ ctx: Context) async throws {
    func shape(_ hint: MusicRole.LoopHint = .none, _ name: String, _ folders: String = "", _ duration: Double? = 4) -> SampleShape? {
        SampleShape.of(loopHint: hint, fileName: name, folders: folders, duration: duration)
    }
    equal(shape(.loop, "Kick.wav"), .loop, "the ACID loop flag")
    equal(shape(.oneShot, "Drum Loop.wav"), .oneShot, "the one-shot flag wins over the name")
    equal(shape(.none, "Bass Loop 124 BPM.wav"), .loop, "a loop by name")
    equal(shape(.none, "Snare.wav", "Drums/One Shots"), .oneShot, "one shot in two words")
    equal(shape(.none, "Crash.wav", "", 0.8), .oneShot, "short is a one-shot")
    check(shape(.none, "Texture.wav", "", 12) == nil, "long and nothing said: unknown")

    equal(Pack.name(folders: "SPLICE/Splice - me/sounds/packs/Deep House Stems/DHS/Kicks", library: "SPLICE"), "Deep House Stems", "the folder after packs")
    equal(Pack.name(folders: "Samples/Vengeance Vol 2/Kicks", library: "Samples"), "Vengeance Vol 2", "else the first folder in the library")
    equal(Pack.name(folders: "", library: "Loose"), "Loose", "or the library")
}

/// The project key moves a sample by the shortest way, a minor key as its relative major.
private func testProjectKey(_ ctx: Context) async throws {
    equal(ProjectKey.shift(from: "D", to: "C"), -2, "D to C: down two")
    equal(ProjectKey.shift(from: "A", to: "C"), 3, "A to C: up three, not down nine")
    equal(ProjectKey.shift(from: "F#", to: "C"), 6, "a tritone: up six")
    equal(ProjectKey.shift(from: "Am", to: "C"), 0, "A minor in C major: nothing")
    equal(ProjectKey.shift(from: "Em", to: "Am"), 5, "E minor to A minor")
    equal(ProjectKey.shift(from: "Ebm", to: "F#"), 0, "E♭ minor is F♯ major's relative")
    check(ProjectKey.shift(from: "", to: "C") == nil, "no key, no shift")
    equal(ProjectKey.all.count, 24, "24 keys to choose from")
}

/// Proposals from names place samples and wait in Review; listening only where names said nothing; decisions,
/// rejections and undo.
private func testInstrumentProposals(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("studio-instruments")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    let repo = SoundRepository(db: db)
    let kick = try addSample(db, "Kick 01.wav")
    let texture = try addSample(db, "Texture 7.wav")
    try addSample(db, "Song.mp3", role: "track")

    let items = try repo.pendingInstrumentNames()
    equal(items.map(\.soundID), [kick, texture], "Studio samples only, not tracks")
    try repo.storeInstrumentNames(items.map { ($0.soundID, Instrument.fromNames(fileName: $0.fileName, folders: $0.folders)) })
    equal(try repo.pendingInstrumentNames().count, 0, "names are looked at once")
    var sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.id, $0) })
    equal(sounds[kick]?.instrument, .kick, "the proposal places the kick")
    check(sounds[kick]?.instrumentDecided == false, "not decided yet")
    check(sounds[texture]?.instrument == nil, "the names of the texture say nothing")
    equal(try repo.pendingSuggestions(for: kick).map { "\($0.field.rawValue)=\($0.value)" }, ["instrument=kick"], "waits in Review")

    equal(try repo.pendingInstrumentListening(rootIDs: [1], version: InstrumentDetector.version).map(\.soundID), [texture],
          "listening is for what the names left")
    let proposed = try repo.storeInstrumentListening([(texture, .pad, 0.9)], version: InstrumentDetector.version)
    equal(proposed, 1, "what it heard is proposed")
    equal(try repo.pendingSuggestions(for: texture).first?.confidence, 0.8, "never surer than 80 %")
    equal(try repo.pendingInstrumentListening(rootIDs: [1], version: InstrumentDetector.version).count, 0, "heard once")

    // accept, reject, undo
    let accept = try repo.decide(suggestionIDs: try repo.pendingSuggestions(for: kick).map(\.id), accept: true)
    sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.id, $0) })
    check(sounds[kick]?.instrumentDecided == true, "accepting decides it")
    try repo.apply(accept)
    sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.id, $0) })
    check(sounds[kick]?.instrument == .kick && sounds[kick]?.instrumentDecided == false, "undo: proposed again")
    _ = try repo.decide(suggestionIDs: try repo.pendingSuggestions(for: texture).map(\.id), accept: false)
    sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.id, $0) })
    check(sounds[texture]?.instrument == nil, "a rejected proposal no longer places the sound")

    // by hand
    let set = try repo.setInstrument(.percussion, soundIDs: [kick])
    sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.id, $0) })
    check(sounds[kick]?.instrument == .percussion && sounds[kick]?.instrumentDecided == true, "decided by hand")
    equal(try repo.pendingSuggestions(for: kick).count, 0, "the proposal is settled")
    try repo.apply(set)
    sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.id, $0) })
    equal(sounds[kick]?.instrument, .kick, "undo brings the proposal back")
    equal(try repo.pendingSuggestions(for: kick).count, 1, "and it is pending again")

    var filters = SearchFilters()
    filters.rules = CollectionRules(matchAll: true, rules: [CollectionRule(field: .instrument, op: .equals, value: "kick")])
    equal(try repo.search(SearchQuery(), filters: filters).map(\.id), [kick], "the instrument in a smart-list rule")
}

/// Scene and take from iXML and from the BWF description, scanned into the catalogue.
private func testSceneAndTake(_ ctx: Context) async throws {
    let slate = MetadataReader.sceneAndTake(iXML: "<BWFXML><SCENE>12A</SCENE><TAKE>3</TAKE></BWFXML>", bextDescription: "")
    equal([slate.scene, slate.take], ["12A", "3"], "iXML")
    let bext = MetadataReader.sceneAndTake(iXML: "", bextDescription: "zSPEED=24.000\r\nsSCENE=4B\r\nsTAKE=12\r\n")
    equal([bext.scene, bext.take], ["4B", "12"], "the BWF description")

    let dir = try makeTempDirectory("cinema-slate")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("Set")
    let file = root.appendingPathComponent("T003.wav")
    try writeWAV(file, seed: 1)
    try appendChunk(file, id: "iXML", body: Data("<?xml version=\"1.0\"?><BWFXML><SCENE>7C</SCENE><TAKE>2</TAKE></BWFXML>".utf8))
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    let sound = try repo.search(SearchQuery.parse("7C")).first
    equal([sound?.scene, sound?.take], ["7C", "2"], "scanned and found by its scene")
    var filters = SearchFilters()
    filters.rules = CollectionRules(matchAll: true, rules: [CollectionRule(field: .take, op: .equals, value: "2")])
    equal(try repo.search(SearchQuery(), filters: filters).count, 1, "the take in a rule")
}

/// The browser's Studio columns count instruments, loops and one-shots, and packs.
private func testStudioFacets(_ ctx: Context) async throws {
    func sample(_ id: Int64, _ name: String, _ folders: String, _ instrument: Instrument?) -> Sound {
        var sound = Sound(id: id, path: "/R/\(folders)/\(name)", fileName: name, format: "wav", duration: 3, addedAt: Date(),
                          library: "R", folders: folders, starred: false)
        sound.instrument = instrument
        return sound
    }
    let samples = [sample(1, "Kick 1.wav", "R/Pack A", .kick), sample(2, "Kick Loop 120 BPM.wav", "R/Pack A", .kick),
                   sample(3, "Pad.wav", "R/Pack B", .pad)]
    var selection = FacetSelection()
    selection.picked[.instrument] = ["kick"]
    let counts = FacetSelection.counts(samples, selection: selection)
    equal(counts[.instrument]?.map(\.key), ["kick", "pad"], "instruments in their order")
    equal(counts[.shape]?.map { "\($0.key) \($0.count)" }, ["loop 1", " 1"], "the kicks: one loop, one not said")
    equal(counts[.pack]?.map(\.key), ["Pack A"], "and their pack")
    equal(Facet.browser(for: .studio), [.instrument, .shape, .pack], "Studio's columns")
    check(Facet.browser(for: .cinema).isEmpty, "Cinema has none")
}

let studioTests: [TestCase] = [
    ("migration from v22", testMigrationFromV22),
    ("instruments from names", testInstrumentNames),
    ("loops, one-shots and packs", testShapeAndPack),
    ("project key", testProjectKey),
    ("instrument proposals", testInstrumentProposals),
    ("scene and take", testSceneAndTake),
    ("studio browser", testStudioFacets),
]
