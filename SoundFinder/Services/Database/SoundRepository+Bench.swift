import Foundation

extension SoundRepository {
    /// Puts sounds on the bench (those already there keep their decision).
    func addToBench(_ soundIDs: [Int64], at date: Date = Date()) throws {
        try db.transaction {
            for id in soundIDs {
                try db.run("INSERT OR IGNORE INTO bench(sound_id, added_at) VALUES(?, ?)", [.int(id), .double(date.timeIntervalSince1970)])
            }
        }
    }

    func benchEntries() throws -> [BenchEntry] {
        try db.query("SELECT b.sound_id, b.decision, b.slate FROM bench b JOIN sounds s ON s.id = b.sound_id ORDER BY s.path") {
            BenchEntry(soundID: $0.int(0), decision: BenchDecision(rawValue: Int($0.int(1))) ?? .undecided,
                       slate: $0.isNull(2) ? nil : $0.text(2))
        }
    }

    /// Keep shows the sound in the library, discard hides it (its file is not touched).
    func setDecision(_ decision: BenchDecision, for soundID: Int64) throws {
        try db.transaction {
            try db.run("UPDATE bench SET decision = ? WHERE sound_id = ?", [.int(Int64(decision.rawValue)), .int(soundID)])
            try db.run("UPDATE sounds SET hidden = ? WHERE id = ?", [.int(decision == .discard ? 1 : 0), .int(soundID)])
        }
    }

    func setSlate(_ text: String, for soundID: Int64) throws {
        try db.run("UPDATE bench SET slate = ? WHERE sound_id = ?", [.text(text), .int(soundID)])
    }

    /// Takes sounds off the bench (they stay in the library as decided).
    func removeFromBench(_ soundIDs: [Int64]) throws {
        try db.transaction {
            for id in soundIDs { try db.run("DELETE FROM bench WHERE sound_id = ?", [.int(id)]) }
        }
    }

    func benchCount() throws -> Int {
        try db.query("SELECT COUNT(*) FROM bench WHERE decision = 0") { Int($0.int(0)) }.first ?? 0
    }

    /// Takes sounds out of the catalogue altogether (their files were put in the Trash by Print).
    func deleteSounds(_ soundIDs: [Int64]) throws {
        try db.transaction {
            for id in soundIDs { try db.run("DELETE FROM sounds WHERE id = ?", [.int(id)]) }
        }
    }

    // MARK: - Regions

    func regions(of soundID: Int64) throws -> [SoundRegion] {
        try db.query("SELECT id, sound_id, start, end, name, keep FROM regions WHERE sound_id = ? ORDER BY start", [.int(soundID)]) {
            SoundRegion(id: $0.int(0), soundID: $0.int(1), start: $0.double(2), end: $0.double(3), name: $0.text(4), keep: $0.int(5) != 0)
        }
    }

    /// Replaces the regions of a sound.
    func setRegions(_ regions: [SoundRegion], for soundID: Int64) throws {
        try db.transaction {
            try db.run("DELETE FROM regions WHERE sound_id = ?", [.int(soundID)])
            for region in regions.sorted(by: { $0.start < $1.start }) where region.end > region.start {
                try db.run("INSERT INTO regions(sound_id, start, end, name, keep) VALUES(?, ?, ?, ?, ?)",
                           [.int(soundID), .double(region.start), .double(region.end), .text(region.name), .int(region.keep ? 1 : 0)])
            }
        }
    }
}
