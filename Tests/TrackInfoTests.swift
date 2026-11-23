import Foundation

// Genre, year, album and cover found online for Club tracks (TrackInfo.swift, SoundRepository+TrackInfo.swift).

/// An album answer from iTunes Search, trimmed from a real one.
private let appleAlbums = Data("""
{"resultCount":2, "results":[
{"wrapperType":"collection", "collectionType":"Album", "artistName":"Daft Punk", "collectionName":"Homework (25th Anniversary Edition)",
 "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music116/v4/dc/68/45/home.jpg/100x100bb.jpg",
 "releaseDate":"2022-02-25T08:00:00Z", "primaryGenreName":"Electronic"},
{"wrapperType":"collection", "collectionType":"Album", "artistName":"Daft Punk", "collectionName":"Discovery",
 "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/fd/4a/77/disc.jpg/100x100bb.jpg",
 "releaseDate":"2001-03-12T08:00:00Z", "primaryGenreName":"Dance"}]}
""".utf8)

private let appleSongs = Data("""
{"resultCount":2, "results":[
{"wrapperType":"track", "kind":"song", "artistName":"Jungle", "collectionName":"Busy Earnin' (Remixes)", "trackName":"Busy Earnin' (Club Mix)",
 "trackTimeMillis":402000, "releaseDate":"2014-09-01T07:00:00Z", "primaryGenreName":"Dance",
 "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/remix.jpg/100x100bb.jpg"},
{"wrapperType":"track", "kind":"song", "artistName":"Jungle", "collectionName":"Jungle", "trackName":"Busy Earnin'",
 "trackTimeMillis":185000, "releaseDate":"2014-07-14T07:00:00Z", "primaryGenreName":"Alternative",
 "artworkUrl100":"https://is1-ssl.mzstatic.com/image/thumb/jungle.jpg/100x100bb.jpg"}]}
""".utf8)

private let discogsMasters = Data("""
{"pagination":{"page":1,"pages":1,"per_page":10,"items":2}, "results":[
{"type":"master", "title":"Daft Punk - Alive 1997", "year":"2001", "genre":["Electronic"], "style":["House"], "cover_image":"https://i.discogs.com/alive.jpeg"},
{"type":"master", "title":"Daft Punk - Discovery", "year":"2001", "genre":["Electronic"], "style":["House","Disco","Synth-pop"],
 "cover_image":"https://i.discogs.com/discovery.jpeg"}]}
""".utf8)

private let discogsReleases = Data("""
{"results":[
{"type":"release", "title":"Jungle (2) - Jungle", "year":"2014", "genre":["Electronic","Funk / Soul"], "style":[],
 "cover_image":"https://st.discogs.com/images/spacer.gif"}]}
""".utf8)

