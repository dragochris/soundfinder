import Foundation

// CLAP's points (Clap.swift): one per sound, made in the background where analysis is on.
nonisolated extension SoundRepository {
    /// Sounds in these folders with no point yet, or one made from an older file or an older `Clap.version`. Missing
    /// files are left out.
    func pendingClap(rootIDs: Set<Int64>) throws -> [(id: Int64, path: String, modified: Double)] {
        guard !rootIDs.isEmpty else { return [] }
        let roots = rootIDs.map(String.init).joined(separator: ",")
        return try db.query(
            """
            SELECT s.id, s.path, s.file_mtime FROM sounds s
            LEFT JOIN clap_vectors c ON c.sound_id = s.id
            WHERE s.missing = 0 AND s.root_id IN (\(roots))
              AND (c.sound_id IS NULL OR c.version != ? OR c.file_mtime != s.file_mtime)
            ORDER BY s.id
            """,
            [.int(Int64(Clap.version))]
        ) { (id: $0.int(0), path: $0.text(1), modified: $0.double(2)) }
    }

    /// A nil point means the file could not be read: kept so it is not tried again until it changes.
    func saveClap(_ results: [(id: Int64, modified: Double, vector: [Float]?)]) throws {
        try db.transaction {
            for item in results {
                try db.run(
                    "INSERT OR REPLACE INTO clap_vectors(sound_id, version, file_mtime, vector) VALUES(?, ?, ?, ?)",
                    [.int(item.id), .int(Int64(Clap.version)), .double(item.modified),
                     item.vector.map { .blob(Clap.data(from: $0)) } ?? .null])
            }
        }
    }

    /// Every stored point, for `ClapIndex`.
    func clapEntries() throws -> [(id: Int64, data: Data)] {
        try db.query("SELECT sound_id, vector FROM clap_vectors WHERE vector IS NOT NULL AND version = ?",
                     [.int(Int64(Clap.version))]) { (id: $0.int(0), data: $0.data(1)) }
    }

    func clapVector(for soundID: Int64) throws -> [Float]? {
        try db.query("SELECT vector FROM clap_vectors WHERE sound_id = ? AND vector IS NOT NULL AND version = ?",
                     [.int(soundID), .int(Int64(Clap.version))]) { Clap.vector(from: $0.data(0)) }.first ?? nil
    }

    /// How many sounds have a point, for the settings.
    func clapCount() throws -> Int {
        try db.query("SELECT count(*) FROM clap_vectors WHERE vector IS NOT NULL AND version = ?",
                     [.int(Int64(Clap.version))]) { Int($0.int(0)) }.first ?? 0
    }
}
