import Foundation

/// All SQL used by the app lives here.
nonisolated final class SoundRepository: @unchecked Sendable {
    /// Internal so the other `SoundRepository` files (catalogue, suggestions, log) can use it.
    let db: DatabaseManager

    init(db: DatabaseManager) { self.db = db }

    // MARK: - Roots

    func rootID(for path: String) throws -> Int64 {
        try db.run(
            "INSERT OR IGNORE INTO library_roots(path, added_at) VALUES(?, ?)",
            [.text(path), .double(Date().timeIntervalSince1970)])
        return try db.query("SELECT id FROM library_roots WHERE path = ?", [.text(path)]) { $0.int(0) }[0]
    }

    func rootPaths() throws -> [String] {
        try db.query("SELECT path FROM library_roots ORDER BY added_at") { $0.text(0) }
    }

    /// Every scanned folder with its id, so a sound's place can be shown as a path.
    func roots() throws -> [Int64: String] {
        Dictionary(
            try db.query("SELECT id, path FROM library_roots") { ($0.int(0), $0.text(1)) },
            uniquingKeysWith: { first, _ in first })
    }

    /// The library root that contains `path` (the deepest one when roots are nested).
    func rootContaining(path: String) throws -> (id: Int64, path: String)? {
        let roots = try db.query("SELECT id, path FROM library_roots") { (id: $0.int(0), path: $0.text(1)) }
        return roots
            .filter { LibraryPath.isInside(path, root: $0.path) }
            .max { $0.path.count < $1.path.count }
    }

    // MARK: - Scanning

    func knownFiles(rootID: Int64) throws -> [String: KnownFile] {
        let rows = try db.query(
            """
            SELECT path, file_mtime, file_size, meta_version,
                   (fingerprint != '' OR file_id != 0 OR volume_id != ''), missing
            FROM sounds WHERE root_id = ?
            """,
            [.int(rootID)]
        ) {
            (path: $0.text(0),
             file: KnownFile(
                modified: $0.double(1), fileSize: $0.int(2), metaVersion: Int($0.int(3)),
                hasIdentity: $0.int(4) != 0, missing: $0.int(5) != 0))
        }
        return Dictionary(rows.map { ($0.path, $0.file) }, uniquingKeysWith: { first, _ in first })
    }

    /// A stored sound whose file may have moved: the row a new path could inherit.
    private struct MoveCandidate {
        let id: Int64
        let path: String
        let rootID: Int64
        let fileName: String
        let identity: FileIdentity
        let missing: Bool
    }

    /// Stores a scan in one transaction, and returns what it did (`unchanged` is left for the caller).
    ///
    /// - A file whose path is already stored is updated in place.
    /// - A file at a new path takes over the row of a stored file that is gone and has the same
    ///   content fingerprint (see `matchMoves`), so tags, stars, playlists, categories, edited
    ///   metadata and analysis follow the file. Otherwise it becomes a new row.
    /// - A stored file of this root that was not seen is marked `missing`, never deleted.
    @discardableResult
    func apply(_ result: ScanResult, rootID: Int64) throws -> IndexSummary {
        var summary = IndexSummary()
        try db.transaction {
            let now = Date().timeIntervalSince1970

            // Files that were already known and unchanged, but had no identity before schema v9.
            for update in result.identityUpdates {
                try db.run(
                    "UPDATE sounds SET volume_id = ?, file_id = ?, fingerprint = ? WHERE path = ?",
                    [.text(update.identity.volumeID), .int(update.identity.fileID),
                     .text(update.identity.fingerprint), .text(update.path)])
            }

            var newPaths: [ScannedSound] = []
            for file in result.changed {
                let stored = try db.query(
                    "SELECT id FROM sounds WHERE path = ?", [.text(file.path)]) { $0.int(0) }
                if stored.isEmpty {
                    newPaths.append(file)
                } else {
                    try upsert(file, rootID: rootID, now: now)
                    try db.run("UPDATE sounds SET changed_at = ? WHERE path = ?", [.double(now), .text(file.path)])
                    summary.updated += 1
                }
            }

            let moves = try matchMoves(newPaths, rootID: rootID, seenPaths: result.seenPaths)
            for (file, soundID) in moves {
                try rebind(soundID, to: file, rootID: rootID)
                try updateRecordingInfoFromFile(file.metadata.info, path: file.path)
                try db.run("UPDATE sounds SET changed_at = ? WHERE id = ?", [.double(now), .int(soundID)])
                summary.moved += 1
            }
            let moved = Set(moves.map { $0.file.path })
            for file in newPaths where !moved.contains(file.path) {
                try upsert(file, rootID: rootID, now: now)
                try updateRecordingInfoFromFile(file.metadata.info, path: file.path)
                summary.added += 1
            }

            // Whatever of this root's files was not found, and did not move, is missing.
            let stored = try db.query(
                "SELECT id, path, missing FROM sounds WHERE root_id = ?", [.int(rootID)]
            ) { (id: $0.int(0), path: $0.text(1), missing: $0.int(2) != 0) }
            for entry in stored where !entry.missing && !result.seenPaths.contains(entry.path) {
                try db.run("UPDATE sounds SET missing = 1 WHERE id = ?", [.int(entry.id)])
                summary.missing += 1
            }
            try db.run("UPDATE library_roots SET last_scan = ? WHERE id = ?", [.double(now), .int(rootID)])
            // New files take the type of their folder.
            try applyFolderKinds(rootIDs: [rootID])
        }
        return summary
    }

    /// Inserts the file, or updates the row that already has its path.
    private func upsert(_ file: ScannedSound, rootID: Int64, now: Double) throws {
        try db.run(
            """
            INSERT INTO sounds(root_id, path, file_name, format, duration, sample_rate,
                               channels, bit_depth, file_size, file_mtime, added_at, library, folders,
                               title, description, designer, keywords, meta_version,
                               volume_id, file_id, fingerprint, artist, album, genre, loop_hint, year, scene, take, missing)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0)
            ON CONFLICT(path) DO UPDATE SET
                file_name = excluded.file_name, format = excluded.format,
                duration = excluded.duration, sample_rate = excluded.sample_rate,
                channels = excluded.channels, bit_depth = excluded.bit_depth,
                file_size = excluded.file_size,
                file_mtime = excluded.file_mtime,
                library = excluded.library, folders = excluded.folders,
                -- metadata the user edited is never overwritten by what is in the file
                title = CASE WHEN sounds.metadata_edited = 1 THEN sounds.title ELSE excluded.title END,
                description = CASE WHEN sounds.metadata_edited = 1 THEN sounds.description ELSE excluded.description END,
                designer = CASE WHEN sounds.metadata_edited = 1 THEN sounds.designer ELSE excluded.designer END,
                keywords = CASE WHEN sounds.metadata_edited = 1 THEN sounds.keywords ELSE excluded.keywords END,
                meta_version = excluded.meta_version,
                volume_id = excluded.volume_id, file_id = excluded.file_id,
                fingerprint = excluded.fingerprint,
                artist = CASE WHEN sounds.metadata_edited = 1 THEN sounds.artist ELSE excluded.artist END,
                album = CASE WHEN sounds.metadata_edited = 1 THEN sounds.album ELSE excluded.album END,
                genre = CASE WHEN sounds.metadata_edited = 1 THEN sounds.genre ELSE excluded.genre END,
                loop_hint = excluded.loop_hint,
                year = CASE WHEN sounds.metadata_edited = 1 THEN sounds.year ELSE excluded.year END,
                scene = excluded.scene, take = excluded.take,
                music_role_guess = '',   -- the file changed: the proposals are worked out again
                instrument_guess = '', instrument_heard = 0,
                missing = 0
            """,
            [.int(rootID), .text(file.path), .text(file.fileName), .text(file.format),
             file.duration.map(SQLValue.double) ?? .null,
             file.sampleRate.map(SQLValue.double) ?? .null,
             file.channels.map { SQLValue.int(Int64($0)) } ?? .null,
             file.bitDepth.map { SQLValue.int(Int64($0)) } ?? .null,
             .int(file.fileSize), .double(file.modified), .double(now),
             .text(file.library), .text(file.folders),
             .text(file.metadata.title), .text(file.metadata.description),
             .text(file.metadata.designer), .text(file.metadata.keywords),
             .int(Int64(file.onlineOnly ? 0 : MetadataReader.version)),   // read again once it is on the Mac
             .text(file.identity.volumeID), .int(file.identity.fileID), .text(file.identity.fingerprint),
             .text(file.metadata.artist), .text(file.metadata.album), .text(file.metadata.genre),
             .int(Int64(file.metadata.loopHint.rawValue)), file.metadata.year.map { SQLValue.int(Int64($0)) } ?? .null,
             .text(file.metadata.scene), .text(file.metadata.take)])
    }

    /// Pairs files found at new paths with stored sounds that are gone and have the same content.
    ///
    /// A stored sound is only a candidate when its file is really gone: it is marked missing, or
    /// (same root) the scan did not see its path, or (another root) that root is mounted and the
    /// path no longer exists. A file that is still there is never taken over, so two live files with
    /// identical content stay two sounds; and a root that is not mounted keeps its sounds.
    ///
    /// Several files with identical content are paired by volume + inode first, then by file
    /// name, then in id order; every stored sound is used at most once.
    private func matchMoves(
        _ files: [ScannedSound], rootID: Int64, seenPaths: Set<String>
    ) throws -> [(file: ScannedSound, soundID: Int64)] {
        var pending = files.filter { !$0.identity.fingerprint.isEmpty }.sorted { $0.path < $1.path }
        guard !pending.isEmpty else { return [] }

        var mountedRoots: [Int64: Bool] = [:]
        func isMounted(_ id: Int64) throws -> Bool {
            if let known = mountedRoots[id] { return known }
            let path = try db.query("SELECT path FROM library_roots WHERE id = ?", [.int(id)]) { $0.text(0) }.first
            var isDirectory: ObjCBool = false
            let mounted = path.map { FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && isDirectory.boolValue } ?? false
            mountedRoots[id] = mounted
            return mounted
        }

        var pools: [String: [MoveCandidate]] = [:]
        func pool(for fingerprint: String) throws -> [MoveCandidate] {
            if let cached = pools[fingerprint] { return cached }
            let rows = try db.query(
                """
                SELECT id, path, root_id, file_name, volume_id, file_id, fingerprint, missing
                FROM sounds WHERE fingerprint = ? ORDER BY id
                """,
                [.text(fingerprint)]
            ) {
                MoveCandidate(
                    id: $0.int(0), path: $0.text(1), rootID: $0.int(2), fileName: $0.text(3),
                    identity: FileIdentity(volumeID: $0.text(4), fileID: $0.int(5), fingerprint: $0.text(6)),
                    missing: $0.int(7) != 0)
            }
            var gone: [MoveCandidate] = []
            for candidate in rows {
                if candidate.missing {
                    gone.append(candidate)
                } else if candidate.rootID == rootID {
                    if !seenPaths.contains(candidate.path) { gone.append(candidate) }
                } else if try isMounted(candidate.rootID), !FileManager.default.fileExists(atPath: candidate.path) {
                    gone.append(candidate)
                }
            }
            pools[fingerprint] = gone
            return gone
        }

        let passes: [(ScannedSound, MoveCandidate) -> Bool] = [
            { file, candidate in file.identity.isSameFile(as: candidate.identity) },
            { file, candidate in file.fileName == candidate.fileName },
            { _, _ in true },
        ]
        var claimed = Set<Int64>()
        var matches: [(file: ScannedSound, soundID: Int64)] = []
        for pass in passes {
            var unmatched: [ScannedSound] = []
            for file in pending {
                let candidates = try pool(for: file.identity.fingerprint)
                if let hit = candidates.first(where: { !claimed.contains($0.id) && pass(file, $0) }) {
                    claimed.insert(hit.id)
                    matches.append((file: file, soundID: hit.id))
                } else {
                    unmatched.append(file)
                }
            }
            pending = unmatched
        }
        return matches
    }

    /// Points an existing row at `file`: new path, root, folders and file facts; its relations stay.
    /// Descriptive metadata the user edited is kept. Audio analysis is kept when the content is
    /// the same, even if the file's modification date differs (a copy made without preserving it).
    private func rebind(_ soundID: Int64, to file: ScannedSound, rootID: Int64) throws {
        let oldFingerprint = try db.query(
            "SELECT fingerprint FROM sounds WHERE id = ?", [.int(soundID)]) { $0.text(0) }.first ?? ""
        if !file.identity.fingerprint.isEmpty, file.identity.fingerprint == oldFingerprint {
            try db.run(
                """
                UPDATE sound_features SET file_mtime = ?
                WHERE sound_id = ? AND file_mtime = (SELECT file_mtime FROM sounds WHERE id = ?)
                """,
                [.double(file.modified), .int(soundID), .int(soundID)])
            try db.run(
                """
                UPDATE sound_analysis SET file_mtime = ?
                WHERE sound_id = ? AND file_mtime = (SELECT file_mtime FROM sounds WHERE id = ?)
                """,
                [.double(file.modified), .int(soundID), .int(soundID)])
        }
        try db.run(
            """
            UPDATE sounds SET
                root_id = ?, path = ?, file_name = ?, format = ?, duration = ?, sample_rate = ?,
                channels = ?, bit_depth = ?, file_size = ?, file_mtime = ?, library = ?, folders = ?,
                title = CASE WHEN metadata_edited = 1 THEN title ELSE ? END,
                description = CASE WHEN metadata_edited = 1 THEN description ELSE ? END,
                designer = CASE WHEN metadata_edited = 1 THEN designer ELSE ? END,
                keywords = CASE WHEN metadata_edited = 1 THEN keywords ELSE ? END,
                meta_version = ?, volume_id = ?, file_id = ?, fingerprint = ?,
                artist = CASE WHEN metadata_edited = 1 THEN artist ELSE ? END,
                album = CASE WHEN metadata_edited = 1 THEN album ELSE ? END,
                genre = CASE WHEN metadata_edited = 1 THEN genre ELSE ? END,
                loop_hint = ?,
                year = CASE WHEN metadata_edited = 1 THEN year ELSE ? END,
                scene = ?, take = ?, music_role_guess = '',
                instrument_guess = '', instrument_heard = 0, missing = 0
            WHERE id = ?
            """,
            [.int(rootID), .text(file.path), .text(file.fileName), .text(file.format),
             file.duration.map(SQLValue.double) ?? .null,
             file.sampleRate.map(SQLValue.double) ?? .null,
             file.channels.map { SQLValue.int(Int64($0)) } ?? .null,
             file.bitDepth.map { SQLValue.int(Int64($0)) } ?? .null,
             .int(file.fileSize), .double(file.modified),
             .text(file.library), .text(file.folders),
             .text(file.metadata.title), .text(file.metadata.description),
             .text(file.metadata.designer), .text(file.metadata.keywords),
             .int(Int64(file.onlineOnly ? 0 : MetadataReader.version)),   // read again once it is on the Mac
             .text(file.identity.volumeID), .int(file.identity.fileID), .text(file.identity.fingerprint),
             .text(file.metadata.artist), .text(file.metadata.album), .text(file.metadata.genre),
             .int(Int64(file.metadata.loopHint.rawValue)), file.metadata.year.map { SQLValue.int(Int64($0)) } ?? .null,
             .text(file.metadata.scene), .text(file.metadata.take),
             .int(soundID)])
    }

    // MARK: - Missing files

    func missingCount() throws -> Int {
        try db.query("SELECT COUNT(*) FROM sounds WHERE missing = 1") { Int($0.int(0)) }.first ?? 0
    }

    /// Deletes every sound whose file is missing, with its tags, categories, playlist entries,
    /// analysis and embeddings. Files on disk are not touched. Returns how many were removed.
    @discardableResult
    func removeMissing() throws -> Int {
        var removed = 0
        try db.transaction {
            removed = try db.query("SELECT COUNT(*) FROM sounds WHERE missing = 1") { Int($0.int(0)) }.first ?? 0
            try db.run("DELETE FROM sounds WHERE missing = 1")
        }
        return removed
    }

    /// Points a sound (normally a missing one) at the file the user picked.
    ///
    /// If that file is already in the library as another sound (a rescan found it first), the other
    /// row's tags, categories, playlist entries, star and edited metadata are folded into this one
    /// and the other row is deleted, so nothing the user did to either is lost.
    func relocate(soundID: Int64, to file: ScannedSound, rootID: Int64) throws {
        try db.transaction {
            let other = try db.query(
                "SELECT id FROM sounds WHERE path = ? AND id != ?", [.text(file.path), .int(soundID)]
            ) { $0.int(0) }.first
            if let other { try fold(other, into: soundID) }
            try rebind(soundID, to: file, rootID: rootID)
        }
    }

    private func fold(_ otherID: Int64, into soundID: Int64) throws {
        let ids: [SQLValue] = [.int(soundID), .int(otherID)]
        try db.run(
            "INSERT OR IGNORE INTO sound_tags(sound_id, tag_id) SELECT ?, tag_id FROM sound_tags WHERE sound_id = ?",
            ids)
        try db.run(
            """
            INSERT OR IGNORE INTO sound_categories(sound_id, category_id)
            SELECT ?, category_id FROM sound_categories WHERE sound_id = ?
            """,
            ids)
        try db.run(
            """
            INSERT OR IGNORE INTO playlist_sounds(playlist_id, sound_id, position, added_at)
            SELECT playlist_id, ?, position, added_at FROM playlist_sounds WHERE sound_id = ?
            """,
            ids)
        try db.run(
            "UPDATE sounds SET starred = 1 WHERE id = ? AND (SELECT starred FROM sounds WHERE id = ?) = 1",
            ids)
        try db.run(
            """
            UPDATE sounds SET
                title = (SELECT title FROM sounds WHERE id = ?2),
                description = (SELECT description FROM sounds WHERE id = ?2),
                designer = (SELECT designer FROM sounds WHERE id = ?2),
                keywords = (SELECT keywords FROM sounds WHERE id = ?2),
                metadata_edited = 1
            WHERE id = ?1 AND metadata_edited = 0
              AND (SELECT metadata_edited FROM sounds WHERE id = ?2) = 1
            """,
            ids)
        // the uses of both add up
        try db.run(
            """
            INSERT INTO sound_uses(sound_id, count, last_used)
            SELECT ?1, count, last_used FROM sound_uses WHERE sound_id = ?2
            ON CONFLICT(sound_id) DO UPDATE SET count = count + excluded.count,
                last_used = MAX(COALESCE(last_used, 0), COALESCE(excluded.last_used, 0))
            """,
            ids)
        try db.run("DELETE FROM sounds WHERE id = ?", [.int(otherID)])
    }

    /// One more use of each sound (handed to another application or exported), at `date`.
    func recordUse(_ soundIDs: [Int64], at date: Date = Date()) throws {
        try db.transaction {
            for id in Set(soundIDs) {
                try db.run(
                    """
                    INSERT INTO sound_uses(sound_id, count, last_used) VALUES(?, 1, ?)
                    ON CONFLICT(sound_id) DO UPDATE SET count = count + 1, last_used = excluded.last_used
                    """,
                    [.int(id), .double(date.timeIntervalSince1970)])
            }
        }
    }

    // MARK: - Search

    /// Runs a parsed query. Word terms match file name, folder path and library (prefix match,
    /// plus thesaurus synonyms when given); `-` terms exclude; `library:` terms are scoped.
    /// Filters narrow the result further. With no search text, everything is listed by name.
    func search(
        _ query: SearchQuery, filters: SearchFilters = SearchFilters(),
        thesaurus: Thesaurus? = nil, limit: Int = 1000
    ) throws -> [Sound] {
        var conditions: [String] = []
        var params: [SQLValue] = []

        let match = query.matchExpression(thesaurus: thesaurus)
        let from: String
        var order: String
        var orderParams: [SQLValue] = []
        if let match {
            from = "sounds_fts JOIN sounds s ON s.id = sounds_fts.rowid"
            // name and title count most, then the artist; the recording fields least
            order = "bm25(sounds_fts, 10.0, 3.0, 1.0, 10.0, 4.0, 2.0, 5.0, 1.5, 1.0, 1.5, 1.5, 1.0, 6.0, 4.0, 2.0, 3.0, 2.0)"
            conditions.append("sounds_fts MATCH ?")
            params.append(.text(match))
        } else {
            from = "sounds s"
            order = "s.file_name COLLATE NOCASE"
            if let playlistID = filters.playlistID {
                // the list's own order; sounds that are there by its rules follow, by name
                order = "COALESCE((SELECT ps.position FROM playlist_sounds ps WHERE ps.playlist_id = ? AND ps.sound_id = s.id), 9e18), s.file_name COLLATE NOCASE"
                orderParams = [.int(playlistID)]
            }
        }

        if filters.missingOnly {
            conditions.append("s.missing = 1")
        } else {
            conditions.append(filters.hiddenOnly ? "s.hidden = 1" : "s.hidden = 0")
        }
        if let playlistID = filters.playlistID {
            let member = "EXISTS (SELECT 1 FROM playlist_sounds ps WHERE ps.sound_id = s.id AND ps.playlist_id = ?)"
            if let rules = filters.rules, let compiled = Self.condition(for: rules) {
                // a smart list: what was put in by hand, and what passes the rules
                conditions.append("(\(member) OR \(compiled.sql))")
                params.append(.int(playlistID))
                params.append(contentsOf: compiled.params)
            } else {
                conditions.append(member)
                params.append(.int(playlistID))
            }
        }
        if let kind = filters.kind {
            conditions.append("s.kind = ?")
            params.append(.text(kind.rawValue))
        }
        if let room = filters.room?.condition { conditions.append(room) }
        if filters.unclassifiedOnly { conditions.append("s.kind = ''") }
        if let ids = filters.soundIDs {
            conditions.append("s.id IN (\(ids.isEmpty ? "NULL" : ids.map(String.init).joined(separator: ",")))")
        }
        if let importID = filters.importID {
            conditions.append("s.id IN (SELECT sound_id FROM import_sounds WHERE import_id = ?)")
            params.append(.int(importID))
        }

        if let exclusion = query.exclusionExpression() {
            conditions.append("s.id NOT IN (SELECT rowid FROM sounds_fts WHERE sounds_fts MATCH ?)")
            params.append(.text(exclusion))
        }
        for scope in query.scoped {
            if scope.isExactName {
                conditions.append("s.library = ? COLLATE NOCASE")
                params.append(.text(scope.library))
            } else {
                conditions.append("s.library LIKE ? ESCAPE '\\'")
                params.append(.text("%" + Self.escapeLike(scope.library) + "%"))
            }
        }
        for tagID in filters.tagIDs.sorted() {
            // the tag itself or any tag inside it ("Ambience" also finds "Ambience/Rain")
            let name = try db.query("SELECT name FROM tags WHERE id = ?", [.int(tagID)]) { $0.text(0) }.first ?? ""
            let condition = Self.hasTagCondition(name)
            conditions.append(condition.sql)
            params.append(contentsOf: condition.params)
        }
        if filters.playlistID == nil, let rules = filters.rules, let compiled = Self.condition(for: rules) {
            conditions.append(compiled.sql)
            params.append(contentsOf: compiled.params)
        }
        if !filters.categoryIDs.isEmpty {
            let marks = filters.categoryIDs.map { _ in "?" }.joined(separator: ", ")
            conditions.append(
                "EXISTS (SELECT 1 FROM sound_categories sc WHERE sc.sound_id = s.id AND sc.category_id IN (\(marks)))")
            params.append(contentsOf: filters.categoryIDs.sorted().map(SQLValue.int))
        }
        if !filters.disabledLibraries.isEmpty {
            let marks = filters.disabledLibraries.map { _ in "?" }.joined(separator: ", ")
            conditions.append("(s.root_id || '|' || s.library) NOT IN (\(marks))")
            params.append(contentsOf: filters.disabledLibraries.sorted().map(SQLValue.text))
        }
        if filters.starredOnly {
            conditions.append("s.starred = 1")
        }
        if let folder = filters.folder {
            conditions.append("s.root_id = ?")
            params.append(.int(folder.rootID))
            if !folder.path.isEmpty {
                conditions.append("(s.folders = ? COLLATE NOCASE OR s.folders LIKE ? ESCAPE '\\' )")
                params.append(.text(folder.path))
                params.append(.text(Self.escapeLike(folder.path) + "/%"))
            }
        }
        if let key = filters.pendingSuggestion {
            conditions.append(
                "EXISTS (SELECT 1 FROM suggestions g WHERE g.sound_id = s.id AND g.status = 0 AND g.field = ? AND g.value = ?)")
            params.append(.text(key.field.rawValue))
            params.append(.text(key.value))
        }
        if let since = filters.addedAfter {
            conditions.append("s.added_at >= ?")
            params.append(.double(since.timeIntervalSince1970))
        }
        if let since = filters.changedAfter {
            conditions.append("s.changed_at >= ?")
            params.append(.double(since.timeIntervalSince1970))
        }
        params.append(contentsOf: orderParams)
        params.append(.int(Int64(limit)))

        let whereClause = conditions.isEmpty ? "" : "WHERE " + conditions.joined(separator: " AND ")
        return try db.query(
            """
            SELECT s.id, s.path, s.file_name, s.format, s.duration, s.added_at,
                   s.library, s.folders, s.starred,
                   s.title, s.description, s.designer, s.keywords, s.metadata_edited, s.missing,
                   s.sample_rate, s.channels, s.bit_depth, s.file_size, s.file_mtime, s.root_id, s.kind,
                   s.rating, s.label, s.source, s.licence, s.licence_expires, s.microphone, s.location,
                   s.latitude, s.longitude, s.recorded_at, s.gear,
                   a.sound_id IS NOT NULL AND a.failed = 0, a.loudness, a.loudness_range, a.sample_peak,
                   a.true_peak, a.rms, a.centroid, a.layout, s.fingerprint, s.kind_inherited, s.kind_review,
                   m.sound_id IS NOT NULL AND m.failed = 0, m.bpm, m.bpm_confidence, m.bpm_from_name, m.musical_key,
                   m.key_confidence, m.key_from_name, m.cutoff, m.clipping, m.dc_offset, m.lead_silence, m.tail_silence,
                   o.bpm, o.musical_key, u.count, u.last_used, s.artist, s.album, s.genre, s.year,
                   s.scene, s.take, COALESCE(NULLIF(s.instrument, ''), s.instrument_guess), s.instrument != '', s.loop_hint,
                   s.cover
            FROM \(from) LEFT JOIN sound_analysis a ON a.sound_id = s.id
            LEFT JOIN music_analysis m ON m.sound_id = s.id
            LEFT JOIN music_overrides o ON o.sound_id = s.id
            LEFT JOIN sound_uses u ON u.sound_id = s.id
            \(whereClause) ORDER BY \(order) LIMIT ?
            """,
            params, map: Self.sound)
    }

    private static func escapeLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    /// A corrected version of `text` built from words that exist in the library, if any.
    func suggestion(for text: String) throws -> String? {
        let vocabulary = try db.query("SELECT term, doc FROM sounds_vocab") {
            DidYouMean.Entry(term: $0.text(0), docs: Int($0.int(1)))
        }
        return DidYouMean.suggest(for: text, vocabulary: vocabulary)
    }

    /// Libraries (first folder under each root) with their sound counts.
    func libraries() throws -> [LibraryInfo] {
        try db.query(
            """
            SELECT root_id, library, COUNT(*) FROM sounds WHERE hidden = 0
            GROUP BY root_id, library ORDER BY library COLLATE NOCASE
            """
        ) { LibraryInfo(rootID: $0.int(0), name: $0.text(1), count: Int($0.int(2))) }
    }

    func setStarred(_ starred: Bool, for soundID: Int64) throws {
        try db.run("UPDATE sounds SET starred = ? WHERE id = ?", [.int(starred ? 1 : 0), .int(soundID)])
    }

    func totalCount() throws -> Int {
        try db.query("SELECT COUNT(*) FROM sounds WHERE hidden = 0") { Int($0.int(0)) }.first ?? 0
    }

    /// Starred sounds, in one room or (nil) everywhere.
    func starredCount(in room: Room? = nil) throws -> Int {
        let inRoom = room?.condition.map { " AND " + $0 } ?? ""
        return try db.query("SELECT COUNT(*) FROM sounds s WHERE s.hidden = 0 AND s.starred = 1\(inRoom)") { Int($0.int(0)) }.first ?? 0
    }

    /// Sounds added since `date`, in one room or (nil) everywhere.
    func addedCount(since date: Date, in room: Room? = nil) throws -> Int {
        let inRoom = room?.condition.map { " AND " + $0 } ?? ""
        return try db.query("SELECT COUNT(*) FROM sounds s WHERE s.hidden = 0 AND s.added_at >= ?\(inRoom)", [.double(date.timeIntervalSince1970)]) {
            Int($0.int(0))
        }.first ?? 0
    }

    /// Sounds a scan found changed or moved since `date`.
    func changedCount(since date: Date) throws -> Int {
        try db.query("SELECT COUNT(*) FROM sounds WHERE hidden = 0 AND changed_at >= ?", [.double(date.timeIntervalSince1970)]) {
            Int($0.int(0))
        }.first ?? 0
    }

    /// The missing sounds as the search for their files needs them.
    func missingWanted() throws -> [MissingFinder.Wanted] {
        try db.query("SELECT id, file_name, file_size, fingerprint FROM sounds WHERE missing = 1") {
            MissingFinder.Wanted(soundID: $0.int(0), fileName: $0.text(1), fileSize: $0.int(2), fingerprint: $0.text(3))
        }
    }

    func hiddenCount() throws -> Int {
        try db.query("SELECT COUNT(*) FROM sounds WHERE hidden = 1") { Int($0.int(0)) }.first ?? 0
    }

    private nonisolated static func sound(_ row: Row) -> Sound {
        Sound(
            id: row.int(0), path: row.text(1), fileName: row.text(2), format: row.text(3),
            duration: row.isNull(4) ? nil : row.double(4),
            addedAt: Date(timeIntervalSince1970: row.double(5)),
            library: row.text(6), folders: row.text(7), starred: row.int(8) != 0,
            title: row.text(9), description: row.text(10), designer: row.text(11),
            keywords: row.text(12), metadataEdited: row.int(13) != 0, missing: row.int(14) != 0,
            sampleRate: row.isNull(15) ? nil : row.double(15),
            channels: row.isNull(16) ? nil : Int(row.int(16)),
            bitDepth: row.isNull(17) ? nil : Int(row.int(17)),
            fileSize: row.int(18), modified: Date(timeIntervalSince1970: row.double(19)), rootID: row.int(20),
            kind: SoundKind(stored: row.text(21)), kindInherited: row.int(42) != 0, kindToReview: row.int(43) != 0,
            rating: Int(row.int(22)), label: ColorLabel(rawValue: Int(row.int(23))),
            info: RecordingInfo(
                source: row.text(24), licence: row.text(25), licenceExpires: date(row, 26),
                microphone: row.text(27), location: row.text(28), latitude: optional(row, 29),
                longitude: optional(row, 30), recordedAt: date(row, 31), gear: row.text(32)),
            analysis: row.int(33) == 0 ? nil : SoundLevels(
                loudness: optional(row, 34), loudnessRange: optional(row, 35), samplePeak: optional(row, 36),
                truePeak: optional(row, 37), rms: optional(row, 38), centroid: optional(row, 39), layout: row.text(40)),
            fingerprint: row.text(41),
            music: musicInfo(row),
            uses: row.isNull(58) ? 0 : Int(row.int(58)), lastUsed: date(row, 59),
            artist: row.text(60), album: row.text(61), genre: row.text(62), year: row.isNull(63) ? nil : Int(row.int(63)),
            scene: row.text(64), take: row.text(65), instrument: Instrument(rawValue: row.text(66)),
            instrumentDecided: row.int(67) != 0, loopHint: MusicRole.LoopHint(rawValue: Int(row.int(68))) ?? .none,
            cover: row.text(69))
    }

    /// The music analysis with what was set by hand on top; nil when there is neither.
    private nonisolated static func musicInfo(_ row: Row) -> MusicInfo? {
        let analysed = row.int(44) != 0
        let bpmByHand = optional(row, 56), keyByHand = row.isNull(57) ? nil : row.text(57)
        guard analysed || bpmByHand != nil || keyByHand != nil else { return nil }
        var info = analysed ? MusicInfo(
            bpm: optional(row, 45), bpmConfidence: row.double(46), key: row.isNull(48) ? nil : row.text(48),
            keyConfidence: row.double(49), bpmFromName: row.int(47) != 0, keyFromName: row.int(50) != 0,
            cutoff: optional(row, 51), clipping: Int(row.int(52)), dcOffset: row.double(53),
            leadingSilence: row.double(54), trailingSilence: row.double(55)) : MusicInfo()
        if let bpmByHand {
            info.bpm = bpmByHand
            info.bpmConfidence = 1
            info.bpmByHand = true
        }
        if let keyByHand {
            info.key = keyByHand
            info.keyConfidence = 1
            info.keyByHand = true
        }
        return info
    }

    private nonisolated static func optional(_ row: Row, _ index: Int32) -> Double? {
        row.isNull(index) ? nil : row.double(index)
    }

    private nonisolated static func date(_ row: Row, _ index: Int32) -> Date? {
        row.isNull(index) ? nil : Date(timeIntervalSince1970: row.double(index))
    }

    // MARK: - Tags

    /// Every tag with how many sounds use it. A tag with tags inside it counts the sounds of the whole family.
    func tags() throws -> [Tag] {
        var tags = try flatTags()
        let names = tags.map { $0.name.lowercased() }
        let parents = tags.filter { tag in
            let prefix = tag.name.lowercased() + "/"
            return names.contains { $0.hasPrefix(prefix) }
        }
        guard !parents.isEmpty else { return tags }
        let family = try familyCounts(for: parents)
        for index in tags.indices { if let count = family[tags[index].id] { tags[index].count = count } }
        return tags
    }

    private func flatTags() throws -> [Tag] {
        try db.query(
            """
            SELECT t.id, t.name, COALESCE(a.n, 0) - COALESCE(h.n, 0)
            FROM tags t
            LEFT JOIN (SELECT tag_id, COUNT(*) AS n FROM sound_tags GROUP BY tag_id) a ON a.tag_id = t.id
            LEFT JOIN (   -- hidden sounds are few: subtract them instead of joining every link to its sound
                SELECT st.tag_id, COUNT(*) AS n FROM sounds s JOIN sound_tags st ON st.sound_id = s.id
                WHERE s.hidden = 1 GROUP BY st.tag_id
            ) h ON h.tag_id = t.id
            ORDER BY t.name COLLATE NOCASE
            """
        ) { Tag(id: $0.int(0), name: $0.text(1), count: Int($0.int(2))) }
    }

    /// Tags of every sound, keyed by sound id.
    func tagsBySound() throws -> [Int64: [Tag]] {
        let rows = try db.query(
            """
            SELECT st.sound_id, t.id, t.name
            FROM sound_tags st JOIN tags t ON t.id = st.tag_id
            ORDER BY t.name COLLATE NOCASE
            """
        ) { (soundID: $0.int(0), tag: Tag(id: $0.int(1), name: $0.text(2))) }
        return Dictionary(grouping: rows, by: \.soundID).mapValues { $0.map(\.tag) }
    }

    /// Tags the sound. "Ambience/Rain" creates "Ambience" too, so the tree has its parent.
    func addTag(named name: String, to soundID: Int64) throws {
        let name = TagPath.normalized(name)
        guard !name.isEmpty else { return }
        try db.transaction {
            try insertTagWithParents(name)
            try db.run(
                """
                INSERT OR IGNORE INTO sound_tags(sound_id, tag_id)
                SELECT ?, id FROM tags WHERE name = ?
                """,
                [.int(soundID), .text(name)])
        }
    }

    /// Removes the tag from the sound, and deletes the tag itself once nothing uses it.
    func removeTag(_ tagID: Int64, from soundID: Int64) throws {
        try db.transaction {
            try db.run(
                "DELETE FROM sound_tags WHERE sound_id = ? AND tag_id = ?",
                [.int(soundID), .int(tagID)])
            try db.run(
                """
                DELETE FROM tags WHERE id = ?
                AND NOT EXISTS (SELECT 1 FROM sound_tags WHERE tag_id = ?) AND \(Self.hasNoChildTags)
                """,
                [.int(tagID), .int(tagID)])
        }
    }

    /// Renames a tag; the tags inside it move along ("Amb" -> "Ambience" turns "Amb/Rain" into
    /// "Ambience/Rain"). A name another tag already has (case-insensitive) merges the two.
    func renameTag(_ tagID: Int64, to name: String) throws {
        let name = TagPath.normalized(name)
        guard !name.isEmpty else { return }
        try db.transaction {
            guard let oldName = try db.query("SELECT name FROM tags WHERE id = ?", [.int(tagID)], map: { $0.text(0) }).first,
                  oldName != name else { return }
            let family = try db.query("SELECT id, name FROM tags") { (id: $0.int(0), name: $0.text(1)) }
                .filter { TagPath.isWithin($0.name, oldName) }
                .sorted { $0.name.count < $1.name.count }
            for member in family {
                let renamed = name + member.name.dropFirst(oldName.count)
                try moveTag(member.id, to: renamed)
            }
            for ancestor in TagPath.ancestors(of: name) {
                try db.run("INSERT OR IGNORE INTO tags(name) VALUES(?)", [.text(ancestor)])
            }
        }
    }

    /// Gives a tag a new name, merging it into the tag that already has that name.
    private func moveTag(_ tagID: Int64, to name: String) throws {
        let existing = try db.query(
            "SELECT id FROM tags WHERE name = ? AND id != ?", [.text(name), .int(tagID)]
        ) { $0.int(0) }.first
        if let target = existing {
            try db.run(
                "INSERT OR IGNORE INTO sound_tags(sound_id, tag_id) SELECT sound_id, ? FROM sound_tags WHERE tag_id = ?",
                [.int(target), .int(tagID)])
            try db.run("DELETE FROM tags WHERE id = ?", [.int(tagID)])
        } else {
            try db.run("UPDATE tags SET name = ? WHERE id = ?", [.text(name), .int(tagID)])
        }
    }

    /// Deletes a tag, and the tags inside it, from every sound (sound_tags rows go with them, ON DELETE CASCADE).
    func deleteTag(_ tagID: Int64) throws {
        try db.transaction {
            guard let name = try db.query("SELECT name FROM tags WHERE id = ?", [.int(tagID)], map: { $0.text(0) }).first else { return }
            let family = try db.query("SELECT id, name FROM tags") { (id: $0.int(0), name: $0.text(1)) }
                .filter { TagPath.isWithin($0.name, name) }
            for member in family { try db.run("DELETE FROM tags WHERE id = ?", [.int(member.id)]) }
        }
    }

    // MARK: - Categories

    /// Every category with how many sounds carry it.
    func categories() throws -> [SoundCategory] {
        try db.query(
            """
            SELECT c.id, c.code, c.label, COALESCE(n.count, 0)
            FROM categories c
            LEFT JOIN (
                SELECT sc.category_id, COUNT(*) AS count FROM sound_categories sc
                JOIN sounds s ON s.id = sc.sound_id WHERE s.hidden = 0 GROUP BY sc.category_id
            ) n ON n.category_id = c.id
            ORDER BY c.code COLLATE NOCASE
            """
        ) { SoundCategory(id: $0.int(0), code: $0.text(1), label: $0.text(2), count: Int($0.int(3))) }
    }

    /// Categories of every sound, keyed by sound id.
    func categoriesBySound() throws -> [Int64: [SoundCategory]] {
        let rows = try db.query(
            """
            SELECT sc.sound_id, c.id, c.code, c.label
            FROM sound_categories sc JOIN categories c ON c.id = sc.category_id
            ORDER BY c.code COLLATE NOCASE
            """
        ) { (soundID: $0.int(0), category: SoundCategory(id: $0.int(1), code: $0.text(2), label: $0.text(3))) }
        return Dictionary(grouping: rows, by: \.soundID).mapValues { $0.map(\.category) }
    }

    /// Adds a category, or updates the label if the code already exists.
    func addCategory(code: String, label: String) throws {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !label.isEmpty else { return }
        try db.run(
            "INSERT INTO categories(code, label) VALUES(?, ?)"
                + " ON CONFLICT(code) DO UPDATE SET label = excluded.label",
            [.text(code), .text(label)])
    }

    /// Removes the category from every sound (sound_categories rows cascade).
    func deleteCategory(_ id: Int64) throws {
        try db.run("DELETE FROM categories WHERE id = ?", [.int(id)])
    }

    func assignCategory(_ categoryID: Int64, to soundID: Int64) throws {
        try db.run(
            "INSERT OR IGNORE INTO sound_categories(sound_id, category_id) VALUES(?, ?)",
            [.int(soundID), .int(categoryID)])
    }

    func unassignCategory(_ categoryID: Int64, from soundID: Int64) throws {
        try db.run(
            "DELETE FROM sound_categories WHERE sound_id = ? AND category_id = ?",
            [.int(soundID), .int(categoryID)])
    }

    // MARK: - Filter presets

    func presets() throws -> [FilterPreset] {
        let decoder = JSONDecoder()
        return try db.query("SELECT id, name, filters FROM filter_presets ORDER BY name COLLATE NOCASE") { row in
            let state = (try? decoder.decode(FilterState.self, from: Data(row.text(2).utf8))) ?? FilterState()
            return FilterPreset(id: row.int(0), name: row.text(1), state: state)
        }
    }

    /// Saves under `name`, replacing a preset with the same name (case-insensitive).
    func savePreset(name: String, state: FilterState) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: try encoder.encode(state), as: UTF8.self)
        try db.run(
            """
            INSERT INTO filter_presets(name, filters, created_at) VALUES(?, ?, ?)
            ON CONFLICT(name) DO UPDATE SET filters = excluded.filters
            """,
            [.text(name), .text(json), .double(Date().timeIntervalSince1970)])
    }

    func deletePreset(_ id: Int64) throws {
        try db.run("DELETE FROM filter_presets WHERE id = ?", [.int(id)])
    }

    // MARK: - Hidden clips

    /// "Remove": hides clips from the library without touching the files. Rescans keep them hidden.
    func setHidden(_ hidden: Bool, soundIDs: [Int64]) throws {
        try db.transaction {
            for id in soundIDs {
                try db.run("UPDATE sounds SET hidden = ? WHERE id = ?", [.int(hidden ? 1 : 0), .int(id)])
            }
        }
    }

    // MARK: - Playlists

    /// Every list with how many visible sounds it shows (for a smart one: by hand or by its rules).
    func playlists() throws -> [PlaylistInfo] {
        let rows = try db.query(
            """
            SELECT p.id, p.name, COUNT(s.id), p.smart, p.rules
            FROM playlists p
            LEFT JOIN playlist_sounds ps ON ps.playlist_id = p.id
            LEFT JOIN sounds s ON s.id = ps.sound_id AND s.hidden = 0
            GROUP BY p.id ORDER BY p.name COLLATE NOCASE
            """
        ) {
            PlaylistInfo(id: $0.int(0), name: $0.text(1), count: Int($0.int(2)), smart: $0.int(3) != 0,
                         rules: CollectionRules(json: $0.text(4)))
        }
        return try rows.map { list in
            guard list.smart, let compiled = Self.condition(for: list.rules) else { return list }
            var counted = list
            counted.count = try db.query(
                """
                SELECT COUNT(*) FROM sounds s LEFT JOIN sound_analysis a ON a.sound_id = s.id
                WHERE s.hidden = 0 AND (EXISTS (SELECT 1 FROM playlist_sounds ps WHERE ps.sound_id = s.id AND ps.playlist_id = ?)
                                        OR \(compiled.sql))
                """,
                [.int(list.id)] + compiled.params
            ) { Int($0.int(0)) }.first ?? 0
            return counted
        }
    }

    /// Switches a list's rules on or off and changes them. The sounds put in by hand stay either way.
    func setPlaylistRules(_ id: Int64, smart: Bool, rules: CollectionRules) throws {
        try db.run("UPDATE playlists SET smart = ?, rules = ? WHERE id = ?", [.int(smart ? 1 : 0), .text(rules.json), .int(id)])
    }

    /// Creates the playlist, or returns the existing one with that name (case-insensitive).
    @discardableResult
    func createPlaylist(named name: String) throws -> Int64? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        try db.run(
            "INSERT OR IGNORE INTO playlists(name, created_at) VALUES(?, ?)",
            [.text(name), .double(Date().timeIntervalSince1970)])
        return try db.query("SELECT id FROM playlists WHERE name = ?", [.text(name)]) { $0.int(0) }.first
    }

    func renamePlaylist(_ id: Int64, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let clash = try db.query(
            "SELECT id FROM playlists WHERE name = ? AND id != ?", [.text(name), .int(id)]
        ) { $0.int(0) }
        guard clash.isEmpty else {
            throw DatabaseError.sql("A playlist named “\(name)” already exists.")
        }
        try db.run("UPDATE playlists SET name = ? WHERE id = ?", [.text(name), .int(id)])
    }

    func deletePlaylist(_ id: Int64) throws {
        try db.run("DELETE FROM playlists WHERE id = ?", [.int(id)])
    }

    /// Appends sounds to the end of the playlist; sounds already in it are left where they are.
    func addToPlaylist(_ playlistID: Int64, soundIDs: [Int64]) throws {
        let now = Date().timeIntervalSince1970
        try db.transaction {
            for soundID in soundIDs {
                try db.run(
                    """
                    INSERT OR IGNORE INTO playlist_sounds(playlist_id, sound_id, position, added_at)
                    SELECT ?, ?, COALESCE(MAX(position), 0) + 1, ?
                    FROM playlist_sounds WHERE playlist_id = ?
                    """,
                    [.int(playlistID), .int(soundID), .double(now), .int(playlistID)])
            }
        }
    }

    func removeFromPlaylist(_ playlistID: Int64, soundIDs: [Int64]) throws {
        try db.transaction {
            for soundID in soundIDs {
                try db.run(
                    "DELETE FROM playlist_sounds WHERE playlist_id = ? AND sound_id = ?",
                    [.int(playlistID), .int(soundID)])
            }
        }
    }

    // MARK: - Audio features (Find Similar)

    nonisolated struct PendingAnalysis: Sendable {
        let id: Int64
        let path: String
        let modified: Double
        var fingerprint = ""

        var previewKey: String { PreviewCache.key(fingerprint: fingerprint, path: path, modified: modified) }
    }

    /// Sounds with no vector yet, or one computed from an older file or an older extractor.
    /// Missing files are left out: there is nothing to read, and no failure is recorded for them.
    func pendingAnalysis() throws -> [PendingAnalysis] {
        try db.query(
            """
            SELECT s.id, s.path, s.file_mtime, s.fingerprint
            FROM sounds s
            LEFT JOIN sound_features f ON f.sound_id = s.id
            LEFT JOIN sound_analysis a ON a.sound_id = s.id
            WHERE s.missing = 0
              AND (f.sound_id IS NULL OR f.version != ? OR f.file_mtime != s.file_mtime
                   OR a.sound_id IS NULL OR a.version != ? OR a.file_mtime != s.file_mtime)
            ORDER BY s.id
            """,
            [.int(Int64(AudioFeatures.version)), .int(Int64(LoudnessAnalyzer.version))]
        ) { PendingAnalysis(id: $0.int(0), path: $0.text(1), modified: $0.double(2), fingerprint: $0.text(3)) }
    }

    /// Vectors of every analysed sound (hidden ones included; filters decide what is shown).
    func allFeatures() throws -> [(id: Int64, vector: [Float])] {
        try db.query("SELECT sound_id, vector FROM sound_features") {
            (id: $0.int(0), vector: SimilarityIndex.vector(from: $0.data(1)))
        }.filter { $0.vector.count == AudioFeatures.dimension }
    }

    func features(for soundID: Int64) throws -> [Float]? {
        let vector = try db.query(
            "SELECT vector FROM sound_features WHERE sound_id = ?", [.int(soundID)]
        ) { SimilarityIndex.vector(from: $0.data(0)) }.first
        guard let vector, vector.count == AudioFeatures.dimension else { return nil }
        return vector
    }

    // MARK: - Descriptive metadata

    /// What a Get Info edit changes, for one sound or several at once: nil keeps each sound's own value, so sounds
    /// edited together keep what differs between them. `year` set to nil clears it.
    nonisolated struct InfoChange: Equatable, Sendable {
        var title: String?
        var artist: String?
        var album: String?
        var genre: String?
        var year: Int??
        var description: String?
        var designer: String?
        var keywords: String?
        /// A file name in the Covers folder; '' takes the kept cover away.
        var cover: String?

        var isEmpty: Bool { self == InfoChange() }
    }

    /// Saves a Get Info edit. The sounds keep these values across rescans (until Revert to File Metadata).
    func updateInfo(_ change: InfoChange, for soundIDs: [Int64]) throws {
        guard !change.isEmpty, !soundIDs.isEmpty else { return }
        var columns: [String] = [], values: [SQLValue] = []
        func set(_ column: String, _ value: String?) {
            guard let value else { return }
            columns.append("\(column) = ?")
            values.append(.text(value.trimmingCharacters(in: .whitespacesAndNewlines)))
        }
        set("title", change.title)
        set("artist", change.artist)
        set("album", change.album)
        set("genre", change.genre)
        set("description", change.description)
        set("designer", change.designer)
        set("keywords", change.keywords)
        if let year = change.year {
            columns.append("year = ?")
            values.append(year.map { SQLValue.int(Int64($0)) } ?? .null)
        }
        try db.transaction {
            for id in soundIDs where !columns.isEmpty {
                try db.run("UPDATE sounds SET \(columns.joined(separator: ", ")), metadata_edited = 1 WHERE id = ?", values + [.int(id)])
            }
            // a rescan never touches the cover: changing it alone does not mark the details as edited
            if let cover = change.cover { try setCover(cover, for: soundIDs) }
        }
    }

    /// Saves user-edited metadata. The sound keeps these values across rescans.
    func updateMetadata(_ metadata: EmbeddedMetadata, for soundID: Int64) throws {
        try db.transaction {
            try db.run(
                """
                UPDATE sounds SET title = ?, description = ?, designer = ?, keywords = ?, metadata_edited = 1
                WHERE id = ?
                """,
                [.text(metadata.title), .text(metadata.description), .text(metadata.designer),
                 .text(metadata.keywords), .int(soundID)])
            try saveRecordingInfo(metadata.info, for: soundID, includingLicence: true)
        }
    }

    /// Goes back to what the file itself says (read by the caller) and lets rescans update it again.
    /// The licence is the user's own note, not something the file says, so it stays.
    func revertMetadata(_ metadata: EmbeddedMetadata, for soundID: Int64) throws {
        try db.transaction {
            try db.run(
                """
                UPDATE sounds SET title = ?, description = ?, designer = ?, keywords = ?,
                    artist = ?, album = ?, genre = ?, year = ?, metadata_edited = 0
                WHERE id = ?
                """,
                [.text(metadata.title), .text(metadata.description), .text(metadata.designer),
                 .text(metadata.keywords), .text(metadata.artist), .text(metadata.album), .text(metadata.genre),
                 metadata.year.map { SQLValue.int(Int64($0)) } ?? .null, .int(soundID)])
            try saveRecordingInfo(metadata.info, for: soundID, includingLicence: false)
        }
    }

    // MARK: - Text embeddings (natural-language search)

    /// The words describing every sound, ready to embed.
    func embeddingSources() throws -> [(id: Int64, text: String)] {
        try db.query(
            """
            SELECT s.id, s.file_name, s.folders, s.library, s.title, s.description, s.keywords,
                   (SELECT group_concat(t.name, ' ') FROM sound_tags st
                        JOIN tags t ON t.id = st.tag_id WHERE st.sound_id = s.id),
                   (SELECT group_concat(c.label, ' ') FROM sound_categories sc
                        JOIN categories c ON c.id = sc.category_id WHERE sc.sound_id = s.id)
            FROM sounds s
            """
        ) { row in
            let text = TextEmbedder.documentText(
                fileName: row.text(1), folders: row.text(2), library: row.text(3), title: row.text(4),
                description: row.text(5), keywords: row.text(6),
                tags: row.isNull(7) ? [] : [row.text(7)], categories: row.isNull(8) ? [] : [row.text(8)])
            return (id: row.int(0), text: text)
        }
    }

    /// Sounds whose stored embedding is missing or was made from different text or an older model.
    func pendingEmbeddings() throws -> [(id: Int64, text: String)] {
        let stored = try db.query(
            "SELECT sound_id, text_hash FROM sound_text_embeddings WHERE version = ?",
            [.int(Int64(TextEmbedder.version))]
        ) { (id: $0.int(0), hash: $0.text(1)) }
        let hashes = Dictionary(stored.map { ($0.id, $0.hash) }, uniquingKeysWith: { first, _ in first })
        return try embeddingSources().filter { hashes[$0.id] != TextEmbedder.hash($0.text) }
    }

    func saveEmbeddings(_ results: [TextEmbedder.Result]) throws {
        try db.transaction {
            for result in results {
                try db.run(
                    """
                    INSERT OR REPLACE INTO sound_text_embeddings(sound_id, version, text_hash, english, italian)
                    VALUES(?, ?, ?, ?, ?)
                    """,
                    [.int(result.id), .int(Int64(TextEmbedder.version)), .text(result.hash),
                     .blob(SimilarityIndex.data(from: result.english)),
                     .blob(SimilarityIndex.data(from: result.italian))])
            }
        }
    }

    func embeddings(language: TextEmbedder.Language) throws -> [(id: Int64, vector: [Float])] {
        let column = language == .italian ? "italian" : "english"
        return try db.query("SELECT sound_id, \(column) FROM sound_text_embeddings") {
            (id: $0.int(0), vector: SimilarityIndex.vector(from: $0.data(1)))
        }.filter { !$0.vector.isEmpty }
    }
}
