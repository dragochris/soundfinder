import AVFoundation
import Foundation

// Schema v12: loudness analysis and the preview cache, ratings and colour labels, recording info,
// the tag tree, smart collections (rules as SQL) and facets.

/// Appends a RIFF chunk to a WAV written by AVAudioFile and fixes the RIFF size.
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

/// A bext chunk with a description and an origination date and time.
private func bext(description: String, date: String, time: String) -> Data {
    var body = Data(count: 602)
    func put(_ text: String, at offset: Int) {
        for (index, byte) in text.utf8.enumerated() { body[offset + index] = byte }
    }
    put(description, at: 0)
    put(date, at: 320)
    put(time, at: 330)
    return body
}

private func makeLibrary(_ ctx: Context) throws -> (dir: URL, db: DatabaseManager, repo: SoundRepository) {
    let dir = try makeTempDirectory("organisation")
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    return (dir, db, SoundRepository(db: db))
}

/// Inserts a sound row directly (no file needed).
@discardableResult
private func insert(
    _ db: DatabaseManager, _ name: String, format: String = "wav", duration: Double = 1, rate: Double = 48_000,
    bits: Int = 24, channels: Int = 2, kind: String = "", rating: Int = 0, label: Int = 0, size: Int64 = 1_000_000,
    folders: String = "Lib", added: Double = 1
) throws -> Int64 {
    if try db.query("SELECT COUNT(*) FROM library_roots") { $0.int(0) }.first == 0 {
        try db.run("INSERT INTO library_roots(path, added_at) VALUES('/Volumes/T/SFX', 1)")
    }
    try db.run(
        """
        INSERT INTO sounds(root_id, path, file_name, format, duration, sample_rate, channels, bit_depth, file_size,
            file_mtime, added_at, library, folders, kind, rating, label)
        VALUES(1, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, 'Lib', ?, ?, ?, ?)
        """,
        [.text("/Volumes/T/SFX/\(folders)/\(name)"), .text(name), .text(format), .double(duration), .double(rate),
         .int(Int64(channels)), .int(Int64(bits)), .int(size), .double(added), .text(folders), .text(kind),
         .int(Int64(rating)), .int(Int64(label))])
    return try db.query("SELECT last_insert_rowid()") { $0.int(0) }.first ?? 0
}

private func names(_ sounds: [Sound]) -> [String] { sounds.map(\.fileName).sorted() }

private func matching(_ repo: SoundRepository, _ rules: [CollectionRule], all: Bool = true) throws -> [String] {
    var filters = SearchFilters()
    filters.rules = CollectionRules(matchAll: all, rules: rules)
    return names(try repo.search(SearchQuery(), filters: filters))
}

// MARK: - Tests

/// A v11 database gains the loudness table, ratings, labels and recording fields; search still works
/// and the new fields are searchable.
private func testMigrationFromV11(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("organisation-v11")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV11)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 11, "fixture is v11")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/x', 1)")
        try old.run(
            """
            INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, title)
            VALUES(1, '/x/a.wav', 'a.wav', 'wav', 1, 1, 1, 'Thunder roll')
            """)
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    equal(names(try repo.search(SearchQuery.parse("thunder"))), ["a.wav"], "the old text is still found")
    let sound = try repo.search(SearchQuery()).first
    equal(sound?.rating ?? -1, 0, "not rated")
    check(sound?.label == nil && sound?.analysis == nil && sound?.info.isEmpty == true, "no label, no analysis, no info")
    try db.run("UPDATE sounds SET microphone = 'Sennheiser MKH 416', location = 'Dolomites'")
    equal(names(try repo.search(SearchQuery.parse("mkh"))), ["a.wav"], "microphone is searchable")
    equal(names(try repo.search(SearchQuery.parse("dolomites"))), ["a.wav"], "location is searchable")
    check(try repo.pendingAnalysis().map(\.id) == [1], "the sound is waiting for loudness analysis")
}

