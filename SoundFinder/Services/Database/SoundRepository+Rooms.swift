import Foundation

// The rooms: whether a Music sound is a track or a sample (the user's decision, else the app's proposal from the
// file's metadata), and how many sounds each room holds.
nonisolated extension SoundRepository {
    /// One Music sound whose proposal is not worked out yet, with what it is made from.
    struct RoleItem: Sendable {
        let soundID: Int64
        let rootID: Int64
        let clues: MusicRole.Clues
    }

    /// Music sounds with no decision and no proposal yet (new, changed, or just made Music).
    func pendingRoleItems() throws -> [RoleItem] {
        try db.query(
            """
            SELECT id, root_id, file_name, folders, duration, artist, album, genre, loop_hint FROM sounds
            WHERE kind = 'music' AND music_role = '' AND music_role_guess = '' AND hidden = 0
            """
        ) {
            RoleItem(
                soundID: $0.int(0), rootID: $0.int(1),
                clues: MusicRole.Clues(
                    fileName: $0.text(2), folders: $0.text(3), duration: $0.isNull(4) ? nil : $0.double(4),
                    artist: $0.text(5), album: $0.text(6), genre: $0.text(7),
                    loopHint: MusicRole.LoopHint(rawValue: Int($0.int(8))) ?? .none))
        }
    }

    /// Keeps each proposal (it places the sound until the user decides) and files it in Review. A pending proposal
    /// from before the file changed is dropped (the other role) or takes the new confidence and reason (the same).
    func storeRoleGuesses(_ guesses: [(soundID: Int64, guess: MusicRole.Guess)]) throws {
        guard !guesses.isEmpty else { return }
        try db.transaction {
            for (soundID, guess) in guesses {
                try db.run("UPDATE sounds SET music_role_guess = ? WHERE id = ?", [.text(guess.role.rawValue), .int(soundID)])
                try db.run(
                    "DELETE FROM suggestions WHERE sound_id = ? AND field = 'role' AND status = 0 AND value != ?",
                    [.int(soundID), .text(guess.role.rawValue)])
                try db.run(
                    "UPDATE suggestions SET confidence = ?, source = ? WHERE sound_id = ? AND field = 'role' AND status = 0",
                    [.double(guess.confidence), .text(guess.source), .int(soundID)])
            }
        }
        try addSuggestions(guesses.map {
            NewSuggestion(soundID: $0.soundID, field: .role, value: $0.guess.role.rawValue, confidence: $0.guess.confidence,
                          source: $0.guess.source, sourceVersion: SuggestionEngine.version)
        })
    }

    /// The decision on each sound ('' = none), to put back on undo.
    func roleState(of soundID: Int64) throws -> String {
        try db.query("SELECT music_role FROM sounds WHERE id = ?", [.int(soundID)]) { $0.text(0) }.first ?? ""
    }

    func writeRole(_ role: String, soundID: Int64) throws {
        try db.run("UPDATE sounds SET music_role = ? WHERE id = ?", [.text(role), .int(soundID)])
    }

    /// Decides track or sample for these sounds (nil takes the decision back: the proposal places them again). Their
    /// pending proposals are settled: accepted when they say the same, rejected otherwise.
    @discardableResult
    func setRole(_ role: MusicRole?, soundIDs: [Int64]) throws -> UndoAction {
        var previous: [Int64: String] = [:]
        var settled: [Int64] = []
        try db.transaction {
            for id in soundIDs {
                previous[id] = try roleState(of: id)
                try writeRole(role?.rawValue ?? "", soundID: id)
                guard let role else { continue }
                let pending = try db.query(
                    "SELECT id FROM suggestions WHERE sound_id = ? AND field = 'role' AND status = 0", [.int(id)]
                ) { $0.int(0) }
                for suggestion in pending {
                    try db.run(
                        "UPDATE suggestions SET status = CASE WHEN value = ? THEN 1 ELSE 2 END WHERE id = ?",
                        [.text(role.rawValue), .int(suggestion)])
                }
                settled += pending
            }
        }
        return .reopenSuggestions(ids: settled, then: [.setRoles(previous)])
    }

    /// Visible sounds in each room, and those with no type yet ('').
    func roomCounts() throws -> [String: Int] {
        Dictionary(
            try db.query("SELECT \(Room.caseExpression), COUNT(*) FROM sounds s WHERE s.hidden = 0 GROUP BY 1") {
                ($0.text(0), Int($0.int(1)))
            },
            uniquingKeysWith: +)
    }
}
