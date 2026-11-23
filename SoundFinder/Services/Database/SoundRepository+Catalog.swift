import Foundation

// Per-folder settings, proposals waiting for a decision, and the operations log.

nonisolated extension SoundRepository {
    // MARK: - Folder settings

    func libraryRoots() throws -> [LibraryRoot] {
        try db.query("SELECT id, path, settings FROM library_roots ORDER BY path COLLATE NOCASE") {
            LibraryRoot(id: $0.int(0), path: $0.text(1), settings: FolderSettings(json: $0.text(2)))
        }
    }

    func setFolderSettings(_ settings: FolderSettings, for rootID: Int64) throws {
        try db.run("UPDATE library_roots SET settings = ? WHERE id = ?", [.text(settings.json), .int(rootID)])
    }

    /// Whether an automation runs for sounds of `rootID`: the folder's own choice, else the app's.
    func isEnabled(_ automation: Automation, rootID: Int64?) throws -> Bool {
        if let rootID,
           let json = try db.query("SELECT settings FROM library_roots WHERE id = ?", [.int(rootID)], map: { $0.text(0) }).first,
           let own = FolderSettings(json: json).overrides[automation] {
            return own
        }
        return Prefs.isEnabled(automation)
    }

    /// What the suggestion rules need for the sounds of a folder (only those added since `since`, when given).
    func suggestionItems(rootID: Int64, since: Date? = nil, folderPrefix: String? = nil) throws -> [SuggestionEngine.Item] {
        var sql = "SELECT id, file_name, folders, duration FROM sounds WHERE root_id = ? AND missing = 0"
        var params: [SQLValue] = [.int(rootID)]
        if let since {
            sql += " AND added_at >= ?"
            params.append(.double(since.timeIntervalSince1970))
        }
        if let folderPrefix, !folderPrefix.isEmpty {
            sql += " AND (folders = ? OR folders LIKE ? ESCAPE '\\')"
            params.append(.text(folderPrefix))
            params.append(.text(Self.escapeLikePattern(folderPrefix) + "/%"))
        }
        return try db.query(sql, params) {
            SuggestionEngine.Item(soundID: $0.int(0), fileName: $0.text(1), folders: $0.text(2), duration: $0.isNull(3) ? nil : $0.double(3))
        }
    }

    /// Ids of the sounds of a root inside `folder` ("" = loose files directly in the root).
    func soundIDs(rootID: Int64, folder: String, includeSubfolders: Bool = true) throws -> [Int64] {
        if folder.isEmpty && !includeSubfolders {
            return try db.query("SELECT id FROM sounds WHERE root_id = ? AND folders = ''", [.int(rootID)]) { $0.int(0) }
        }
        return try db.query(
            "SELECT id FROM sounds WHERE root_id = ? AND (folders = ? OR folders LIKE ? ESCAPE '\\')",
            [.int(rootID), .text(folder), .text(Self.escapeLikePattern(folder) + "/%")]
        ) { $0.int(0) }
    }

    nonisolated static func escapeLikePattern(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }

    // MARK: - Type

    /// Gives these sounds a type of their own. Nil takes it away: they follow their folder's type again, if any.
    func setKind(_ kind: SoundKind?, soundIDs: [Int64]) throws -> UndoAction {
        var previous: [Int64: String] = [:]
        try db.transaction {
            for id in soundIDs {
                previous[id] = try kindState(of: id)
                try writeKind(kind?.rawValue ?? "", soundID: id)
            }
            if kind == nil { try applyFolderKinds(rootIDs: rootIDs(of: soundIDs)) }
        }
        return .setKinds(previous)
    }

    // MARK: - Suggestions

    /// Stores proposals. A proposal is skipped when the sound already has that value, or when the same
    /// proposal was made before (pending, accepted or rejected): a "no" is not asked again.
    @discardableResult
    func addSuggestions(_ suggestions: [NewSuggestion]) throws -> Int {
        var added = 0
        let now = Date().timeIntervalSince1970
        try db.transaction {
            for item in suggestions {
                let alreadyThere: String
                switch item.field {
                case .kind:
                    // a type of the sound's own that is not marked to review is the user's: not proposed over
                    alreadyThere = """
                    (SELECT kind_review = 0 AND (kind = ?2 OR (kind != '' AND kind_inherited = 0)) FROM sounds WHERE id = ?1)
                    """
                case .tag:
                    alreadyThere = """
                    EXISTS (SELECT 1 FROM sound_tags st JOIN tags t ON t.id = st.tag_id
                            WHERE st.sound_id = ?1 AND t.name = ?2 COLLATE NOCASE)
                    """
                case .category:
                    alreadyThere = """
                    EXISTS (SELECT 1 FROM sound_categories sc JOIN categories c ON c.id = sc.category_id
                            WHERE sc.sound_id = ?1 AND c.code = ?2 COLLATE NOCASE)
                    """
                case .role:
                    // only for Music, and never over the user's decision
                    alreadyThere = "(SELECT kind != 'music' OR music_role != '' FROM sounds WHERE id = ?1)"
                case .instrument:
                    alreadyThere = "(SELECT kind != 'music' OR instrument != '' FROM sounds WHERE id = ?1)"
                // only what the track lacks
                case .genre:
                    alreadyThere = "(SELECT genre != '' FROM sounds WHERE id = ?1)"
                case .year:
                    alreadyThere = "(SELECT year IS NOT NULL FROM sounds WHERE id = ?1)"
                case .album:
                    alreadyThere = "(SELECT album != '' FROM sounds WHERE id = ?1)"
                case .cover:
                    alreadyThere = "(SELECT cover != '' FROM sounds WHERE id = ?1)"
                }
                try db.run(
                    """
                    INSERT OR IGNORE INTO suggestions(sound_id, field, value, confidence, source, source_version, created_at)
                    SELECT ?1, ?3, ?2, ?4, ?5, ?6, ?7 WHERE NOT (\(alreadyThere))
                    """,
                    [.int(item.soundID), .text(item.value), .text(item.field.rawValue),
                     .double(min(max(item.confidence, 0), 1)), .text(item.source), .int(Int64(item.sourceVersion)),
                     .double(now)])
                added += try db.query("SELECT changes()") { Int($0.int(0)) }.first ?? 0
            }
        }
        return added
    }

    // MARK: - Listening for music

    /// Sounds whose type is still open (none, from the folder, or marked to review) and that were not listened to
    /// since they last changed, in these scanned folders.
    func pendingMusic(rootIDs: Set<Int64>) throws -> [(id: Int64, path: String, modified: Double)] {
        guard !rootIDs.isEmpty else { return [] }
        let roots = rootIDs.map(String.init).joined(separator: ",")
        return try db.query(
            """
            SELECT s.id, s.path, s.file_mtime FROM sounds s
            LEFT JOIN sound_music m ON m.sound_id = s.id
            WHERE s.missing = 0 AND s.hidden = 0 AND s.root_id IN (\(roots))
              AND (s.kind = '' OR s.kind_review = 1 OR (s.kind_inherited = 1 AND s.kind != 'music'))
              AND (m.sound_id IS NULL OR m.version != ? OR m.file_mtime != s.file_mtime)
            ORDER BY s.id
            """,
            [.int(Int64(MusicDetector.version))]
        ) { (id: $0.int(0), path: $0.text(1), modified: $0.double(2)) }
    }

    /// Keeps the scores, and files a Music proposal for each sound that sounds like music.
    @discardableResult
    func saveMusic(_ results: [(id: Int64, modified: Double, score: Double?)]) throws -> Int {
        try db.transaction {
            for result in results {
                try db.run(
                    "INSERT OR REPLACE INTO sound_music(sound_id, version, file_mtime, score) VALUES(?, ?, ?, ?)",
                    [.int(result.id), .int(Int64(MusicDetector.version)), .double(result.modified),
                     result.score.map(SQLValue.double) ?? .null])
            }
        }
        let proposals = results.compactMap { result -> NewSuggestion? in
            guard let score = result.score, score >= MusicDetector.proposalThreshold else { return nil }
            return NewSuggestion(soundID: result.id, field: .kind, value: SoundKind.music.rawValue, confidence: score,
                                 source: "listening", sourceVersion: MusicDetector.version)
        }
        return try addSuggestions(proposals)
    }

    func pendingSuggestionCount() throws -> Int {
        try db.query("SELECT COUNT(*) FROM suggestions WHERE status = 0") { Int($0.int(0)) }.first ?? 0
    }

    /// Pending proposals grouped by field and value, most sounds first.
    func suggestionGroups(minimumConfidence: Double = 0) throws -> [SuggestionGroup] {
        try db.query(
            """
            SELECT field, value, COUNT(*), AVG(confidence), MIN(confidence), GROUP_CONCAT(DISTINCT source)
            FROM suggestions WHERE status = 0 AND confidence >= ?
            GROUP BY field, value ORDER BY COUNT(*) DESC, value COLLATE NOCASE
            """,
            [.double(minimumConfidence)]
        ) {
            SuggestionGroup(
                field: SuggestionField(rawValue: $0.text(0)) ?? .tag, value: $0.text(1), count: Int($0.int(2)),
                averageConfidence: $0.double(3), minimumConfidence: $0.double(4), sources: $0.text(5))
        }
    }

    /// The pending proposals of one sound.
    func pendingSuggestions(for soundID: Int64) throws -> [(id: Int64, field: SuggestionField, value: String, confidence: Double)] {
        try db.query(
            "SELECT id, field, value, confidence FROM suggestions WHERE sound_id = ? AND status = 0 ORDER BY confidence DESC",
            [.int(soundID)]
        ) { (id: $0.int(0), field: SuggestionField(rawValue: $0.text(1)) ?? .tag, value: $0.text(2), confidence: $0.double(3)) }
    }

    /// Ids of the pending proposals in a group (above a confidence).
    func pendingSuggestionIDs(field: SuggestionField, value: String, minimumConfidence: Double = 0) throws -> [Int64] {
        try db.query(
            "SELECT id FROM suggestions WHERE status = 0 AND field = ? AND value = ? AND confidence >= ?",
            [.text(field.rawValue), .text(value), .double(minimumConfidence)]
        ) { $0.int(0) }
    }

    func soundIDs(ofSuggestions ids: [Int64]) throws -> [Int64] {
        var result: [Int64] = []
        for id in ids {
            result += try db.query("SELECT sound_id FROM suggestions WHERE id = ?", [.int(id)]) { $0.int(0) }
        }
        return result
    }

    /// Accepts or rejects proposals. Accepting applies them (sets the type, adds the tag, assigns the
    /// category); accepting a type also sets aside the other types proposed for the same sounds. Track or sample
    /// is decided either way: rejecting one is choosing the other.
    /// Returns what undoes it all.
    func decide(suggestionIDs ids: [Int64], accept: Bool) throws -> UndoAction {
        var reopened: [Int64] = []
        var inverses: [UndoAction] = []
        try db.transaction {
            let rows = try ids.flatMap { id in
                try db.query(
                    "SELECT id, sound_id, field, value FROM suggestions WHERE id = ? AND status = 0", [.int(id)]
                ) { (id: $0.int(0), soundID: $0.int(1), field: SuggestionField(rawValue: $0.text(2)) ?? .tag, value: $0.text(3)) }
            }
            reopened = rows.map(\.id)
            let status = accept ? SuggestionStatus.accepted : .rejected
            for row in rows {
                try db.run("UPDATE suggestions SET status = ? WHERE id = ?", [.int(Int64(status.rawValue)), .int(row.id)])
            }
            // track or sample is one or the other: saying no to one is choosing the other
            let roles = rows.filter { $0.field == .role }
            if !roles.isEmpty {
                var previous: [Int64: String] = [:]
                for row in roles {
                    guard let role = MusicRole(rawValue: row.value) else { continue }
                    previous[row.soundID] = try roleState(of: row.soundID)
                    try writeRole((accept ? role : role.other).rawValue, soundID: row.soundID)
                }
                inverses.append(.setRoles(previous))
            }
            // an instrument accepted is decided; one said no to stops placing the sound
            let instruments = rows.filter { $0.field == .instrument }
            if !instruments.isEmpty {
                var previous: [Int64: String] = [:]
                for row in instruments {
                    previous[row.soundID] = try instrumentState(of: row.soundID)
                    if accept {
                        try db.run("UPDATE sounds SET instrument = ? WHERE id = ?", [.text(row.value), .int(row.soundID)])
                    } else {
                        try db.run("UPDATE sounds SET instrument_guess = '' WHERE id = ? AND instrument_guess = ?",
                                   [.int(row.soundID), .text(row.value)])
                    }
                }
                inverses.append(.setInstruments(previous))
            }
            guard accept else { return }
            // a track's details as they were before any of its fields changes, so undo puts them all back
            var trackBefore: [Int64: TrackInfoBefore] = [:]
            for row in rows where row.field.isTrackInfo && trackBefore[row.soundID] == nil {
                trackBefore[row.soundID] = try trackInfoBefore(of: row.soundID)
            }
            if !trackBefore.isEmpty { inverses.append(.setTrackInfo(trackBefore)) }

            let grouped = Dictionary(grouping: rows) { "\($0.field.rawValue)|\($0.value)" }
            for (_, group) in grouped {
                let field = group[0].field, value = group[0].value
                let soundIDs = group.map(\.soundID)
                switch field {
                case .kind:
                    var previous: [Int64: String] = [:]
                    for id in soundIDs {
                        previous[id] = try kindState(of: id)
                        try writeKind(value, soundID: id)
                        let others = try db.query(
                            "SELECT id FROM suggestions WHERE sound_id = ? AND field = 'kind' AND status = 0", [.int(id)]
                        ) { $0.int(0) }
                        for other in others {
                            try db.run("UPDATE suggestions SET status = 2 WHERE id = ?", [.int(other)])
                            reopened.append(other)
                        }
                    }
                    inverses.append(.setKinds(previous))
                case .tag:
                    try db.run("INSERT OR IGNORE INTO tags(name) VALUES(?)", [.text(value)])
                    var added: [Int64] = []
                    for id in soundIDs {
                        try db.run(
                            "INSERT OR IGNORE INTO sound_tags(sound_id, tag_id) SELECT ?, id FROM tags WHERE name = ? COLLATE NOCASE",
                            [.int(id), .text(value)])
                        if (try db.query("SELECT changes()") { $0.int(0) }.first ?? 0) > 0 { added.append(id) }
                    }
                    inverses.append(.removeTag(name: value, soundIDs: added))
                case .category:
                    try db.run(
                        "INSERT OR IGNORE INTO categories(code, label) VALUES(?, ?)",
                        [.text(value), .text(UCSCategories.label(for: value) ?? value)])
                    var added: [Int64] = []
                    for id in soundIDs {
                        try db.run(
                            """
                            INSERT OR IGNORE INTO sound_categories(sound_id, category_id)
                            SELECT ?, id FROM categories WHERE code = ? COLLATE NOCASE
                            """,
                            [.int(id), .text(value)])
                        if (try db.query("SELECT changes()") { $0.int(0) }.first ?? 0) > 0 { added.append(id) }
                    }
                    inverses.append(.unassignCategory(code: value, soundIDs: added))
                case .role, .instrument:
                    break   // done above
                case .genre, .year, .album, .cover:
                    for id in soundIDs { try writeTrackInfo(field, value, soundID: id) }   // what it was is kept above
                }
            }
        }
        return .reopenSuggestions(ids: reopened, then: inverses)
    }

    // MARK: - Undo

    /// Carries out an `UndoAction` (which may itself be the reverse of a reverse).
    func apply(_ action: UndoAction) throws {
        try db.transaction { try applyWithoutTransaction(action) }
    }

    private func applyWithoutTransaction(_ action: UndoAction) throws {
        switch action {
        case .removeTag(let name, let soundIDs):
            for id in soundIDs {
                try db.run(
                    "DELETE FROM sound_tags WHERE sound_id = ? AND tag_id IN (SELECT id FROM tags WHERE name = ? COLLATE NOCASE)",
                    [.int(id), .text(name)])
            }
            try db.run(
                "DELETE FROM tags WHERE name = ? COLLATE NOCASE AND NOT EXISTS (SELECT 1 FROM sound_tags st WHERE st.tag_id = tags.id) AND \(Self.hasNoChildTags)",
                [.text(name)])
        case .addTag(let name, let soundIDs):
            try insertTagWithParents(name)
            for id in soundIDs {
                try db.run(
                    "INSERT OR IGNORE INTO sound_tags(sound_id, tag_id) SELECT ?, id FROM tags WHERE name = ? COLLATE NOCASE",
                    [.int(id), .text(name)])
            }
        case .setKinds(let kinds):
            for (id, kind) in kinds { try writeKind(kind, soundID: id) }
            try applyFolderKinds(rootIDs: rootIDs(of: Array(kinds.keys)))
        case .setRoles(let roles):
            for (id, role) in roles { try writeRole(role, soundID: id) }
        case .setInstruments(let states):
            for (id, state) in states { try writeInstrumentState(state, soundID: id) }
        case .unassignCategory(let code, let soundIDs):
            for id in soundIDs {
                try db.run(
                    "DELETE FROM sound_categories WHERE sound_id = ? AND category_id IN (SELECT id FROM categories WHERE code = ? COLLATE NOCASE)",
                    [.int(id), .text(code)])
            }
        case .assignCategory(let code, let soundIDs):
            for id in soundIDs {
                try db.run(
                    "INSERT OR IGNORE INTO sound_categories(sound_id, category_id) SELECT ?, id FROM categories WHERE code = ? COLLATE NOCASE",
                    [.int(id), .text(code)])
            }
        case .setStarred(let states):
            for (id, starred) in states {
                try db.run("UPDATE sounds SET starred = ? WHERE id = ?", [.int(starred ? 1 : 0), .int(id)])
            }
        case .setHidden(let states):
            for (id, hidden) in states {
                try db.run("UPDATE sounds SET hidden = ? WHERE id = ?", [.int(hidden ? 1 : 0), .int(id)])
            }
        case .reopenSuggestions(let ids, let then):
            for inverse in then { try applyWithoutTransaction(inverse) }
            for id in ids { try db.run("UPDATE suggestions SET status = 0 WHERE id = ?", [.int(id)]) }
        case .setRatings(let ratings):
            for (id, rating) in ratings { try db.run("UPDATE sounds SET rating = ? WHERE id = ?", [.int(Int64(rating)), .int(id)]) }
        case .setLabels(let labels):
            for (id, label) in labels { try db.run("UPDATE sounds SET label = ? WHERE id = ?", [.int(Int64(label)), .int(id)]) }
        case .group(let actions):
            for inverse in actions.reversed() { try applyWithoutTransaction(inverse) }
        case .setFolderKind(let rootID, let path, let kind):
            try setFolderKind(SoundKind(stored: kind), rootID: rootID, path: path)
        case .setTitles(let titles):
            for (id, before) in titles {
                try db.run("UPDATE sounds SET title = ?, metadata_edited = ? WHERE id = ?",
                           [.text(before.title), .int(before.edited ? 1 : 0), .int(id)])
            }
        case .renameFiles(let paths):
            for (id, path) in paths { try moveFile(of: id, to: path) }
        case .setTempoAndKey(let soundID, let bpm, let key):
            _ = try setTempoAndKey(bpm: bpm, key: key, for: soundID)
        case .setEdit(let soundID, let recipe):
            _ = try setEdit(EditRecipe(json: recipe), for: soundID, keepInHistory: false)
        case .setTrackInfo(let states):
            for (id, before) in states {
                try db.run(
                    "UPDATE sounds SET album = ?, genre = ?, year = ?, cover = ?, metadata_edited = ? WHERE id = ?",
                    [.text(before.album), .text(before.genre), before.year.map { .int(Int64($0)) } ?? .null,
                     .text(before.cover), .int(before.edited ? 1 : 0), .int(id)])
            }
        }
    }

    // MARK: - Operations log

    /// Records an operation (nothing is recorded when the user turned history off, errors included).
    @discardableResult
    func log(_ kind: String, _ summary: String, isError: Bool = false, undo: UndoAction? = nil) throws -> Int64? {
        guard Prefs.keepsHistory else { return nil }
        let json = try undo.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        try db.run(
            "INSERT INTO operations(date, kind, summary, is_error, undo) VALUES(?, ?, ?, ?, ?)",
            [.double(Date().timeIntervalSince1970), .text(kind), .text(summary), .int(isError ? 1 : 0),
             json.map(SQLValue.text) ?? .null])
        return try db.query("SELECT last_insert_rowid()") { $0.int(0) }.first
    }

    func operations(limit: Int = 500, errorsOnly: Bool = false) throws -> [OperationEntry] {
        try db.query(
            """
            SELECT id, date, kind, summary, is_error, undo IS NOT NULL, undone FROM operations
            \(errorsOnly ? "WHERE is_error = 1" : "") ORDER BY id DESC LIMIT ?
            """,
            [.int(Int64(limit))]
        ) {
            OperationEntry(
                id: $0.int(0), date: Date(timeIntervalSince1970: $0.double(1)), kind: $0.text(2), summary: $0.text(3),
                isError: $0.int(4) != 0, canUndo: $0.int(5) != 0 && $0.int(6) == 0, isUndone: $0.int(6) != 0)
        }
    }

    /// Reverses a logged operation. False when it cannot be undone (or already was).
    @discardableResult
    func undoOperation(_ id: Int64) throws -> Bool {
        guard let json = try db.query(
            "SELECT undo FROM operations WHERE id = ? AND undo IS NOT NULL AND undone = 0", [.int(id)],
            map: { $0.text(0) }).first,
              let action = try? JSONDecoder().decode(UndoAction.self, from: Data(json.utf8)) else { return false }
        try apply(action)
        try db.run("UPDATE operations SET undone = 1 WHERE id = ?", [.int(id)])
        return true
    }

    func lastUndoableOperation() throws -> OperationEntry? {
        try operations(limit: 200).first { $0.canUndo }
    }

    func clearLog() throws {
        try db.run("DELETE FROM operations")
    }

    /// The log as plain text, oldest first, for saving to a file.
    func logText() throws -> String {
        let formatter = ISO8601DateFormatter()
        return try operations(limit: 1_000_000).reversed().map {
            "\(formatter.string(from: $0.date))\t\($0.isError ? "ERROR" : $0.kind)\t\($0.summary)\($0.isUndone ? "\t(undone)" : "")"
        }.joined(separator: "\n")
    }
}