/// One read gives the feature vector, loudness, layout, brightness and the preview peaks; results are
/// stored, shown on the sound, and computed again only when the file changes.
private func testAnalysis(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeLibrary(ctx)
    defer { try? FileManager.default.removeItem(at: dir) }
    let previews = dir.appendingPathComponent("previews")
    PreviewCache.directoryOverride = previews
    defer { PreviewCache.directoryOverride = nil }

    let root = dir.appendingPathComponent("SFX")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appendingPathComponent("tone.wav")
    try writeSine(file, segments: [(4, -23)])
    let silent = root.appendingPathComponent("silence.wav")
    try writeSine(silent, segments: [(1, -200)], channels: 1)
    let broken = root.appendingPathComponent("broken.wav")
    try Data("not audio".utf8).write(to: broken)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)

    guard let found = SoundAnalyzer.analyze(url: file) else { throw TestFailure(description: "not analysed") }
    check(abs((found.levels.loudness ?? 0) + 23) < 0.1, "loudness: \(found.levels.loudness ?? .nan)")
    check(abs((found.levels.truePeak ?? 0) + 23) < 0.3, "true peak: \(found.levels.truePeak ?? .nan)")
    check(abs((found.levels.centroid ?? 0) - 1_000) < 150, "brightness near 1 kHz: \(found.levels.centroid ?? .nan)")
    equal(found.levels.layout, "Stereo", "layout")
    check(abs((found.levels.crest ?? 0) - 3.01) < 0.1, "a sine's crest factor is 3 dB: \(found.levels.crest ?? .nan)")
    equal(found.vector.count, AudioFeatures.dimension, "feature vector")
    equal(found.preview.channelCount, 2, "preview per channel")
    equal(found.preview.bucketCount, PreviewCache.buckets, "preview size")
    let top = found.preview.maximums[0].max() ?? 0
    check(abs(top - Float(pow(10, -23.0 / 20))) < 0.01, "preview peaks follow the signal: \(top)")

    let pending = try repo.pendingAnalysis()
    equal(pending.count, 3, "all three files wait for analysis")
    let results = await SoundAnalyzer.analyze(pending)
    try repo.saveAnalysis(results)
    equal(try repo.pendingAnalysis().count, 0, "nothing left, failures included")
    let sounds = try repo.search(SearchQuery())
    let tone = sounds.first { $0.fileName == "tone.wav" }
    check(abs((tone?.analysis?.loudness ?? 0) + 23) < 0.1, "stored and read back with the sound")
    check(sounds.first { $0.fileName == "silence.wav" }?.analysis?.loudness == nil, "silence has no loudness")
    check(sounds.first { $0.fileName == "silence.wav" }?.analysis != nil, "but it was analysed")
    check(sounds.first { $0.fileName == "broken.wav" }?.analysis == nil, "an unreadable file has no levels")
    check(try db.query("SELECT failed FROM sound_analysis s JOIN sounds o ON o.id = s.sound_id WHERE o.file_name = 'broken.wav'") { $0.int(0) }.first == 1,
          "the failure is recorded so it is not retried")

    // The preview was written while analysing and is found by the sound's key.
    let cached = tone.flatMap { PreviewCache.load(key: PreviewCache.key(for: $0)) }
    check(cached != nil, "preview cached on disk")
    if let cached {
        equal(cached.channelCount, 2, "cached channels")
        check(abs((cached.maximums[1].max() ?? 0) - top) < 0.01, "cached peaks within 8-bit precision")
        equal(cached.totalFrames, 4 * 48_000, "cached length")
        check(abs(cached.waveform.duration - 4) < 1e-9, "usable as waveform data")
    }

    // A changed file is analysed again; a stale analyzer version too.
    try writeSine(file, segments: [(4, -30)])
    try setModified(file, secondsFromNow: 60)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    equal(try repo.pendingAnalysis().map(\.path), [file.path], "the changed file is pending again")
    try db.run("UPDATE sound_analysis SET version = version - 1")
    equal(try repo.pendingAnalysis().count, 3, "an older analyzer version is recomputed")

    PreviewCache.clear()
    check(!FileManager.default.fileExists(atPath: previews.path), "cache cleared")
}

/// Rating and colour label, set for several sounds at once, undone in one step.
private func testRatingAndLabel(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeLibrary(ctx)
    defer { try? FileManager.default.removeItem(at: dir) }
    let a = try insert(db, "a.wav", rating: 2)
    let b = try insert(db, "b.wav")
    let undoRating = try repo.setRating(4, for: [a, b])
    let undoLabel = try repo.setLabel(.green, for: [b])
    var sounds = try repo.search(SearchQuery())
    equal(sounds.map(\.rating), [4, 4], "rated")
    equal(sounds.map(\.label), [nil, .green], "labelled")
    try repo.setRating(9, for: [a])
    equal(try repo.search(SearchQuery()).first?.rating ?? -1, 5, "ratings stop at 5")
    try repo.apply(.group([undoRating, undoLabel]))
    sounds = try repo.search(SearchQuery())
    equal(sounds.map(\.rating), [2, 0], "ratings back")
    equal(sounds.map(\.label), [nil, nil], "label back")
}

