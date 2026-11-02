import Foundation

// Edits (trim, fades, gain, normalize) kept as instructions, with the earlier ones to go back to.
nonisolated extension SoundRepository {
    func edits() throws -> [Int64: EditRecipe] {
        Dictionary(uniqueKeysWithValues: try db.query("SELECT sound_id, recipe FROM edits WHERE recipe != ''") { row -> (Int64, EditRecipe?) in
            (row.int(0), EditRecipe(json: row.text(1)))
        }.compactMap { id, recipe in recipe.map { (id, $0) } })
    }

    func editHistory(of soundID: Int64) throws -> [EditVersion] {
        let text = try db.query("SELECT history FROM edits WHERE sound_id = ?", [.int(soundID)]) { $0.text(0) }.first ?? "[]"
        return (try? JSONDecoder().decode([EditVersion].self, from: Data(text.utf8))) ?? []
    }

    /// Sets the edit (nil: back to the original). The edit it replaces goes into the history (the last 20), unless
    /// this is an undo. Returns what puts the earlier edit back.
    func setEdit(_ recipe: EditRecipe?, for soundID: Int64, keepInHistory: Bool = true) throws -> UndoAction {
        var undo = UndoAction.setEdit(soundID: soundID, recipe: "")
        try db.transaction {
            let current = try db.query("SELECT recipe FROM edits WHERE sound_id = ?", [.int(soundID)]) { $0.text(0) }.first ?? ""
            undo = .setEdit(soundID: soundID, recipe: current)
            var history = try editHistory(of: soundID)
            if keepInHistory, !current.isEmpty, history.last?.recipe != current {
                history.append(EditVersion(date: Date(), recipe: current))
                if history.count > 20 { history.removeFirst(history.count - 20) }
            }
            let historyText = (try? String(data: JSONEncoder().encode(history), encoding: .utf8)) ?? "[]"
            try db.run("INSERT OR REPLACE INTO edits(sound_id, recipe, history) VALUES(?, ?, ?)",
                       [.int(soundID), .text(recipe?.json ?? ""), .text(historyText)])
        }
        return undo
    }
}
