import Foundation

// Schema v22 and the Club room: the music collection (artist, album, genre, year) read, stored, searched and used in
// smart-list rules.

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

private func info(_ fields: [(String, String)]) -> Data {
    var body = Data("INFO".utf8)
    for (id, value) in fields {
        var text = Data(value.utf8)
        text.append(0)
        body.append(contentsOf: Array(id.utf8))
        withUnsafeBytes(of: UInt32(text.count).littleEndian) { body.append(contentsOf: $0) }
        body.append(text)
        if text.count % 2 == 1 { body.append(0) }
    }
    return body
}

/// A v21 catalogue gains the year and finds sounds by artist, album and genre once migrated.
private func testMigrationFromV21(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("club-v21")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV21)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 21, "fixture is v21")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
        try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind, artist, album, genre) VALUES(1, '/R/a.m4a', '03 Return.m4a', 'm4a', 1, 1, 1, 'music', 'Bonobo', 'Flashlight EP', 'Electronic')")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    equal(try repo.search(SearchQuery.parse("bonobo")).map(\.fileName), ["03 Return.m4a"], "found by its artist")
    equal(try repo.search(SearchQuery.parse("flashlight")).count, 1, "by its album")
    equal(try repo.search(SearchQuery.parse("electronic")).count, 1, "and its genre")
    let sound = try repo.search(SearchQuery()).first
    equal([sound?.artist, sound?.album, sound?.genre], ["Bonobo", "Flashlight EP", "Electronic"], "loaded with the sound")
    check(sound?.year == nil, "no year yet")
    try db.run("UPDATE sounds SET artist = 'Four Tet' WHERE id = ?", [.int(sound?.id ?? 0)])
    equal(try repo.search(SearchQuery.parse("tet")).count, 1, "the index follows a changed artist")
    equal(try repo.search(SearchQuery.parse("bonobo")).count, 0, "and forgets the old one")
}

/// The year from RIFF INFO's creation date and from the text of a tag; scanned into the catalogue.
private func testYear(_ ctx: Context) async throws {
    equal(MetadataReader.year(in: "2014"), 2014, "a year")
    equal(MetadataReader.year(in: "2014-06-02"), 2014, "a date")
    equal(MetadataReader.year(in: "(P) 1998 Warp"), 1998, "with other words")
    check(MetadataReader.year(in: "Track 12") == nil, "not any number")
    let dir = try makeTempDirectory("club-year")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("Music")
    let file = root.appendingPathComponent("tagged.wav")
    try writeWAV(file, seed: 1)
    try appendChunk(file, id: "LIST", body: info([("IART", "Bonobo"), ("IPRD", "Migration"), ("ICRD", "2017-01-13")]))
    equal(MetadataReader.read(url: file).year, 2017, "ICRD")
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    let sound = try repo.search(SearchQuery()).first
    equal(sound?.year, 2017, "stored on scan")
    equal(sound?.album, "Migration", "with the album")
}

/// Get Info: several sounds edited at once take only the fields changed; what was set by hand survives a rescan of a
/// file whose tags changed; Revert to File Metadata gives the file's tags back.
private func testGetInfo(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("club-info")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("Music")
    let first = root.appendingPathComponent("one.wav"), second = root.appendingPathComponent("two.wav")
    try writeWAV(first, seed: 1)
    try writeWAV(second, seed: 2)
    try appendChunk(first, id: "LIST", body: info([("IART", "Bonobo"), ("IPRD", "Migration"), ("IGNR", "Electronic"), ("ICRD", "2017")]))
    try appendChunk(second, id: "LIST", body: info([("IART", "Djrum"), ("IPRD", "Portrait"), ("ICRD", "2018")]))
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    func sound(_ name: String) throws -> Sound? { try repo.search(SearchQuery()).first { $0.fileName == name } }
    let ids = try repo.search(SearchQuery()).map(\.id)

    var change = SoundRepository.InfoChange()
    change.genre = "Downtempo"
    change.year = .some(nil)
    try repo.updateInfo(change, for: ids)
    equal(try sound("one.wav")?.genre, "Downtempo", "the genre written to both")
    equal(try sound("two.wav")?.genre, "Downtempo", "and to the second")
    equal(try sound("one.wav")?.artist, "Bonobo", "a field not changed keeps each sound's own value")
    equal(try sound("two.wav")?.artist, "Djrum", "Djrum stays Djrum")
    check(try sound("one.wav")?.year == nil && sound("two.wav")?.year == nil, "the year cleared")
    check(try sound("one.wav")?.metadataEdited == true, "marked as set by hand")
    try repo.updateInfo(SoundRepository.InfoChange(), for: ids)   // nothing changed: nothing written

    // the file's tags change and it is scanned again: the hand-set values stay
    try appendChunk(first, id: "LIST", body: info([("IART", "Someone Else"), ("IGNR", "Jazz")]))
    try setModified(first, secondsFromNow: 30)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    equal(try sound("one.wav")?.genre, "Downtempo", "a rescan keeps the genre set by hand")
    equal(try sound("one.wav")?.artist, "Bonobo", "and the rest as it was")

    guard let one = try sound("one.wav") else { throw TestFailure(description: "one.wav") }
    try repo.revertMetadata(MetadataReader.read(url: first), for: one.id)
    let reverted = try sound("one.wav")
    check(reverted?.genre != "Downtempo" && reverted?.metadataEdited == false, "Revert to File Metadata takes the file's tags again: \(reverted?.genre ?? "")")
    check(reverted?.year == 2017, "the year comes back from the file")
}

