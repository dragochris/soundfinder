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
