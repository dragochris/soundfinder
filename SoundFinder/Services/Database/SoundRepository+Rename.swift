import Foundation

// Renaming: the name SoundFinder shows (its title), or the file on disk (the audio is not touched).
nonisolated extension SoundRepository {
    /// Gives sounds a title (the name shown); rescans keep it. Returns what puts the earlier titles back.
    func setTitles(_ titles: [Int64: String]) throws -> UndoAction {
        var before: [Int64: TitleBefore] = [:]
        try db.transaction {
            for (id, title) in titles {
                if let old = try db.query("SELECT title, metadata_edited FROM sounds WHERE id = ?", [.int(id)], map: {
                    TitleBefore(title: $0.text(0), edited: $0.int(1) != 0)
                }).first {
                    before[id] = old
                }
                try db.run("UPDATE sounds SET title = ?, metadata_edited = 1 WHERE id = ?", [.text(title), .int(id)])
            }
        }
        return .setTitles(before)
    }

    /// Renames the sound's file in its folder and follows it, keeping everything attached to the sound.
    /// Returns the path it had.
    @discardableResult
    func renameFile(of soundID: Int64, to fileName: String) throws -> String {
        guard let path = try db.query("SELECT path FROM sounds WHERE id = ?", [.int(soundID)], map: { $0.text(0) }).first else {
            throw RenameError.notFound
        }
        let target = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(fileName)
        try moveFile(of: soundID, to: target)
        return path
    }

    /// Moves the sound's file to `path` (same folder) and updates the sound. A file already at `path` is not
    /// overwritten.
    func moveFile(of soundID: Int64, to path: String) throws {
        guard let current = try db.query("SELECT path FROM sounds WHERE id = ?", [.int(soundID)], map: { $0.text(0) }).first else {
            throw RenameError.notFound
        }
        guard current != path else { return }
        let manager = FileManager.default
        // a change of case only ("door" → "Door") is the same file on a case-insensitive disk
        if current.lowercased() != path.lowercased(), manager.fileExists(atPath: path) {
            throw RenameError.exists((path as NSString).lastPathComponent)
        }
        try manager.moveItem(atPath: current, toPath: path)
        do {
            try db.run("UPDATE sounds SET path = ?, file_name = ? WHERE id = ?",
                       [.text(path), .text((path as NSString).lastPathComponent), .int(soundID)])
        } catch {
            try? manager.moveItem(atPath: path, toPath: current)
            throw error
        }
    }
}

// Freesound downloads: who made them and under which licence, once a scan has them in the library.
nonisolated extension SoundRepository {
    /// Gives the sounds at these paths their source and licence (where none is set). Returns the paths it found.
    func applyCredits(_ credits: [String: [String]]) throws -> [String] {
        var applied: [String] = []
        try db.transaction {
            for (path, credit) in credits where credit.count == 2 {
                guard try db.query("SELECT id FROM sounds WHERE path = ?", [.text(path)], map: { $0.int(0) }).first != nil else { continue }
                try db.run(
                    """
                    UPDATE sounds SET source = CASE WHEN source = '' THEN ? ELSE source END,
                                      licence = CASE WHEN licence = '' THEN ? ELSE licence END
                    WHERE path = ?
                    """,
                    [.text(credit[0]), .text(credit[1]), .text(path)])
                applied.append(path)
            }
        }
        return applied
    }
}

nonisolated enum RenameError: LocalizedError {
    case notFound
    case exists(String)

    var errorDescription: String? {
        switch self {
        case .notFound: return String(localized: "The sound is no longer in the library.")
        case .exists(let name): return String(localized: "A file named “\(name)” is already there.")
        }
    }
}