/// Smart-list rules on the collection.
private func testCollectionRules(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("club-rules")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    for (name, artist, genre, year) in [("a.mp3", "Bonobo", "Electronic", 2017), ("b.mp3", "Daft Punk", "House", 1997), ("c.mp3", "Kerri Chandler", "Deep House", 1998)] {
        try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind, artist, genre, year) VALUES(1, ?, ?, 'mp3', 1, 1, 1, 'music', ?, ?, ?)",
                   [.text("/R/" + name), .text(name), .text(artist), .text(genre), .int(Int64(year))])
    }
    let repo = SoundRepository(db: db)
    func names(_ rules: [CollectionRule], all: Bool = true) throws -> [String] {
        var filters = SearchFilters()
        filters.rules = CollectionRules(matchAll: all, rules: rules)
        return try repo.search(SearchQuery(), filters: filters).map(\.fileName).sorted()
    }
    equal(try names([CollectionRule(field: .genre, op: .contains, value: "house")]), ["b.mp3", "c.mp3"], "genre contains")
    equal(try names([CollectionRule(field: .artist, op: .equals, value: "daft punk")]), ["b.mp3"], "artist is")
    equal(try names([CollectionRule(field: .year, op: .lessThan, value: "2000")]), ["b.mp3", "c.mp3"], "year before 2000")
    equal(try names([CollectionRule(field: .year, op: .equals, value: "1998")]), ["c.mp3"], "year is")
    equal(try names([CollectionRule(field: .genre, op: .contains, value: "house"), CollectionRule(field: .year, op: .greaterThan, value: "1997")]),
          ["c.mp3"], "both")
}

/// The browser's columns count what the other columns leave, "Unknown" last.
private func testBrowserCounts(_ ctx: Context) async throws {
    func track(_ id: Int64, _ genre: String, _ artist: String, _ album: String) -> Sound {
        var sound = Sound(id: id, path: "/R/\(id).mp3", fileName: "\(id).mp3", format: "mp3", duration: 200,
                          addedAt: Date(), library: "R", folders: "", starred: false)
        sound.genre = genre
        sound.artist = artist
        sound.album = album
        return sound
    }
    let tracks = [track(1, "House", "Daft Punk", "Homework"), track(2, "House", "Daft Punk", "Discovery"),
                  track(3, "House", "Kerri Chandler", "Rain"), track(4, "Electronic", "Bonobo", "Migration"), track(5, "", "", "")]
    var selection = FacetSelection()
    var counts = FacetSelection.counts(tracks, selection: selection)
    equal(counts[.genre]?.map(\.key), ["Electronic", "House", ""], "genres in order, unknown last")
    equal(counts[.artist]?.map(\.count), [1, 2, 1, 1], "every artist")
    selection.picked[.genre] = ["House"]
    counts = FacetSelection.counts(tracks, selection: selection)
    equal(counts[.artist]?.map { "\($0.key) \($0.count)" }, ["Daft Punk 2", "Kerri Chandler 1"], "the artists of the genre")
    equal(counts[.genre]?.count, 3, "the genre column still lists every genre")
    selection.picked[.artist] = ["Daft Punk"]
    counts = FacetSelection.counts(tracks, selection: selection)
    equal(counts[.album]?.map(\.key), ["Discovery", "Homework"], "the albums of the artist")
    equal(tracks.filter { selection.matches($0) }.map(\.id), [1, 2], "and the list narrows to them")
}

