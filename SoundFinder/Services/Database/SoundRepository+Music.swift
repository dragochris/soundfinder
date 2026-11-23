import Foundation

// The music analysis: which sounds of type Music wait for it, what it found, and the same track in several files.
nonisolated extension SoundRepository {
    /// Sounds of type Music (their own or their folder's) not analysed since they last changed, in these folders.
    /// `retryFailed`: also the files that could not be read last time (a disk that was not there, a permission not
    /// given yet: 4 770 tracks of the development library had failed so, and read well later).
    func pendingMusicAnalysis(rootIDs: Set<Int64>, retryFailed: Bool = false) throws -> [(id: Int64, path: String, modified: Double)] {
        guard !rootIDs.isEmpty else { return [] }
        let roots = rootIDs.map(String.init).joined(separator: ",")
        return try db.query(
            """
            SELECT s.id, s.path, s.file_mtime FROM sounds s
            LEFT JOIN music_analysis m ON m.sound_id = s.id
            WHERE s.missing = 0 AND s.hidden = 0 AND s.kind = 'music' AND s.root_id IN (\(roots))
              AND (m.sound_id IS NULL OR m.version != ? OR m.file_mtime != s.file_mtime OR (? AND m.failed = 1))
            ORDER BY s.id
            """,
            [.int(Int64(MusicAnalyzer.version)), .int(retryFailed ? 1 : 0)]
        ) { (id: $0.int(0), path: $0.text(1), modified: $0.double(2)) }
    }

    /// Keeps what the analysis found (a file that could not be read is kept as failed, so it is not tried again
    /// until it changes).
    func saveMusicAnalysis(_ results: [(id: Int64, modified: Double, result: MusicAnalyzer.Result?)]) throws {
        func value(_ number: Double?) -> SQLValue { number.map(SQLValue.double) ?? .null }
        try db.transaction {
            for item in results {
                let info = item.result?.info ?? MusicInfo()
                try db.run(
                    """
                    INSERT OR REPLACE INTO music_analysis(sound_id, version, file_mtime, failed, bpm, bpm_confidence,
                        bpm_from_name, musical_key, key_confidence, key_from_name, cutoff, clipping, dc_offset,
                        lead_silence, tail_silence, picture)
                    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [.int(item.id), .int(Int64(MusicAnalyzer.version)), .double(item.modified), .int(item.result == nil ? 1 : 0),
                     value(info.bpm), .double(info.bpmConfidence), .int(info.bpmFromName ? 1 : 0),
                     info.key.map(SQLValue.text) ?? .null, .double(info.keyConfidence), .int(info.keyFromName ? 1 : 0),
                     value(info.cutoff), .int(Int64(info.clipping)), .double(info.dcOffset), .double(info.leadingSilence),
                     .double(info.trailingSilence), .blob(Data(item.result?.fingerprint ?? []))])
            }
        }
    }

    /// Groups of sounds of type Music that hold the same audio (in different files, formats or qualities): nearly the
    /// same length and the same picture. Each group lists its sounds, best first (see `qualityRank`).
    func duplicateGroups() throws -> [[Int64]] {
        struct Entry { let id: Int64; let duration: Double; let picture: [UInt8]; let rank: Double }
        let entries = try db.query(
            """
            SELECT s.id, s.duration, m.picture, s.format, IFNULL(s.sample_rate, 0), IFNULL(s.bit_depth, 0), s.file_size, m.cutoff
            FROM sounds s JOIN music_analysis m ON m.sound_id = s.id
            WHERE s.hidden = 0 AND s.missing = 0 AND m.failed = 0 AND s.duration IS NOT NULL AND length(m.picture) > 0
            ORDER BY s.duration
            """
        ) { row -> Entry in
            let picture = [UInt8](row.data(2))
            return Entry(id: row.int(0), duration: row.double(1), picture: picture,
                         rank: Self.qualityRank(format: row.text(3), sampleRate: row.double(4), bitDepth: Int(row.int(5)),
                                                fileSize: row.int(6), duration: row.double(1), cutoff: row.isNull(7) ? nil : row.double(7)))
        }
        // union-find over pairs of nearly the same length (1 s, or 1 %) with alike pictures
        var parent = Array(entries.indices)
        func root(_ index: Int) -> Int {
            var index = index
            while parent[index] != index { parent[index] = parent[parent[index]]; index = parent[index] }
            return index
        }
        for first in entries.indices {
            var second = first + 1
            while second < entries.count,
                  entries[second].duration - entries[first].duration <= max(1, entries[first].duration * 0.01) {
                if MusicAnalyzer.similarity(entries[first].picture, entries[second].picture) >= MusicAnalyzer.duplicateThreshold {
                    parent[root(second)] = root(first)
                }
                second += 1
            }
        }
        let groups = Dictionary(grouping: entries.indices, by: root).values.filter { $0.count > 1 }
        return groups
            .map { members in members.sorted { entries[$0].rank > entries[$1].rank }.map { entries[$0].id } }
            .sorted { $0.count > $1.count }
    }

    /// Which copy to keep: a lossless file with content up to the top first, then the higher sample rate and bit
    /// depth, then the higher bitrate.
    static func qualityRank(format: String, sampleRate: Double, bitDepth: Int, fileSize: Int64, duration: Double, cutoff: Double?) -> Double {
        let lossless = ["wav", "aif", "aiff", "flac", "caf"].contains(format.lowercased()) || (format.lowercased() == "m4a" && bitDepth > 0)
        let genuine = lossless && (cutoff == nil || cutoff! >= 19_500)
        let bitrate = duration > 0 ? Double(fileSize) * 8 / duration : 0
        return (genuine ? 4_000_000 : lossless ? 2_000_000 : 0) + sampleRate / 10 + Double(bitDepth) * 100 + min(bitrate / 1_000, 999)
    }
}

// A multichannel sound's own mixdown.
nonisolated extension SoundRepository {
    func mixdowns() throws -> [Int64: Mixdown] {
        Dictionary(uniqueKeysWithValues: try db.query("SELECT sound_id, settings FROM mixdowns") { row -> (Int64, Mixdown?) in
            (row.int(0), Mixdown(json: row.text(1)))
        }.compactMap { id, mixdown in mixdown.map { (id, $0) } })
    }

    /// Nil goes back to the standard fold-down.
    func setMixdown(_ mixdown: Mixdown?, for soundID: Int64) throws {
        if let mixdown {
            try db.run("INSERT OR REPLACE INTO mixdowns(sound_id, settings) VALUES(?, ?)", [.int(soundID), .text(mixdown.json)])
        } else {
            try db.run("DELETE FROM mixdowns WHERE sound_id = ?", [.int(soundID)])
        }
    }
}

// Tempo and key set by hand.
nonisolated extension SoundRepository {
    func tempoAndKeyByHand(of soundID: Int64) throws -> (bpm: Double?, key: String?) {
        try db.query("SELECT bpm, musical_key FROM music_overrides WHERE sound_id = ?", [.int(soundID)]) {
            ($0.isNull(0) ? nil : $0.double(0), $0.isNull(1) ? nil : $0.text(1))
        }.first ?? (nil, nil)
    }

    /// Sets (or, with nils, clears) the tempo and key by hand. Returns what puts the earlier ones back.
    func setTempoAndKey(bpm: Double?, key: String?, for soundID: Int64) throws -> UndoAction {
        let before = try tempoAndKeyByHand(of: soundID)
        if bpm == nil && key == nil {
            try db.run("DELETE FROM music_overrides WHERE sound_id = ?", [.int(soundID)])
        } else {
            try db.run("INSERT OR REPLACE INTO music_overrides(sound_id, bpm, musical_key) VALUES(?, ?, ?)",
                       [.int(soundID), bpm.map(SQLValue.double) ?? .null, key.map(SQLValue.text) ?? .null])
        }
        return .setTempoAndKey(soundID: soundID, bpm: before.bpm, key: before.key)
    }
}