private func testTrackInfoMatching(_ ctx: Context) async throws {
    equal(TrackInfo.core("Yesterday - Remastered 2009"), "Yesterday", "what follows a dash is left out")
    equal(TrackInfo.core("Help! (Remastered)"), "Help!", "and what is in brackets")
    equal(TrackInfo.core("(Untitled)"), "(Untitled)", "unless nothing would be left")
    equal(TrackInfo.key("Beyoncé & JAY-Z"), "beyonce and jay z", "compared without case, accents or punctuation")
    equal(TrackInfo.key("Endtroducing....."), "endtroducing", "dots are punctuation")
    equal(TrackInfo.mainArtist("Nino Rota; Dan Caslar"), "Nino Rota", "the first of several artists")
    equal(TrackInfo.mainArtist("Bob Moses feat. Someone"), "Bob Moses", "without the featured one")
    equal(TrackInfo.mainArtist("Paul Kold/Gramophonedzie"), "Paul Kold", "a slash separates them too")
    equal(TrackInfo.similarity("Discovery", "discovery"), 1, "the same")
    equal(TrackInfo.similarity("Jungle", "Jungle (2)"), 1, "Discogs' number is in brackets")
    equal(TrackInfo.similarity("Simon", "Simon & Garfunkel"), 0.8, "one holds the other")
    equal(TrackInfo.similarity("Love", "Lovely Day"), 0, "only whole words count")

    let album = TrackInfo.Query(artist: "Daft Punk", album: "Discovery (Deluxe Edition)", title: "", duration: nil)
    let address = TrackInfo.appleURL(for: album).absoluteString
    check(address.contains("term=Daft%20Punk%20Discovery&") && address.contains("entity=album"), "asks for the album without the brackets: \(address)")
    let odd = TrackInfo.appleURL(for: TrackInfo.Query(artist: "Above & Beyond", album: "", title: "Sun+Moon é", duration: nil)).absoluteString
    check(odd.contains("Above%20%26%20Beyond%20Sun%2BMoon%20%C3%A9") && odd.contains("entity=song"), "& + and accents are encoded: \(odd)")

    let found = TrackInfo.apple(appleAlbums, for: album)
    equal(found?.album, "Discovery", "the album that matches, not the first answer")
    equal(found?.genre, "Dance", "Apple's genre")
    equal(found?.year, 2001, "the year of release")
    equal(found?.cover?.absoluteString, "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/fd/4a/77/disc.jpg/600x600bb.jpg", "the cover at 600 pixels")
    check(abs((found?.confidence ?? 0) - 0.95) < 0.001, "an exact match is 95% sure")
    check(TrackInfo.apple(appleAlbums, for: TrackInfo.Query(artist: "Justice", album: "Discovery", title: "", duration: nil)) == nil,
          "another artist's album is not taken")
    check(TrackInfo.apple(Data("not json".utf8), for: album) == nil, "an answer that cannot be read is nothing found")

    let track = TrackInfo.Query(artist: "Jungle", album: "", title: "Busy Earnin'", duration: 186)
    let song = TrackInfo.apple(appleSongs, for: track)
    equal(song?.album, "Jungle", "the version as long as the file, not the remix")
    equal(song?.genre, "Alternative", "with its genre")

    let master = TrackInfo.discogs(discogsMasters, for: album)
    equal(master?.genre, "House", "Discogs' first style")
    equal(master?.year, 2001, "the master's year")
    equal(master?.album, "", "an album is not proposed back")
    equal(master?.cover?.absoluteString, "https://i.discogs.com/discovery.jpeg", "its cover")
    let release = TrackInfo.discogs(discogsReleases, for: track)
    equal(release?.genre, "Electronic", "no style: the genre")
    equal(release?.album, "Jungle", "the release the track is on")
    check(release?.cover == nil, "Discogs' empty picture is no cover")
    check(abs((release?.confidence ?? 0) - 0.81) < 0.001, "a track found by Discogs is less sure: \(release?.confidence ?? 0)")
    equal(TrackInfo.discogsURL(for: album).absoluteString,
          "https://api.discogs.com/database/search?type=master&artist=Daft%20Punk&release_title=Discovery&per_page=10", "a master search for an album")
    equal(TrackInfo.discogsRequest(for: track, token: "abc").value(forHTTPHeaderField: "Authorization"), "Discogs token=abc", "the token in the header")

    equal(TrackInfo.year("1996"), 1996, "a year as text")
    equal(TrackInfo.year(NSNumber(value: 1996)), 1996, "or as a number")
    check(TrackInfo.year("0") == nil && TrackInfo.year("") == nil, "Discogs' 0 is no year")

    let both = TrackInfo.proposals(apple: found, discogs: master, wanted: [.genre, .year, .cover])
    equal(both.map(\.field), [.genre, .year, .cover], "the album, not wanted, is not proposed")
    equal(both.first { $0.field == .genre }?.value, "House", "the genre from Discogs first")
    equal(both.first { $0.field == .genre }?.source, "Discogs", "said so")
    equal(both.first { $0.field == .cover }?.source, "Apple Music", "the cover from Apple first")
    let appleOnly = TrackInfo.proposals(apple: song, discogs: nil, wanted: [.genre, .album])
    equal(appleOnly.map(\.value), ["Alternative", "Jungle"], "without Discogs, Apple's genre; only the fields wanted")
    check(TrackInfo.proposals(apple: nil, discogs: nil, wanted: [.genre]).isEmpty, "nothing found, nothing proposed")
}

