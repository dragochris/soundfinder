import Foundation

// Analysis results, ratings and labels, recording info, the tag tree, smart collections and their rules.
nonisolated extension SoundRepository {
    // MARK: - Analysis

    /// Stores what the background analysis found. A file that could not be read gets an empty vector
    /// and a failed analysis row, so it is not retried until it changes.
    func saveAnalysis(_ results: [SoundAnalyzer.Result]) throws {
        try db.transaction {
            for result in results {
                let item = result.item
                try db.run(
                    "INSERT OR REPLACE INTO sound_features(sound_id, version, file_mtime, vector) VALUES(?, ?, ?, ?)",
                    [.int(item.id), .int(Int64(AudioFeatures.version)), .double(item.modified),
                     .blob(SimilarityIndex.data(from: result.vector ?? []))])
                let levels = result.levels
                func value(_ number: Double?) -> SQLValue { number.map(SQLValue.double) ?? .null }
                try db.run(
                    """
                    INSERT OR REPLACE INTO sound_analysis(sound_id, version, file_mtime, failed, loudness, loudness_range,
                        sample_peak, true_peak, rms, centroid, layout)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [.int(item.id), .int(Int64(LoudnessAnalyzer.version)), .double(item.modified),
                     .int(levels == nil ? 1 : 0), value(levels?.loudness), value(levels?.loudnessRange),
                     value(levels?.samplePeak), value(levels?.truePeak), value(levels?.rms), value(levels?.centroid),
                     .text(levels?.layout ?? "")])
            }
        }
    }

    func levels(for soundID: Int64) throws -> SoundLevels? {
        try db.query(
            """
            SELECT loudness, loudness_range, sample_peak, true_peak, rms, centroid, layout
            FROM sound_analysis WHERE sound_id = ? AND failed = 0
            """,
            [.int(soundID)]
        ) {
            func number(_ index: Int32) -> Double? { $0.isNull(index) ? nil : $0.double(index) }
            return SoundLevels(
                loudness: number(0), loudnessRange: number(1), samplePeak: number(2), truePeak: number(3),
                rms: number(4), centroid: number(5), layout: $0.text(6))
        }.first
    }

    // MARK: - Rating and colour label

    /// Sets the rating (0...5) of these sounds; returns what puts the old ratings back.
    @discardableResult
    func setRating(_ rating: Int, for soundIDs: [Int64]) throws -> UndoAction {
        try setColumn("rating", to: Int64(min(max(rating, 0), 5)), for: soundIDs) { .setRatings($0) }
    }

    @discardableResult
    func setLabel(_ label: ColorLabel?, for soundIDs: [Int64]) throws -> UndoAction {
        try setColumn("label", to: Int64(label?.rawValue ?? 0), for: soundIDs) { .setLabels($0) }
    }

    private func setColumn(
        _ column: String, to value: Int64, for soundIDs: [Int64], undo: ([Int64: Int]) -> UndoAction
    ) throws -> UndoAction {
        var before: [Int64: Int] = [:]
        try db.transaction {
            for id in soundIDs {
                let old = try db.query("SELECT \(column) FROM sounds WHERE id = ?", [.int(id)]) { Int($0.int(0)) }.first
                guard let old else { continue }
                before[id] = old
                try db.run("UPDATE sounds SET \(column) = ? WHERE id = ?", [.int(value), .int(id)])
            }
        }
        return undo(before)
    }

    // MARK: - Recording info

    /// What the file says about where and how it was recorded; kept away from sounds the user edited.
    func updateRecordingInfoFromFile(_ info: RecordingInfo, path: String) throws {
        try db.run(
            """
            UPDATE sounds SET source = ?, microphone = ?, location = ?, latitude = ?, longitude = ?,
                recorded_at = ?, gear = ?
            WHERE path = ? AND metadata_edited = 0
            """,
            Self.recordingValues(info) + [.text(path)])
    }

    func saveRecordingInfo(_ info: RecordingInfo, for soundID: Int64, includingLicence: Bool) throws {
        try db.run(
            """
            UPDATE sounds SET source = ?, microphone = ?, location = ?, latitude = ?, longitude = ?,
                recorded_at = ?, gear = ? WHERE id = ?
            """,
            Self.recordingValues(info) + [.int(soundID)])
        if includingLicence {
            try db.run(
                "UPDATE sounds SET licence = ?, licence_expires = ? WHERE id = ?",
                [.text(info.licence), info.licenceExpires.map { .double($0.timeIntervalSince1970) } ?? .null, .int(soundID)])
        }
    }

    private nonisolated static func recordingValues(_ info: RecordingInfo) -> [SQLValue] {
        [.text(info.source), .text(info.microphone), .text(info.location),
         info.latitude.map(SQLValue.double) ?? .null, info.longitude.map(SQLValue.double) ?? .null,
         info.recordedAt.map { .double($0.timeIntervalSince1970) } ?? .null, .text(info.gear)]
    }

    // MARK: - Tag tree

    /// SQL: the row of `tags` has no tag inside it.
    nonisolated static let hasNoChildTags =
        "NOT EXISTS (SELECT 1 FROM tags c WHERE c.id != tags.id AND lower(substr(c.name, 1, length(tags.name) + 1)) = lower(tags.name || '/'))"

    /// Creates the tag and every parent it names.
    func insertTagWithParents(_ name: String) throws {
        for each in TagPath.ancestors(of: name) + [name] {
            try db.run("INSERT OR IGNORE INTO tags(name) VALUES(?)", [.text(each)])
        }
    }

    /// SQL for "the sound `s` has this tag, or one inside it".
    nonisolated static func hasTagCondition(_ name: String) -> (sql: String, params: [SQLValue]) {
        let prefix = name + "/"
        return (
            """
            EXISTS (SELECT 1 FROM sound_tags st JOIN tags t ON t.id = st.tag_id
                    WHERE st.sound_id = s.id AND (t.name = ? OR lower(substr(t.name, 1, ?)) = lower(?)))
            """,
            [.text(name), .int(Int64(prefix.unicodeScalars.count)), .text(prefix)])
    }

    /// For tags that have tags inside them: how many visible sounds have the tag or one inside it.
    func familyCounts(for parents: [Tag]) throws -> [Int64: Int] {
        var counts: [Int64: Int] = [:]
        for parent in parents {
            let condition = Self.hasTagCondition(parent.name)
            counts[parent.id] = try db.query(
                "SELECT COUNT(*) FROM sounds s WHERE s.hidden = 0 AND \(condition.sql)", condition.params
            ) { Int($0.int(0)) }.first ?? 0
        }
        return counts
    }

    // MARK: - Rules

    /// Visible sounds that pass the rules (all of them when there are no usable rules).
    func count(matching rules: CollectionRules) throws -> Int {
        let compiled = Self.condition(for: rules)
        return try db.query(
            """
            SELECT COUNT(*) FROM sounds s LEFT JOIN sound_analysis a ON a.sound_id = s.id
            WHERE s.hidden = 0 \(compiled.map { "AND " + $0.sql } ?? "")
            """,
            compiled?.params ?? []
        ) { Int($0.int(0)) }.first ?? 0
    }

    // MARK: - Rules as SQL

    /// The WHERE condition for a set of rules, over `sounds s` and `sound_analysis a`. Nil when no rule is usable.
    nonisolated static func condition(for rules: CollectionRules, now: Date = Date()) -> (sql: String, params: [SQLValue])? {
        let parts = rules.rules.compactMap { condition(for: $0, now: now) }
        guard !parts.isEmpty else { return nil }
        return ("(" + parts.map(\.sql).joined(separator: rules.matchAll ? " AND " : " OR ") + ")", parts.flatMap(\.params))
    }

    nonisolated static func condition(for rule: CollectionRule, now: Date = Date()) -> (sql: String, params: [SQLValue])? {
        let field = rule.field
        switch field.valueType {
        case .number:
            guard let first = CollectionRule.number(rule.value) else { return nil }
            if field == .addedWithin {
                return ("s.added_at >= ?", [.double(now.timeIntervalSince1970 - first * 86_400)])
            }
            guard let column = numberColumn(field) else { return nil }
            let scale = numberScale(field)
            switch rule.op {
            case .lessThan: return ("\(column) < ?", [.double(first * scale)])
            case .greaterThan: return ("\(column) > ?", [.double(first * scale)])
            case .between:
                guard let second = CollectionRule.number(rule.value2) else { return nil }
                return ("\(column) BETWEEN ? AND ?", [.double(min(first, second) * scale), .double(max(first, second) * scale)])
            case .equals:
                // whole numbers compare exactly; measurements to the precision they are shown with
                if [.rating, .bitDepth, .sampleRate, .year].contains(field) { return ("\(column) = ?", [.double(first * scale)]) }
                return ("ABS(\(column) - ?) < ?", [.double(first * scale), .double(0.05 * scale)])
            default: return nil
            }
        case .text:
            let text = rule.value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { return nil }
            if field == .tag {
                let has = hasTagCondition(TagPath.normalized(text))
                return rule.op == .hasNot ? ("NOT " + has.sql, has.params) : has
            }
            guard let column = textColumn(field) else { return nil }
            switch rule.op {
            case .equals: return ("\(column) = ? COLLATE NOCASE", [.text(text)])
            case .notContains: return ("\(column) NOT LIKE ? ESCAPE '\\'", [.text("%" + escapeLikePattern(text) + "%")])
            default: return ("\(column) LIKE ? ESCAPE '\\'", [.text("%" + escapeLikePattern(text) + "%")])
            }
        case .choice:
            let column: String
            var value: SQLValue = .text(rule.value)
            switch field {
            case .format:
                // "aif" and "aiff" are the same format
                let formats = ["aif", "aiff"].contains(rule.value) ? ["aif", "aiff"] : [rule.value.lowercased()]
                let marks = formats.map { _ in "?" }.joined(separator: ", ")
                let sql = "lower(s.format) \(rule.op == .notEquals ? "NOT IN" : "IN") (\(marks))"
                return (sql, formats.map(SQLValue.text))
            case .channels: column = "IFNULL(s.channels, 0)"; value = .int(Int64(rule.value) ?? 0)
            case .kind: column = "s.kind"
            case .instrument: column = "COALESCE(NULLIF(s.instrument, ''), s.instrument_guess)"
            case .label: column = "s.label"; value = .int(Int64(rule.value) ?? 0)
            case .musicalKey:
                column = "COALESCE((SELECT musical_key FROM music_overrides WHERE sound_id = s.id), (SELECT musical_key FROM music_analysis WHERE sound_id = s.id))"
            default: return nil
            }
            return ("\(column) \(rule.op == .notEquals ? "!=" : "=") ?", [value])
        case .flag:
            let sql: String
            var params: [SQLValue] = []
            switch field {
            case .starred: sql = "s.starred = 1"
            case .missing: sql = "s.missing = 1"
            case .licenceExpired:
                sql = "(s.licence_expires IS NOT NULL AND s.licence_expires < ?)"
                params = [.double(now.timeIntervalSince1970)]
            default: return nil
            }
            return rule.op == .isFalse ? ("NOT " + sql, params) : (sql, params)
        }
    }

    private nonisolated static func numberColumn(_ field: RuleField) -> String? {
        switch field {
        case .duration: return "s.duration"
        case .loudness: return "a.loudness"
        case .truePeak: return "a.true_peak"
        case .loudnessRange: return "a.loudness_range"
        case .brightness: return "a.centroid"
        case .sampleRate: return "s.sample_rate"
        case .bitDepth: return "s.bit_depth"
        case .rating: return "s.rating"
        case .fileSize: return "s.file_size"
        case .uses: return "COALESCE((SELECT count FROM sound_uses WHERE sound_id = s.id), 0)"
        case .year: return "s.year"
        case .bpm: return "COALESCE((SELECT bpm FROM music_overrides WHERE sound_id = s.id), (SELECT bpm FROM music_analysis WHERE sound_id = s.id))"
        default: return nil
        }
    }

    /// From the unit the user types in to the unit stored.
    private nonisolated static func numberScale(_ field: RuleField) -> Double {
        switch field {
        case .sampleRate: return 1_000
        case .fileSize: return 1_000_000
        default: return 1
        }
    }

    private nonisolated static func textColumn(_ field: RuleField) -> String? {
        switch field {
        case .name: return "(s.file_name || ' ' || s.title)"
        case .folder: return "(s.library || '/' || s.folders)"
        case .source: return "s.source"
        case .licence: return "s.licence"
        case .microphone: return "s.microphone"
        case .location: return "s.location"
        case .artist: return "s.artist"
        case .album: return "s.album"
        case .genre: return "s.genre"
        case .scene: return "s.scene"
        case .take: return "s.take"
        default: return nil
        }
    }
}
