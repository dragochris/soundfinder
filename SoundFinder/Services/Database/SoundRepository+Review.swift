import Foundation

// Review: the pending proposals in blocks by folder or name prefix, the "to review" types left by the v13
// migration as proposals, applying a decision to similar sounds, and the rules learnt from decisions.
nonisolated extension SoundRepository {
    /// Sounds whose type is marked to review (the old Effects) become proposals to keep that type, so Review shows
    /// them; a proposal decided before is asked again, since the type is to be looked at once more.
    func prepareReview() throws {
        let now = Date().timeIntervalSince1970
        try db.transaction {
            try db.run(
                """
                UPDATE suggestions SET status = 0, confidence = 0.5, source = 'earlier type'
                WHERE field = 'kind' AND status != 0
                  AND sound_id IN (SELECT id FROM sounds WHERE kind_review = 1 AND hidden = 0)
                  AND value = (SELECT kind FROM sounds WHERE id = suggestions.sound_id)
                """)
            try db.run(
                """
                INSERT OR IGNORE INTO suggestions(sound_id, field, value, confidence, source, source_version, created_at)
                SELECT id, 'kind', kind, 0.5, 'earlier type', 1, ? FROM sounds
                WHERE kind_review = 1 AND hidden = 0 AND kind != ''
                """,
                [.double(now)])
        }
    }

    /// Pending proposals under `threshold`, in blocks: the same proposal for the same name prefix (when the file
    /// name has one) or else the same folder. Most sounds first.
    func reviewBlocks(below threshold: Double) throws -> [ReviewBlock] {
        struct Row { let id: Int64; let soundID: Int64; let field: SuggestionField; let value: String; let confidence: Double
                     let source: String; let rootID: Int64; let folders: String; let fileName: String }
        let rows = try db.query(
            """
            SELECT g.id, g.sound_id, g.field, g.value, g.confidence, g.source, s.root_id, s.folders, s.file_name
            FROM suggestions g JOIN sounds s ON s.id = g.sound_id
            WHERE g.status = 0 AND g.confidence < ? AND s.hidden = 0
            """,
            [.double(threshold)]
        ) {
            Row(id: $0.int(0), soundID: $0.int(1), field: SuggestionField(rawValue: $0.text(2)) ?? .tag, value: $0.text(3),
                confidence: $0.double(4), source: $0.text(5), rootID: $0.int(6), folders: $0.text(7), fileName: $0.text(8))
        }
        var groups: [String: (scope: ReviewBlock.Scope, rows: [Row])] = [:]
        for row in rows {
            let scope: ReviewBlock.Scope = SuggestionEngine.prefixCode(inFileName: row.fileName).map { .prefix($0) }
                ?? .folder(rootID: row.rootID, path: row.folders)
            let key = "\(row.field.rawValue)|\(row.value)|\(scope.rule.scope)|\(scope.rule.key)"
            groups[key, default: (scope, [])].rows.append(row)
        }
        return groups.values.map { group in
            ReviewBlock(
                field: group.rows[0].field, value: group.rows[0].value, scope: group.scope,
                suggestionIDs: group.rows.map(\.id), soundIDs: group.rows.map(\.soundID),
                averageConfidence: group.rows.map(\.confidence).reduce(0, +) / Double(group.rows.count),
                sources: Array(Set(group.rows.map(\.source))).sorted())
        }
        .sorted { ($0.count, $1.id) > ($1.count, $0.id) }
    }

    /// Pending proposals at or above `threshold` (the ones sure enough to confirm in one go).
    func confidentSuggestionIDs(atLeast threshold: Double) throws -> [Int64] {
        try db.query(
            """
            SELECT g.id FROM suggestions g JOIN sounds s ON s.id = g.sound_id
            WHERE g.status = 0 AND g.confidence >= ? AND s.hidden = 0
            """,
            [.double(threshold)]
        ) { $0.int(0) }
    }

    /// The sounds of a block's folder (subfolders included) or prefix, hidden ones left out.
    func soundIDs(in scope: ReviewBlock.Scope) throws -> [Int64] {
        switch scope {
        case .folder(let rootID, let path):
            if path.isEmpty {
                return try db.query("SELECT id FROM sounds WHERE root_id = ? AND hidden = 0", [.int(rootID)]) { $0.int(0) }
            }
            return try db.query(
                "SELECT id FROM sounds WHERE root_id = ? AND hidden = 0 AND (folders = ? OR folders LIKE ? ESCAPE '\\')",
                [.int(rootID), .text(path), .text(Self.escapeLikePattern(path) + "/%")]
            ) { $0.int(0) }
        case .prefix(let code):
            return try db.query(
                "SELECT id FROM sounds WHERE hidden = 0 AND file_name LIKE ? ESCAPE '\\'",
                [.text(Self.escapeLikePattern(code) + "\\_%")]
            ) { $0.int(0) }
        }
    }

    /// Ids of the pending proposals of this field and value for these sounds.
    func pendingSuggestionIDs(field: SuggestionField, value: String, soundIDs: [Int64]) throws -> [Int64] {
        var ids: [Int64] = []
        for soundID in soundIDs {
            ids += try db.query(
                "SELECT id FROM suggestions WHERE status = 0 AND field = ? AND value = ? AND sound_id = ?",
                [.text(field.rawValue), .text(value), .int(soundID)]
            ) { $0.int(0) }
        }
        return ids
    }

    // MARK: - Rules

    func saveRule(_ field: SuggestionField, scope: ReviewBlock.Scope, value: String, accepted: Bool) throws {
        let rule = scope.rule
        try db.run(
            "INSERT OR REPLACE INTO review_rules(field, scope, key, value, accepted) VALUES(?, ?, ?, ?, ?)",
            [.text(field.rawValue), .text(rule.scope), .text(rule.key), .text(value), .int(accepted ? 1 : 0)])
    }

    func reviewRules() throws -> [ReviewRule] {
        try db.query("SELECT field, scope, key, value, accepted FROM review_rules") {
            ReviewRule(field: SuggestionField(rawValue: $0.text(0)) ?? .tag, scope: $0.text(1), key: $0.text(2),
                       value: $0.text(3), accepted: $0.int(4) != 0)
        }
    }
}