/// In key on the Camelot wheel and in tempo, the best first.
private func testCompatibility(_ ctx: Context) async throws {
    equal(Compatibility.neighbours(of: "8A"), ["8A": 0, "7A": 1, "9A": 1, "8B": 1], "8A: itself, a step either way, the relative major")
    equal(Set(Compatibility.neighbours(of: "12B").keys), ["12B", "11B", "1B", "12A"], "the wheel closes at 12")
    equal(Set(Compatibility.neighbours(of: "1A").keys), ["1A", "12A", "2A", "1B"], "and at 1")
    check(Compatibility.neighbours(of: "13A").isEmpty && Compatibility.neighbours(of: "").isEmpty, "not a position")
    check(Compatibility.tempoGap(124, 128) != nil, "128 mixes with 124 (3%)")
    check(Compatibility.tempoGap(124, 132) == nil, "132 does not (6.5%)")
    check(Compatibility.tempoGap(140, 70) == 0, "half speed counts")
    check(Compatibility.tempoGap(85, 172) != nil, "and double speed")

    func music(_ key: String?, _ bpm: Double?) -> MusicInfo { MusicInfo(bpm: bpm, key: key) }
    let reference = music("Am", 124)   // 8A
    equal(Compatibility.fit(reference, music("Am", 124))?.rank, 0, "the same key and tempo fit best")
    check(Compatibility.fit(reference, music("C", 125)) != nil, "the relative major (8B)")
    check(Compatibility.fit(reference, music("Em", 122)) != nil, "a step around the wheel (9A)")
    check(Compatibility.fit(reference, music("F#m", 124)) == nil, "a key across the wheel does not")
    check(Compatibility.fit(reference, music("Am", 140)) == nil, "nor a tempo too far")
    check(Compatibility.fit(reference, music(nil, 124)) == nil, "a candidate with no key does not fit a reference that has one")
    check(Compatibility.fit(music(nil, 124), music("F#m", 125)) != nil, "with no key on the reference only the tempo counts")
    check(Compatibility.fit(music(nil, nil), music("Am", 124)) == nil, "a reference with neither finds nothing")
    let ranks = [music("Em", 124), music("Am", 127), music("Am", 124)].map { Compatibility.fit(reference, $0)!.rank }
    check(ranks[2] < ranks[1] && ranks[1] < ranks[0], "same key before a step away; closer tempo first")
}

