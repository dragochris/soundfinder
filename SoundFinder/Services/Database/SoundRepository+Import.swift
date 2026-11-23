import Foundation

extension SoundRepository {
    /// Every content fingerprint in the catalogue, to recognise files already in the library.
    func fingerprints() throws -> Set<String> {
        Set(try db.query("SELECT fingerprint FROM sounds WHERE fingerprint != ''") { $0.text(0) })
    }

    /// The sounds inside a folder (subfolders included).
    func soundIDs(inside folder: String) throws -> [Int64] {
        func pattern(_ base: String) -> String {
            (base.hasSuffix("/") ? base : base + "/")
                .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
        }
        // the path as given and as the scan stores it ("/private/var/…" and "/var/…" are the same folder)
        return try db.query(
            "SELECT id FROM sounds WHERE path LIKE ? ESCAPE '\\' OR path LIKE ? ESCAPE '\\'",
            [.text(pattern(folder)), .text(pattern(LibraryPath.normalized(folder)))]) { $0.int(0) }
    }

    func soundIDs(paths: [String]) throws -> [Int64] {
        var ids: [Int64] = []
        for path in paths {
            ids += try db.query("SELECT id FROM sounds WHERE path = ? OR path = ?", [.text(path), .text(LibraryPath.normalized(path))]) { $0.int(0) }
        }
        return ids
    }

    /// Fills where it comes from and how it was recorded for these sounds, only where nothing is written yet (what
    /// the file or the user said wins). Empty values are left alone.
    func fillRecordingInfo(source: String, microphone: String, location: String, licence: String, soundIDs: [Int64]) throws {
        let fields = [("source", source), ("microphone", microphone), ("location", location), ("licence", licence)]
            .map { ($0.0, $0.1.trimmingCharacters(in: .whitespaces)) }.filter { !$0.1.isEmpty }
        guard !fields.isEmpty, !soundIDs.isEmpty else { return }
        try db.transaction {
            for id in soundIDs {
                for (column, value) in fields {
                    try db.run("UPDATE sounds SET \(column) = ? WHERE id = ? AND \(column) = ''", [.text(value), .int(id)])
                }
            }
        }
    }
}

// Import's history, and what the catalogue already has by name and size (for cards and sticks).
nonisolated extension SoundRepository {
    /// One import, with where its sounds are now.
    struct ImportRecord: Identifiable, Hashable, Sendable {
        let id: Int64
        let date: Date
        let title: String
        let source: String
        /// Sounds per room as they are now ("club", "studio", "cinema"; "" = no type yet), hidden ones left out.
        let rooms: [String: Int]
        var total: Int { rooms.values.reduce(0, +) }
    }

    /// Remembers an import and the sounds that came in. Returns its id.
    @discardableResult
    func recordImport(title: String, source: String, soundIDs: [Int64], at date: Date = Date()) throws -> Int64 {
        var id: Int64 = 0
        try db.transaction {
            try db.run("INSERT INTO imports(date, title, source) VALUES(?, ?, ?)",
                       [.double(date.timeIntervalSince1970), .text(title), .text(source)])
            id = try db.query("SELECT last_insert_rowid()") { $0.int(0) }.first ?? 0
            for soundID in Set(soundIDs) {
                try db.run("INSERT OR IGNORE INTO import_sounds(import_id, sound_id) VALUES(?, ?)", [.int(id), .int(soundID)])
            }
        }
        return id
    }

    /// The last imports that still have sounds, newest first.
    func recentImports(limit: Int = 8) throws -> [ImportRecord] {
        let rows = try db.query(
            """
            SELECT i.id, i.date, i.title, i.source, \(Room.caseExpression), COUNT(*)
            FROM imports i JOIN import_sounds x ON x.import_id = i.id JOIN sounds s ON s.id = x.sound_id
            WHERE s.hidden = 0 AND i.id IN (
                SELECT i2.id FROM imports i2 WHERE EXISTS (
                    SELECT 1 FROM import_sounds x2 JOIN sounds s2 ON s2.id = x2.sound_id WHERE x2.import_id = i2.id AND s2.hidden = 0)
                ORDER BY i2.date DESC, i2.id DESC LIMIT ?)
            GROUP BY i.id, 5
            """,
            [.int(Int64(limit))]
        ) { (id: $0.int(0), date: $0.double(1), title: $0.text(2), source: $0.text(3), room: $0.text(4), count: Int($0.int(5))) }
        var records: [Int64: ImportRecord] = [:]
        for row in rows {
            var rooms = records[row.id]?.rooms ?? [:]
            rooms[row.room, default: 0] += row.count
            records[row.id] = ImportRecord(id: row.id, date: Date(timeIntervalSince1970: row.date), title: row.title,
                                           source: row.source, rooms: rooms)
        }
        return records.values.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    /// "name|size" of every sound, the name in lower case (`RemovableAudio.key`).
    func knownFileKeys() throws -> Set<String> {
        Set(try db.query("SELECT file_name, file_size FROM sounds") { RemovableAudio.key(name: $0.text(0), size: $0.int(1)) })
    }
}
