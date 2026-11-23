import Foundation

// The Studio room: what plays in a sample, decided by the user, else proposed from its names or by listening.
nonisolated extension SoundRepository {
    /// One Studio sound (Music, not a track) whose instrument is neither decided nor proposed yet.
    struct InstrumentItem: Sendable {
        let soundID: Int64
        let rootID: Int64
        let fileName: String
        let folders: String
        let path: String
        let modified: Double
    }

    /// The Studio sounds whose names have not been looked at yet.
    func pendingInstrumentNames() throws -> [InstrumentItem] {
        try instrumentItems("s.instrument_heard = 0")
    }

    /// The Studio sounds whose names said nothing and that Apple's classifier (version `version`) has not heard, in
    /// these scanned folders.
    func pendingInstrumentListening(rootIDs: Set<Int64>, version: Int) throws -> [InstrumentItem] {
        guard !rootIDs.isEmpty else { return [] }
        return try instrumentItems("s.instrument_heard >= -1 AND s.instrument_heard < \(version) AND s.instrument_heard != 0 AND s.missing = 0 AND s.root_id IN (\(rootIDs.map(String.init).joined(separator: ",")))")
    }

    private func instrumentItems(_ condition: String) throws -> [InstrumentItem] {
        try db.query(
            """
            SELECT s.id, s.root_id, s.file_name, s.folders, s.path, s.file_mtime FROM sounds s
            WHERE s.kind = 'music' AND \(MusicRole.effectiveColumn) != 'track' AND s.hidden = 0
              AND s.instrument = '' AND s.instrument_guess = '' AND \(condition)
            ORDER BY s.id
            """
        ) {
            InstrumentItem(soundID: $0.int(0), rootID: $0.int(1), fileName: $0.text(2), folders: $0.text(3),
                           path: $0.text(4), modified: $0.double(5))
        }
    }

    /// Keeps what the names said: a proposal that places the sound and waits in Review; where they said nothing the
    /// sound is marked (-1), so only listening looks at it again.
    func storeInstrumentNames(_ results: [(soundID: Int64, found: (instrument: Instrument, confidence: Double)?)]) throws {
        guard !results.isEmpty else { return }
        try db.transaction {
            for (soundID, found) in results {
                try db.run("UPDATE sounds SET instrument_guess = ?, instrument_heard = ? WHERE id = ?",
                           [.text(found?.instrument.rawValue ?? ""), .int(found == nil ? -1 : 1), .int(soundID)])
            }
        }
        try addSuggestions(results.compactMap { item in
            item.found.map {
                NewSuggestion(soundID: item.soundID, field: .instrument, value: $0.instrument.rawValue,
                              confidence: $0.confidence, source: "names", sourceVersion: SuggestionEngine.version)
            }
        })
    }

    /// Keeps what listening heard (nil: nothing it knows), and marks each sound as heard by this version.
    func storeInstrumentListening(_ results: [(soundID: Int64, instrument: Instrument?, confidence: Double)], version: Int) throws -> Int {
        guard !results.isEmpty else { return 0 }
        try db.transaction {
            for result in results {
                try db.run("UPDATE sounds SET instrument_guess = ?, instrument_heard = ? WHERE id = ? AND instrument = ''",
                           [.text(result.instrument?.rawValue ?? ""), .int(Int64(version)), .int(result.soundID)])
            }
        }
        return try addSuggestions(results.compactMap { result in
            result.instrument.map {
                NewSuggestion(soundID: result.soundID, field: .instrument, value: $0.rawValue,
                              confidence: min(result.confidence, 0.8), source: "listening", sourceVersion: InstrumentDetector.version)
            }
        })
    }

    /// "decided|proposed", to put back on undo.
    func instrumentState(of soundID: Int64) throws -> String {
        try db.query("SELECT instrument || '|' || instrument_guess FROM sounds WHERE id = ?", [.int(soundID)]) { $0.text(0) }.first ?? "|"
    }

    func writeInstrumentState(_ state: String, soundID: Int64) throws {
        let parts = state.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        try db.run("UPDATE sounds SET instrument = ?, instrument_guess = ? WHERE id = ?",
                   [.text(parts.first ?? ""), .text(parts.count > 1 ? parts[1] : ""), .int(soundID)])
    }

    /// Decides the instrument of these sounds (nil takes the decision back: the proposal places them again); their
    /// pending proposals are settled.
    @discardableResult
    func setInstrument(_ instrument: Instrument?, soundIDs: [Int64]) throws -> UndoAction {
        var previous: [Int64: String] = [:]
        var settled: [Int64] = []
        try db.transaction {
            for id in soundIDs {
                previous[id] = try instrumentState(of: id)
                try db.run("UPDATE sounds SET instrument = ? WHERE id = ?", [.text(instrument?.rawValue ?? ""), .int(id)])
                guard let instrument else { continue }
                let pending = try db.query(
                    "SELECT id FROM suggestions WHERE sound_id = ? AND field = 'instrument' AND status = 0", [.int(id)]
                ) { $0.int(0) }
                for suggestion in pending {
                    try db.run("UPDATE suggestions SET status = CASE WHEN value = ? THEN 1 ELSE 2 END WHERE id = ?",
                               [.text(instrument.rawValue), .int(suggestion)])
                }
                settled += pending
            }
        }
        return .reopenSuggestions(ids: settled, then: [.setInstruments(previous)])
    }
}