/// "Ambience/Rain" lives inside "Ambience": filtering on the parent finds the children, counts cover
/// the family, renaming the parent moves the children, deleting it deletes them.
private func testTagTree(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeLibrary(ctx)
    defer { try? FileManager.default.removeItem(at: dir) }
    let rain = try insert(db, "rain.wav")
    let wind = try insert(db, "wind.wav")
    let both = try insert(db, "storm.wav")
    try repo.addTag(named: " Ambience / Rain ", to: rain)
    try repo.addTag(named: "Ambience/Wind", to: wind)
    try repo.addTag(named: "Ambience/Rain", to: both)
    try repo.addTag(named: "Ambience/Wind", to: both)

    var tags = try repo.tags()
    equal(tags.map(\.name).sorted(), ["Ambience", "Ambience/Rain", "Ambience/Wind"], "parent created, names cleaned")
    equal(tags.first { $0.name == "Ambience" }?.count ?? -1, 3, "the parent counts each sound of the family once")
    let tree = TagNode.tree(tags)
    equal(tree.map(\.title), ["Ambience"], "one root")
    equal(tree.first?.children?.map(\.title) ?? [], ["Rain", "Wind"], "children by their last part")

    var filters = SearchFilters()
    filters.tagIDs = [tags.first { $0.name == "Ambience" }!.id]
    equal(names(try repo.search(SearchQuery(), filters: filters)), ["rain.wav", "storm.wav", "wind.wav"], "parent includes children")
    filters.tagIDs = [tags.first { $0.name == "Ambience/Rain" }!.id]
    equal(names(try repo.search(SearchQuery(), filters: filters)), ["rain.wav", "storm.wav"], "a child alone")

    // Removing the last use of a child deletes it; the parent stays while it has children.
    let windTag = tags.first { $0.name == "Ambience/Wind" }!.id
    try repo.removeTag(windTag, from: wind)
    try repo.removeTag(windTag, from: both)
    tags = try repo.tags()
    equal(tags.map(\.name).sorted(), ["Ambience", "Ambience/Rain"], "unused child deleted, parent kept")

    try repo.renameTag(tags.first { $0.name == "Ambience" }!.id, to: "Atmos")
    tags = try repo.tags()
    equal(tags.map(\.name).sorted(), ["Atmos", "Atmos/Rain"], "children follow the parent")
    equal(try repo.tagsBySound()[rain]?.map(\.name) ?? [], ["Atmos/Rain"], "the sound keeps its tag")

    // Moving a tag into another parent creates that parent.
    try repo.renameTag(tags.first { $0.name == "Atmos/Rain" }!.id, to: "Weather/Rain")
    equal(try repo.tags().map(\.name).sorted(), ["Atmos", "Weather", "Weather/Rain"], "moved under a new parent")

    try repo.deleteTag(try repo.tags().first { $0.name == "Weather" }!.id)
    equal(try repo.tags().map(\.name), ["Atmos"], "deleting a parent deletes its children")
    equal(try repo.tagsBySound()[rain] ?? [], [], "and removes them from the sounds")
    equal(TagPath.ancestors(of: "A/B/C"), ["A", "A/B"], "ancestors")
    check(TagPath.isWithin("amb/rain", "Amb") && !TagPath.isWithin("Ambience", "Amb"), "within is by whole parts")
}