/// M3U and Rekordbox XML: full paths, the tags, valid XML whatever the names hold.
private func testPlaylistFiles(_ ctx: Context) async throws {
    var first = Sound(id: 1, path: "/Volumes/MUSICA/House & Garage/01 Kerala.mp3", fileName: "01 Kerala.mp3", format: "mp3",
                      duration: 302.4, addedAt: Date(), library: "MUSICA", folders: "House & Garage", starred: false)
    first.title = "Kerala \"Edit\" <2016>"
    first.artist = "Bonobo"
    first.album = "Migration"
    first.genre = "Electronic"
    first.year = 2017
    first.rating = 4
    first.fileSize = 7_000_000
    first.sampleRate = 44_100
    first.music = MusicInfo(bpm: 122, key: "Am")
    let second = Sound(id: 2, path: "/Users/me/Music/città.wav", fileName: "città.wav", format: "wav", duration: nil,
                       addedAt: Date(), library: "Music", folders: "", starred: false)

    let m3u = PlaylistFiles.m3u(name: "Matrimonio Rossi", tracks: [first, second]).components(separatedBy: "\n")
    equal(Array(m3u.prefix(6)), ["#EXTM3U", "#PLAYLIST:Matrimonio Rossi", "#EXTINF:302,Bonobo - Kerala \"Edit\" <2016>",
                                 "/Volumes/MUSICA/House & Garage/01 Kerala.mp3", "#EXTINF:-1,città.wav", "/Users/me/Music/città.wav"],
          "M3U: length, artist - title, the full path")

    let xml = PlaylistFiles.rekordboxXML(name: "Matrimonio & Rossi", tracks: [first, second])
    let document = try XMLDocument(xmlString: xml)
    let tracks = try document.nodes(forXPath: "/DJ_PLAYLISTS/COLLECTION/TRACK").compactMap { $0 as? XMLElement }
    equal(tracks.count, 2, "both tracks in the collection")
    func attribute(_ name: String, _ element: XMLElement?) -> String? { element?.attribute(forName: name)?.stringValue }
    equal(attribute("Name", tracks.first), "Kerala \"Edit\" <2016>", "the name survives quotes and angle brackets")
    equal(["Artist", "Album", "Genre", "Year", "AverageBpm", "Tonality", "Rating", "TotalTime", "Kind"].map { attribute($0, tracks.first) ?? "" },
          ["Bonobo", "Migration", "Electronic", "2017", "122.00", "Am", "204", "302", "MP3 File"], "the tags, tempo, key and rating")
    equal(attribute("Location", tracks.first), "file://localhost/Volumes/MUSICA/House%20&%20Garage/01%20Kerala.mp3".replacingOccurrences(of: "&", with: "%26"),
          "the location as a file URL")
    equal(URL(string: attribute("Location", tracks.last) ?? "")?.path, "/Users/me/Music/città.wav", "which leads back to the file")
    check(attribute("AverageBpm", tracks.last) == nil && attribute("Year", tracks.last) == nil, "nothing made up for what is not known")
    let playlist = try document.nodes(forXPath: "/DJ_PLAYLISTS/PLAYLISTS/NODE/NODE").first as? XMLElement
    equal(attribute("Name", playlist), "Matrimonio & Rossi", "the list as a playlist")
    equal(try document.nodes(forXPath: "/DJ_PLAYLISTS/PLAYLISTS/NODE/NODE/TRACK").compactMap { attribute("Key", $0 as? XMLElement) }, ["1", "2"],
          "with its tracks in order")
}

/// A FLAC's picture block: the front cover wins over the first picture; nothing in a file with none.
private func testFLACPicture(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("club-flac")
    defer { try? FileManager.default.removeItem(at: dir) }
    func big(_ value: UInt32) -> Data { withUnsafeBytes(of: value.bigEndian) { Data($0) } }
    func block(_ type: UInt8, last: Bool, _ body: Data) -> Data {
        var data = Data([type | (last ? 0x80 : 0)])
        data.append(contentsOf: [UInt8(body.count >> 16 & 0xFF), UInt8(body.count >> 8 & 0xFF), UInt8(body.count & 0xFF)])
        return data + body
    }
    func picture(_ type: UInt32, _ image: Data) -> Data {
        let mime = Data("image/png".utf8), description = Data("cover".utf8)
        var data = big(type)
        data.append(big(UInt32(mime.count)))
        data.append(mime)
        data.append(big(UInt32(description.count)))
        data.append(description)
        for value: UInt32 in [500, 500, 24, 0, UInt32(image.count)] { data.append(big(value)) }
        data.append(image)
        return data
    }
    let back = Data([1, 2, 3]), front = Data([4, 5, 6, 7])
    let file = dir.appendingPathComponent("a.flac")
    try (Data("fLaC".utf8) + block(0, last: false, Data(count: 34)) + block(6, last: false, picture(4, back))
         + block(6, last: true, picture(3, front)) + Data(count: 100)).write(to: file)
    equal(MetadataReader.flacPicture(url: file), front, "the front cover")
    let other = dir.appendingPathComponent("b.flac")
    try (Data("fLaC".utf8) + block(0, last: false, Data(count: 34)) + block(6, last: true, picture(4, back))).write(to: other)
    equal(MetadataReader.flacPicture(url: other), back, "else the first picture")
    let none = dir.appendingPathComponent("c.flac")
    try (Data("fLaC".utf8) + block(0, last: true, Data(count: 34))).write(to: none)
    check(MetadataReader.flacPicture(url: none) == nil, "none when there is none")
}

let clubTests: [TestCase] = [
    ("get info", testGetInfo),
    ("FLAC picture", testFLACPicture),
    ("playlist files", testPlaylistFiles),
    ("compatible tracks", testCompatibility),
    ("browser counts", testBrowserCounts),
    ("migration from v21", testMigrationFromV21),
    ("release year", testYear),
    ("collection rules", testCollectionRules),
]
