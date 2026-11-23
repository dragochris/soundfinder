import Foundation

// Club tracks to look up online (TrackInfo.swift), what was found as proposals, and accepting them.
nonisolated extension SoundRepository {
    /// One question to ask online and the tracks it answers for.
    struct TrackLookup: Equatable, Sendable {
        let query: TrackInfo.Query
        let soundIDs: [Int64]
        /// Where to look for a cover in the file itself.
        let firstPath: String
        /// What at least one of the tracks lacks. A cover counts as lacking when SoundFinder keeps none, even if the
        /// file has one: the file is looked at before asking.
        let wanted: Set<SuggestionField>
    }

    /// Club tracks with an artist and an album or a title that were not looked up yet: the tracks of one album (same
    /// main artist, same album) in one question, the others one by one.
    func pendingTrackLookups() throws -> [TrackLookup] {
        struct Row { let id: Int64; let path, artist, title, album, genre: String; let year: Int?; let cover: String; let duration: Double? }
        let rows = try db.query(
            """
            SELECT s.id, s.path, s.artist, s.title, s.album, s.genre, s.year, s.cover, s.duration FROM sounds s
            WHERE \(Room.club.condition!) AND s.hidden = 0 AND s.missing = 0 AND s.artist != ''
              AND (s.album != '' OR s.title != '')
              AND NOT EXISTS (SELECT 1 FROM track_lookups l WHERE l.sound_id = s.id)
            ORDER BY s.id
            """
        ) {
            Row(id: $0.int(0), path: $0.text(1), artist: $0.text(2), title: $0.text(3), album: $0.text(4), genre: $0.text(5),
                year: $0.isNull(6) ? nil : Int($0.int(6)), cover: $0.text(7), duration: $0.isNull(8) ? nil : $0.double(8))
        }
        var order: [String] = [], groups: [String: [Row]] = [:]
        for row in rows {
            let key = row.album.isEmpty ? "#\(row.id)" : TrackInfo.key(TrackInfo.mainArtist(row.artist)) + "|" + TrackInfo.key(row.album)
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(row)
        }
        return order.map { key in
            let rows = groups[key]!, first = rows[0]
            var wanted = Set<SuggestionField>()
            for row in rows {
                if row.genre.isEmpty { wanted.insert(.genre) }
                if row.year == nil { wanted.insert(.year) }
                if row.album.isEmpty { wanted.insert(.album) }
                if row.cover.isEmpty { wanted.insert(.cover) }
            }
            let query = TrackInfo.Query(
                artist: TrackInfo.mainArtist(first.artist), album: first.album, title: first.album.isEmpty ? first.title : "",
                duration: first.album.isEmpty ? first.duration : nil)
            return TrackLookup(query: query, soundIDs: rows.map(\.id), firstPath: first.path, wanted: wanted)
        }
    }

    /// Marks the tracks as looked up and files what was found as proposals, for the fields each one lacks.
    /// Returns how many proposals were added.
    @discardableResult
    func saveTrackLookup(soundIDs: [Int64], proposals: [TrackInfo.Proposal]) throws -> Int {
        var added = 0
        try db.transaction {
            let now = Date().timeIntervalSince1970
            for id in soundIDs {
                try db.run("INSERT OR REPLACE INTO track_lookups(sound_id, looked_at) VALUES(?, ?)", [.int(id), .double(now)])
            }
            added = try addSuggestions(soundIDs.flatMap { id in
                proposals.map {
                    NewSuggestion(soundID: id, field: $0.field, value: $0.value, confidence: $0.confidence, source: $0.source,
                                  sourceVersion: TrackInfo.version)
                }
            })
        }
        return added
    }

    func trackLookupCount() throws -> Int {
        try db.query("SELECT COUNT(*) FROM track_lookups") { Int($0.int(0)) }.first ?? 0
    }

    /// Every track is asked about again (a proposal decided before is not asked again).
    func forgetTrackLookups() throws {
        try db.run("DELETE FROM track_lookups")
    }

    /// Get Info: a cover kept for these sounds ('' takes it away; the file's own shows again).
    func setCover(_ name: String, for soundIDs: [Int64]) throws {
        try db.transaction {
            for id in soundIDs { try db.run("UPDATE sounds SET cover = ? WHERE id = ?", [.text(name), .int(id)]) }
        }
    }

    // MARK: - Accepting

    func trackInfoBefore(of soundID: Int64) throws -> TrackInfoBefore {
        try db.query("SELECT album, genre, year, cover, metadata_edited FROM sounds WHERE id = ?", [.int(soundID)]) {
            TrackInfoBefore(album: $0.text(0), genre: $0.text(1), year: $0.isNull(2) ? nil : Int($0.int(2)), cover: $0.text(3),
                            edited: $0.int(4) != 0)
        }.first ?? TrackInfoBefore(album: "", genre: "", year: nil, cover: "", edited: false)
    }

    /// An accepted album, genre or year is kept across rescans, as if set in Get Info; a cover is SoundFinder's anyway.
    func writeTrackInfo(_ field: SuggestionField, _ value: String, soundID: Int64) throws {
        switch field {
        case .genre, .album:
            try db.run("UPDATE sounds SET \(field.rawValue) = ?, metadata_edited = 1 WHERE id = ?", [.text(value), .int(soundID)])
        case .year:
            guard let year = Int(value) else { return }
            try db.run("UPDATE sounds SET year = ?, metadata_edited = 1 WHERE id = ?", [.int(Int64(year)), .int(soundID)])
        case .cover:
            try db.run("UPDATE sounds SET cover = ? WHERE id = ?", [.text(value), .int(soundID)])
        default:
            return
        }
    }
}