/// Rules become SQL: numbers in the user's units, text, choices, flags, tags, all/any.
private func testRules(_ ctx: Context) async throws {
    let (dir, db, repo) = try makeLibrary(ctx)
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date().timeIntervalSince1970
    let long = try insert(db, "long amb.wav", duration: 120, rate: 96_000, bits: 24, kind: "foley", rating: 4, folders: "Lib/Ambiences", added: now)
    let short = try insert(db, "hit.aif", format: "aif", duration: 0.4, rate: 44_100, bits: 16, channels: 1, kind: "design", label: 1, size: 40_000, added: now - 40 * 86_400)
    let loop = try insert(db, "loop 120.flac", format: "flac", duration: 8, rate: 48_000, bits: 24, kind: "music", rating: 2, added: now - 2 * 86_400)
    try repo.addTag(named: "Ambience/Night", to: long)
    try db.run("UPDATE sounds SET microphone = 'MKH 8040', licence_expires = ? WHERE id = ?", [.double(now - 10), .int(short)])
    try db.run("UPDATE sounds SET starred = 1 WHERE id = ?", [.int(loop)])
    let pending = try repo.pendingAnalysis()
    func result(_ id: Int64, _ loudness: Double?, peak: Double, centroid: Double) -> SoundAnalyzer.Result {
        SoundAnalyzer.Result(
            item: pending.first { $0.id == id }!, vector: nil,
            levels: SoundLevels(loudness: loudness, loudnessRange: 2, samplePeak: peak, truePeak: peak + 0.3, rms: peak - 10, centroid: centroid, layout: ""),
            preview: nil)
    }
    try repo.saveAnalysis([result(long, -32, peak: -12, centroid: 400), result(short, -9, peak: -0.1, centroid: 5_000), result(loop, -14, peak: -3, centroid: 2_000)])

    equal(try matching(repo, [CollectionRule(field: .duration, op: .greaterThan, value: "5")]), ["long amb.wav", "loop 120.flac"], "duration")
    equal(try matching(repo, [CollectionRule(field: .duration, op: .between, value: "10", value2: "1")]), ["loop 120.flac"], "between, either order")
    equal(try matching(repo, [CollectionRule(field: .loudness, op: .lessThan, value: "−20")]), ["long amb.wav"], "loudness, typed with a real minus")
    equal(try matching(repo, [CollectionRule(field: .truePeak, op: .greaterThan, value: "-1")]), ["hit.aif"], "true peak")
    equal(try matching(repo, [CollectionRule(field: .brightness, op: .greaterThan, value: "1500")]), ["hit.aif", "loop 120.flac"], "brightness")
    equal(try matching(repo, [CollectionRule(field: .sampleRate, op: .equals, value: "96")]), ["long amb.wav"], "sample rate in kHz")
    equal(try matching(repo, [CollectionRule(field: .sampleRate, op: .equals, value: "44,1")]), ["hit.aif"], "decimal comma")
    equal(try matching(repo, [CollectionRule(field: .bitDepth, op: .equals, value: "16")]), ["hit.aif"], "bit depth")
    equal(try matching(repo, [CollectionRule(field: .fileSize, op: .lessThan, value: "0.5")]), ["hit.aif"], "size in MB")
    equal(try matching(repo, [CollectionRule(field: .rating, op: .greaterThan, value: "1")]), ["long amb.wav", "loop 120.flac"], "rating")
    equal(try matching(repo, [CollectionRule(field: .addedWithin, value: "7")]), ["long amb.wav", "loop 120.flac"], "added in the last 7 days")
    equal(try matching(repo, [CollectionRule(field: .format, op: .equals, value: "aiff")]), ["hit.aif"], "aif and aiff are one format")
    equal(try matching(repo, [CollectionRule(field: .format, op: .notEquals, value: "wav")]), ["hit.aif", "loop 120.flac"], "format is not")
    equal(try matching(repo, [CollectionRule(field: .channels, op: .equals, value: "1")]), ["hit.aif"], "channels")
    equal(try matching(repo, [CollectionRule(field: .kind, op: .equals, value: "music")]), ["loop 120.flac"], "type")
    equal(try matching(repo, [CollectionRule(field: .label, op: .equals, value: "1")]), ["hit.aif"], "label")
    equal(try matching(repo, [CollectionRule(field: .label, op: .equals, value: "0")]), ["long amb.wav", "loop 120.flac"], "no label")
    equal(try matching(repo, [CollectionRule(field: .tag, op: .has, value: "Ambience")]), ["long amb.wav"], "tag, children included")
    equal(try matching(repo, [CollectionRule(field: .tag, op: .hasNot, value: "Ambience")]), ["hit.aif", "loop 120.flac"], "without the tag")
    equal(try matching(repo, [CollectionRule(field: .folder, op: .contains, value: "ambi")]), ["long amb.wav"], "folder contains")
    equal(try matching(repo, [CollectionRule(field: .name, op: .notContains, value: "_")]), ["hit.aif", "long amb.wav", "loop 120.flac"], "LIKE wildcards are literal")
    equal(try matching(repo, [CollectionRule(field: .microphone, op: .contains, value: "8040")]), ["hit.aif"], "microphone")
    equal(try matching(repo, [CollectionRule(field: .licenceExpired, op: .isTrue)]), ["hit.aif"], "licence expired")
    equal(try matching(repo, [CollectionRule(field: .starred, op: .isFalse)]), ["hit.aif", "long amb.wav"], "not starred")
    let two = [CollectionRule(field: .kind, op: .equals, value: "foley"), CollectionRule(field: .kind, op: .equals, value: "design")]
    equal(try matching(repo, two), [], "all")
    equal(try matching(repo, two, all: false), ["hit.aif", "long amb.wav"], "any")
    equal(try matching(repo, [CollectionRule(field: .duration, op: .lessThan, value: "abc")]), ["hit.aif", "long amb.wav", "loop 120.flac"], "an unusable rule is ignored")

    // A smart list: the sounds put in by hand, plus every sound that passes its rules; counts follow the library.
    let rules = CollectionRules(rules: [CollectionRule(field: .duration, op: .greaterThan, value: "5")])
    let list = try repo.createPlaylist(named: "Long")!
    try repo.addToPlaylist(list, soundIDs: [short])
    equal(try repo.playlists().map { "\($0.name) \($0.count) \($0.smart)" }, ["Long 1 false"], "by hand only")
    try repo.setPlaylistRules(list, smart: true, rules: rules)
    equal(try repo.playlists().map { "\($0.name) \($0.count) \($0.smart)" }, ["Long 3 true"], "by hand, and the two long ones by the rules")
    check(try repo.playlists().first?.rules == rules, "rules stored as they were")
    var inList = SearchFilters()
    inList.playlistID = list
    inList.rules = rules
    equal(try repo.search(SearchQuery(), filters: inList).map(\.fileName), ["hit.aif", "long amb.wav", "loop 120.flac"],
          "the hand-picked sound first, then the others by name")
    try db.run("UPDATE sounds SET hidden = 1 WHERE id = ?", [.int(long)])
    equal(try repo.playlists().first?.count ?? -1, 2, "hidden sounds are not counted")
    try repo.setPlaylistRules(list, smart: false, rules: rules)
    equal(try repo.playlists().first?.count ?? -1, 1, "smart off: only what was put in by hand")
    check(try repo.playlists().first?.rules == rules, "the rules are kept for next time")
    try repo.deletePlaylist(list)
    equal(try repo.playlists().count, 0, "deleted")
    equal(CollectionRules(json: "nonsense"), CollectionRules(), "bad JSON gives no rules")
}

