import Foundation

// Folders the user gave a type, a name or an icon, and how a folder's type reaches the sounds inside.
nonisolated extension SoundRepository {
    // MARK: - A sound's type

    /// The type as an undo entry keeps it: "foley", "" (none), or "~foley" when it came from the folder.
    func kindState(of soundID: Int64) throws -> String {
        try db.query("SELECT kind, kind_inherited FROM sounds WHERE id = ?", [.int(soundID)]) {
            ($0.int(1) != 0 ? "~" : "") + $0.text(0)
        }.first ?? ""
    }

    /// Writes a type in the form `kindState` gives (old names from before v13 are understood).
    func writeKind(_ state: String, soundID: Int64) throws {
        let inherited = state.hasPrefix("~")
        let value = SoundKind.storedValue(inherited ? String(state.dropFirst()) : state)
        try db.run(
            "UPDATE sounds SET kind = ?, kind_inherited = ?, kind_review = 0 WHERE id = ?",
            [.text(value), .int(inherited && !value.isEmpty ? 1 : 0), .int(soundID)])
    }

    func rootIDs(of soundIDs: [Int64]) throws -> Set<Int64> {
        var roots = Set<Int64>()
        for id in soundIDs {
            if let root = try db.query("SELECT root_id FROM sounds WHERE id = ?", [.int(id)], map: { $0.int(0) }).first {
                roots.insert(root)
            }
        }
        return roots
    }

    // MARK: - Folders

    func folderEntries() throws -> [FolderEntry] {
        try db.query("SELECT root_id, path, kind, display_name, icon FROM folders ORDER BY root_id, path") {
            FolderEntry(rootID: $0.int(0), path: $0.text(1), kind: SoundKind(stored: $0.text(2)),
                        displayName: $0.text(3), icon: $0.text(4))
        }
    }

    private func updateFolder(_ rootID: Int64, _ path: String, column: String, value: String) throws {
        try db.run("INSERT OR IGNORE INTO folders(root_id, path) VALUES(?, ?)", [.int(rootID), .text(path)])
        try db.run("UPDATE folders SET \(column) = ? WHERE root_id = ? AND path = ?", [.text(value), .int(rootID), .text(path)])
        // A row that says nothing any more goes.
        try db.run(
            "DELETE FROM folders WHERE root_id = ? AND path = ? AND kind = '' AND display_name = '' AND icon = ''",
            [.int(rootID), .text(path)])
    }

    /// Gives a folder ('' is the scanned folder itself) a type, or none; the sounds inside without a type of
    /// their own follow it (a subfolder's own type wins). Returns what puts the old type back.
    @discardableResult
    func setFolderKind(_ kind: SoundKind?, rootID: Int64, path: String) throws -> UndoAction {
        let previous = try db.query(
            "SELECT kind FROM folders WHERE root_id = ? AND path = ?", [.int(rootID), .text(path)], map: { $0.text(0) }
        ).first ?? ""
        try db.transaction {
            try updateFolder(rootID, path, column: "kind", value: kind?.rawValue ?? "")
            try applyFolderKinds(rootIDs: [rootID])
        }
        return .setFolderKind(rootID: rootID, path: path, kind: previous)
    }

    /// A name shown instead of the folder's own; empty goes back to the folder's name. Nothing on disk changes.
    func setFolderDisplayName(_ name: String, rootID: Int64, path: String) throws {
        try updateFolder(rootID, path, column: "display_name", value: name.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// An SF Symbol name for the folder's icon in the sidebar; empty goes back to the one chosen for its kind of volume.
    func setFolderIcon(_ symbol: String, rootID: Int64, path: String) throws {
        try updateFolder(rootID, path, column: "icon", value: symbol)
    }

    /// Recomputes the inherited types of these roots' sounds: each sound without a type of its own gets the type
    /// of its nearest folder that has one (itself, its parents, the root), or none. Returns how many changed.
    @discardableResult
    func applyFolderKinds(rootIDs: Set<Int64>) throws -> Int {
        var changed = 0
        for rootID in rootIDs {
            let typed = Dictionary(
                try db.query("SELECT path, kind FROM folders WHERE root_id = ? AND kind != ''", [.int(rootID)]) {
                    ($0.text(0), SoundKind.storedValue($0.text(1)))
                }, uniquingKeysWith: { first, _ in first })
            if typed.isEmpty {
                // No folder of this root has a type: only sounds that had inherited one change.
                changed += try db.query(
                    "SELECT COUNT(*) FROM sounds WHERE root_id = ? AND kind_inherited = 1", [.int(rootID)], map: { Int($0.int(0)) }
                ).first ?? 0
                try db.run("UPDATE sounds SET kind = '', kind_inherited = 0 WHERE root_id = ? AND kind_inherited = 1", [.int(rootID)])
                continue
            }
            let sounds = try db.query(
                "SELECT id, folders, kind, kind_inherited FROM sounds WHERE root_id = ? AND (kind = '' OR kind_inherited = 1)",
                [.int(rootID)]
            ) { (id: $0.int(0), folders: $0.text(1), kind: $0.text(2), inherited: $0.int(3) != 0) }
            try db.transaction {
                for sound in sounds {
                    let wanted = Self.nearestKind(folders: sound.folders, typed: typed)
                    guard wanted != sound.kind || sound.inherited != !wanted.isEmpty else { continue }
                    try db.run(
                        "UPDATE sounds SET kind = ?, kind_inherited = ?, kind_review = 0 WHERE id = ?",
                        [.text(wanted), .int(wanted.isEmpty ? 0 : 1), .int(sound.id)])
                    changed += 1
                }
            }
        }
        return changed
    }

    /// The type of the nearest typed folder: "A/B/C", then "A/B", "A", then the root ("").
    static func nearestKind(folders: String, typed: [String: String]) -> String {
        guard !typed.isEmpty else { return "" }
        var path = folders
        while true {
            if let kind = typed[path] { return kind }
            if path.isEmpty { return "" }
            path = path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : ""
        }
    }

    // MARK: - Counts for the sidebar

    /// Visible sounds of each type ('' = not classified).
    func kindCounts() throws -> [String: Int] {
        Dictionary(
            try db.query("SELECT kind, COUNT(*) FROM sounds WHERE hidden = 0 GROUP BY kind") { ($0.text(0), Int($0.int(1))) },
            uniquingKeysWith: +)
    }

    /// Visible sounds directly in each folder of each root, for the sidebar's folder tree.
    func folderCounts() throws -> [FolderCount] {
        try db.query("SELECT root_id, folders, COUNT(*) FROM sounds WHERE hidden = 0 GROUP BY root_id, folders") {
            FolderCount(rootID: $0.int(0), path: $0.text(1), count: Int($0.int(2)))
        }
    }
}