private func testTrackLookups(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("track-info")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    let rows: [(String, String, String, String, String, Int?, String, Int64)] = [
        // name, artist, album, title, genre, year, role, hidden
        ("1.mp3", "Daft Punk", "Discovery", "One More Time", "", nil, "track", 0),
        ("2.mp3", "Daft Punk", "Discovery", "Digital Love", "House", 2001, "track", 0),
        ("3.mp3", "Daft Punk feat. Romanthony", "Discovery (Deluxe)", "Too Long", "", nil, "track", 0),
        ("4.mp3", "Jungle", "", "Busy Earnin'", "Funk", 2014, "track", 0),
        ("5.wav", "Splice", "Pack", "Kick", "", nil, "sample", 0),
        ("6.mp3", "", "Discovery", "Nobody", "", nil, "track", 0),
        ("7.mp3", "Daft Punk", "Discovery", "Hidden", "", nil, "track", 1),
    ]
    for (name, artist, album, title, genre, year, role, hidden) in rows {
        try db.run(
            """
            INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind, music_role, artist, album,
                               title, genre, year, hidden, duration) VALUES(1, ?, ?, 'mp3', 1, 1, 1, 'music', ?, ?, ?, ?, ?, ?, ?, 200)
            """,
            [.text("/R/" + name), .text(name), .text(role), .text(artist), .text(album), .text(title), .text(genre),
             year.map { .int(Int64($0)) } ?? .null, .int(hidden)])
    }
    func sound(_ id: Int64) throws -> Sound? { try repo.search(SearchQuery()).first { $0.id == id } }

    let pending = try repo.pendingTrackLookups()
    equal(pending.map(\.soundIDs), [[1, 2, 3], [4]], "one question per album; samples, tracks without artist and hidden ones left out")
    equal(pending.first?.query, TrackInfo.Query(artist: "Daft Punk", album: "Discovery", title: "", duration: nil), "the album asked about")
    equal(pending.first?.wanted, [.genre, .year, .cover], "what one of its tracks lacks")
    equal(pending.last?.query, TrackInfo.Query(artist: "Jungle", album: "", title: "Busy Earnin'", duration: 200), "a track without album, with its length")
    equal(pending.last?.wanted, [.album, .cover], "it lacks its album and cover")

    let proposals = [
        TrackInfo.Proposal(field: .genre, value: "House", confidence: 0.9, source: "Discogs"),
        TrackInfo.Proposal(field: .year, value: "2001", confidence: 0.9, source: "Discogs"),
        TrackInfo.Proposal(field: .cover, value: "abc.jpg", confidence: 0.95, source: "Apple Music"),
    ]
    equal(try repo.saveTrackLookup(soundIDs: [1, 2, 3], proposals: proposals), 7, "proposed only what each track lacks")
    equal(try repo.pendingTrackLookups().map(\.soundIDs), [[4]], "the album is not asked about again")
    equal(try repo.trackLookupCount(), 3, "three tracks looked up")
    equal(Set(try repo.reviewBlocks(below: 1).map(\.field)), [.genre, .year, .cover], "the proposals wait in Review")

    let first = try repo.pendingSuggestions(for: 1).map(\.id)
    let undo = try repo.decide(suggestionIDs: first, accept: true)
    let accepted = try sound(1)
    check(accepted?.genre == "House" && accepted?.year == 2001 && accepted?.cover == "abc.jpg", "accepted: genre, year and cover set")
    check(accepted?.metadataEdited == true, "kept across rescans like a Get Info edit")
    equal(try sound(2)?.genre, "House", "the track that had a genre keeps it")
    try repo.apply(undo)
    let undone = try sound(1)
    check(undone?.genre == "" && undone?.year == nil && undone?.cover == "" && undone?.metadataEdited == false, "undo puts everything back")

    try repo.forgetTrackLookups()
    equal(try repo.pendingTrackLookups().count, 2, "Look Again asks about every track again")
    equal(try repo.saveTrackLookup(soundIDs: [1, 2, 3], proposals: proposals), 0, "a proposal made before is not made twice")

    var change = SoundRepository.InfoChange()
    change.cover = "mine.png"
    try repo.updateInfo(change, for: [4])
    check(try sound(4)?.cover == "mine.png" && sound(4)?.metadataEdited == false, "Get Info keeps a cover without marking the details")
    change.cover = ""
    try repo.updateInfo(change, for: [4])
    equal(try sound(4)?.cover, "", "and takes it away")
}

private func testStoredCovers(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("covers")
    defer { try? FileManager.default.removeItem(at: dir) }
    let folder = TrackInfo.coversFolder(besides: dir.appendingPathComponent("library.sqlite"))
    equal(folder.lastPathComponent, "Covers", "beside the catalogue")
    let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
    let name = try TrackInfo.storeCover(jpeg, in: folder)
    check(name?.hasSuffix(".jpg") == true, "a JPEG is kept: \(name ?? "nil")")
    check(FileManager.default.fileExists(atPath: folder.appendingPathComponent(name ?? "-").path), "in the folder")
    equal(try TrackInfo.storeCover(jpeg, in: folder), name, "the same picture keeps the same name")
    check(try TrackInfo.storeCover(Data([0x89, 0x50, 0x4E, 0x47, 9]), in: folder)?.hasSuffix(".png") == true, "a PNG too")
    check(try TrackInfo.storeCover(Data("<html>".utf8), in: folder) == nil, "anything else is not")
}

/// A v24 catalogue gains the kept cover and the list of tracks looked up.
private func testMigrationFromV24(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("track-info-v24")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    do {
        let old = try DatabaseManager(url: url, schemaURL: ctx.schemaV24)
        equal(try old.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, 24, "fixture is v24")
        try old.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
        try old.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, kind, music_role, artist, title) VALUES(1, '/R/a.mp3', 'a.mp3', 'mp3', 1, 1, 1, 'music', 'track', 'Jungle', 'Busy Earnin''')")
    }
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    equal(try db.query("PRAGMA user_version") { Int($0.int(0)) }.first ?? -1, DatabaseManager.currentVersion, "migrated")
    equal(try repo.search(SearchQuery()).first?.cover, "", "no cover kept yet")
    equal(try repo.pendingTrackLookups().count, 1, "the track waits to be looked up")
}

let trackInfoTests: [TestCase] = [
    ("track info matching", testTrackInfoMatching),
    ("track info lookups and proposals", testTrackLookups),
    ("track info covers", testStoredCovers),
    ("migration from v24", testMigrationFromV24),
]