/// Facet counts apply the other facets, not their own.
private func testFacets(_ ctx: Context) async throws {
    func sound(_ id: Int64, _ format: String, _ rate: Double, kind: SoundKind?) -> Sound {
        Sound(id: id, path: "/\(id)", fileName: "\(id)", format: format, duration: 1, addedAt: Date(), library: "", folders: "",
              starred: false, sampleRate: rate, kind: kind)
    }
    let sounds = [sound(1, "wav", 48_000, kind: .foley), sound(2, "wav", 96_000, kind: nil), sound(3, "mp3", 44_100, kind: .foley)]
    var selection = FacetSelection()
    selection.picked[.format] = ["wav"]
    let counts = FacetSelection.counts(sounds, selection: selection)
    equal(counts[.format]?.map { "\($0.key) \($0.count)" } ?? [], ["mp3 1", "wav 2"], "own facet ignores its selection")
    equal(counts[.sampleRate]?.map { "\($0.key) \($0.count)" } ?? [], ["48000 1", "96000 1"], "other facets are applied, in numeric order")
    equal(counts[.kind]?.map { "\($0.key) \($0.count)" } ?? [], [" 1", "foley 1"], "type facet, \"no type\" first")
    equal(sounds.filter { selection.matches($0) }.map(\.id), [1, 2], "selection applied")
    equal(Facet.sampleRate.title(for: "44100"), "44.1 kHz", "value title")
    equal(Facet.kind.title(for: ""), "Not classified", "empty value title")
}

/// BWF origination date and iXML recording fields are read on scan, kept off edited sounds, and
/// the licence (the user's own note) survives "Revert to File".
private func testRecordingInfo(_ ctx: Context) async throws {
    let (dir, _, repo) = try makeLibrary(ctx)
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("SFX")
    let file = root.appendingPathComponent("birds.wav")
    try writeWAV(file, seed: 1)
    try appendChunk(file, id: "bext", body: bext(description: "Dawn chorus", date: "2024-05-17", time: "05:42:10"))
    let ixml = """
    <?xml version="1.0"?><BWFXML><USER><MICROPHONE>Sennheiser MKH 8040</MICROPHONE><LIBRARY>Field Trips</LIBRARY>\
    <RECMEDIUM>Sound Devices MixPre-6</RECMEDIUM></USER><LOCATION><LOCATION_NAME>Val di Funes</LOCATION_NAME>\
    <LOCATION_GPS>46.6431, 11.6964</LOCATION_GPS></LOCATION></BWFXML>
    """
    try appendChunk(file, id: "iXML", body: Data(ixml.utf8))

    let metadata = MetadataReader.read(url: file)
    equal(metadata.description, "Dawn chorus", "bext description")
    equal(metadata.info.microphone, "Sennheiser MKH 8040", "microphone")
    equal(metadata.info.source, "Field Trips", "source")
    equal(metadata.info.gear, "Sound Devices MixPre-6", "gear")
    equal(metadata.info.location, "Val di Funes", "location name, not the whole LOCATION block")
    check(abs((metadata.info.latitude ?? 0) - 46.6431) < 1e-6 && abs((metadata.info.longitude ?? 0) - 11.6964) < 1e-6, "GPS")
    let parts = metadata.info.recordedAt.map { Calendar(identifier: .gregorian).dateComponents([.year, .month, .day, .hour, .minute], from: $0) }
    equal(parts.map { "\($0.year!)-\($0.month!)-\($0.day!) \($0.hour!):\($0.minute!)" } ?? "", "2024-5-17 5:42", "origination date and time")
    check(MetadataReader.originationDate("2024:13:01", "") == nil, "an impossible date is ignored")

    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    guard var sound = try repo.search(SearchQuery()).first else { throw TestFailure(description: "not scanned") }
    equal(sound.info.microphone, "Sennheiser MKH 8040", "stored on scan")
    equal(names(try repo.search(SearchQuery.parse("funes"))), ["birds.wav"], "location searchable")

    var edited = EmbeddedMetadata(title: "Birds", description: sound.description, designer: "", keywords: "")
    edited.info = sound.info
    edited.info.microphone = "DPA 4060"
    edited.info.licence = "CC-BY"
    try repo.updateMetadata(edited, for: sound.id)
    try setModified(file, secondsFromNow: 30)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    sound = try repo.search(SearchQuery()).first!
    equal(sound.info.microphone, "DPA 4060", "an edit is not overwritten by a rescan")
    try repo.revertMetadata(MetadataReader.read(url: file), for: sound.id)
    sound = try repo.search(SearchQuery()).first!
    equal(sound.info.microphone, "Sennheiser MKH 8040", "reverted to the file")
    equal(sound.info.licence, "CC-BY", "the licence stays")
}

/// A file of NaN samples gives no NaN features, and a NaN vector already stored (from before) is left out of Find
/// Similar instead of stopping the app (a crash of 13/11/2026: Int(NaN) in the score).
private func testSimilarityWithBrokenVectors(_ ctx: Context) async throws {
    let broken = AudioFeatures.vector(mono: [Float](repeating: .nan, count: 48_000), sampleRate: 48_000, duration: 1)
    check(broken.allSatisfy(\.isFinite), "NaN samples give finite features")
    let tone = (0..<48_000).map { Float(sin(Double($0) * 2 * .pi * 440 / 48_000)) / 2 }
    let good = AudioFeatures.vector(mono: tone, sampleRate: 48_000, duration: 1)
    var louder = good
    louder[1] += 6
    var stored = good
    stored[1] = .nan
    let index = SimilarityIndex(entries: [(1, good), (2, louder), (3, stored)])
    let ranked = index.rank(good)
    equal(ranked.map(\.id).sorted(), [1, 2], "the NaN vector is left out")
    equal(ranked.first?.id, 1, "the reference itself first")
    equal(index.rank(stored).count, 0, "a NaN reference finds nothing instead of crashing")
}

let organisationTests: [TestCase] = [
    ("migration from v11", testMigrationFromV11),
    ("analysis and preview cache", testAnalysis),
    ("rating and label", testRatingAndLabel),
    ("tag tree", testTagTree),
    ("smart collection rules", testRules),
    ("facets", testFacets),
    ("recording info", testRecordingInfo),
    ("find similar with broken vectors", testSimilarityWithBrokenVectors),
]
