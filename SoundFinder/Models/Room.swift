import Foundation

/// The rooms of the app, one per kind of work on the same catalogue (see docs/proposta-stanze.md). A sound lives in
/// the room of its type: Music tracks in Club, Music samples in Studio, the other three types in Cinema. Import is the
/// way in: new sounds, the ones still to classify, Review, the Bench and Library Health.
nonisolated enum Room: String, CaseIterable, Identifiable, Codable, Sendable {
    case importing = "import"
    case studio
    case club
    case cinema

    var id: String { rawValue }

    var title: String {
        switch self {
        case .importing: return String(localized: "Import")
        case .studio: return String(localized: "Studio")
        case .club: return String(localized: "Club")
        case .cinema: return String(localized: "Cinema")
        }
    }

    var detail: String {
        switch self {
        case .importing: return String(localized: "New sounds, sounds to classify, Review, the Bench and Library Health")
        case .studio: return String(localized: "Samples and loops: Music that is not a whole track")
        case .club: return String(localized: "Tracks: Music to play as a DJ")
        case .cinema: return String(localized: "Post-production for film: Foley/Field, Sound design and Processed")
        }
    }

    /// SF Symbol of the room's icon.
    var symbol: String {
        switch self {
        case .importing: return "square.and.arrow.down"
        case .studio: return "pianokeys"
        case .club: return "opticaldisc"
        case .cinema: return "film"
        }
    }

    /// The rooms with sounds of their own (Import shows the others' new and unclassified sounds instead).
    static let soundRooms: [Room] = [.studio, .club, .cinema]

    /// Whether a sound of this type and Music role lives here.
    func holds(kind: SoundKind?, role: MusicRole?) -> Bool {
        switch self {
        case .importing: return false
        case .studio: return kind == .music && role != .track
        case .club: return kind == .music && role == .track
        case .cinema: return kind != nil && kind != .music
        }
    }

    /// SQL condition on the sounds table (aliased `s`) for the sounds that live here; nil for Import.
    var condition: String? {
        switch self {
        case .importing: return nil
        case .studio: return "(s.kind = 'music' AND \(MusicRole.effectiveColumn) != 'track')"
        case .club: return "(s.kind = 'music' AND \(MusicRole.effectiveColumn) = 'track')"
        case .cinema: return "s.kind IN ('foley', 'design', 'processed')"
        }
    }

    /// SQL expression naming the room of a sound (aliased `s`), '' when it has no type yet.
    static let caseExpression = """
        CASE WHEN s.kind = 'music' THEN (CASE WHEN \(MusicRole.effectiveColumn) = 'track' THEN 'club' ELSE 'studio' END)
             WHEN s.kind IN ('foley', 'design', 'processed') THEN 'cinema' ELSE '' END
        """
}

/// The pages of Import, in the order of its sidebar.
nonisolated enum ImportPage: String, CaseIterable, Identifiable, Sendable {
    /// Sounds added in the last seven days.
    case arrived
    /// Sounds with no type yet: they are in no room.
    case toClassify
    case review
    case bench
    case health
    case missing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .arrived: return String(localized: "Arrived")
        case .toClassify: return String(localized: "To Classify")
        case .review: return String(localized: "Review")
        case .bench: return String(localized: "Bench")
        case .health: return String(localized: "Library Health")
        case .missing: return String(localized: "Missing Files")
        }
    }

    var symbol: String {
        switch self {
        case .arrived: return "clock"
        case .toClassify: return "questionmark.folder"
        case .review: return "sparkles"
        case .bench: return "tray.and.arrow.down"
        case .health: return "heart.text.square"
        case .missing: return "exclamationmark.triangle"
        }
    }

    var detail: String {
        switch self {
        case .arrived: return String(localized: "Sounds added in the last seven days, in every room")
        case .toClassify: return String(localized: "Sounds with no type yet: give them one and they go to their room")
        case .review: return String(localized: "Proposals waiting for your decision")
        case .bench: return String(localized: "New recordings to look at before keeping them: keep, discard, cut into takes")
        case .health: return String(localized: "Folders not connected, missing files, and what is new or changed since you last looked")
        case .missing: return String(localized: "Sounds whose file is not where it was last seen")
        }
    }
}

/// What a Music sound is: a whole track (Club) or a sample, loop or one-shot (Studio). Decided by the user; until
/// then the app's proposal, made from the file's metadata, places it.
nonisolated enum MusicRole: String, CaseIterable, Identifiable, Codable, Sendable {
    case track
    case sample

    var id: String { rawValue }

    var title: String {
        switch self {
        case .track: return String(localized: "Track")
        case .sample: return String(localized: "Sample")
        }
    }

    var other: MusicRole { self == .track ? .sample : .track }

    /// The decision, or else the proposal ('' when neither exists yet).
    static let effectiveColumn = "COALESCE(NULLIF(s.music_role, ''), s.music_role_guess)"

    /// What the file says about looping: written by sample libraries and loop editors.
    enum LoopHint: Int, Sendable {
        case none = 0
        /// An ACID loop, sampler loop points, an Apple Loop.
        case loop = 1
        /// An ACID one-shot.
        case oneShot = 2
    }

    /// Everything the proposal is made from.
    struct Clues: Sendable {
        var fileName: String
        var folders: String
        var duration: Double?
        var artist = ""
        var album = ""
        var genre = ""
        var loopHint = LoopHint.none
    }

    struct Guess: Equatable, Sendable {
        let role: MusicRole
        let confidence: Double
        /// What it was made from, as Review lists it.
        let source: String
    }

    /// Words of samples, loops and one-shots, in a file name or a folder name.
    static let sampleWords: Set<String> = [
        "loop", "loops", "oneshot", "oneshots", "sample", "samples", "kit", "kits", "pack", "packs", "snare", "snares",
        "hihat", "hihats", "clap", "claps", "perc", "fill", "fills", "stab", "stabs", "808", "909", "bpm", "stem",
        "stems", "riser", "risers", "chop", "chops", "drumloop", "drumloops",
    ]

    /// Words that point to a sample in a file name, but are often part of a title or an album's name ("Pumped Up
    /// Kicks", "DJ-Kicks", "Red Hot Shot"): weaker, and not counted in folder names.
    static let weakSampleWords: Set<String> = ["kick", "kicks", "hat", "hats", "shot", "shots", "percussion"]

    /// Whether these words (in order) say sample: a sample word, or "one shot".
    private static func saysSample(_ words: [String]) -> Bool {
        words.contains(where: sampleWords.contains)
            || zip(words, words.dropFirst()).contains { $0 == "one" && ($1 == "shot" || $1 == "shots") }
    }

    /// Name words of released tracks: "Song (Original Mix)", "Radio Edit", "feat."
    static let trackWords: Set<String> = [
        "mix", "remix", "rmx", "edit", "extended", "original", "radio", "feat", "ft", "featuring", "remaster",
        "remastered", "bootleg", "mashup", "dub", "version",
    ]

    /// The proposal for a Music sound, from its metadata first, then its name; its length is only a weak clue.
    static func guess(_ clues: Clues) -> Guess {
        if clues.loopHint != .none {
            return Guess(role: .sample, confidence: 0.9, source: "loop info")
        }
        let name = (clues.fileName as NSString).deletingPathExtension
        let nameWords = SuggestionEngine.words(in: name)
        // over two minutes a sample word in the name is more likely a song title's ("Clap Your Hands")
        let long = (clues.duration ?? 0) >= 120
        let nameSample = saysSample(nameWords)
        let strongSample = saysSample(SuggestionEngine.words(in: clues.folders)) || (nameSample && !long)
        // "Artist - Title (Original Mix)"
        let trackName = !Set(nameWords).isDisjoint(with: trackWords) || name.contains(" - ")
        let weakSample = !trackName && !long && (nameSample || nameWords.contains(where: weakSampleWords.contains))
        let hasArtist = !clues.artist.isEmpty, hasAlbum = !clues.album.isEmpty
        if hasArtist || hasAlbum {
            // a sample pack's files can carry the pack's name as album and its maker as artist; but a tagged
            // "03 - Daft Punk - Revolution 909" is a track
            if (strongSample || weakSample) && !trackName { return Guess(role: .sample, confidence: 0.6, source: "names") }
            let base = hasArtist && hasAlbum ? 0.85 : 0.7
            return Guess(role: .track, confidence: clues.genre.isEmpty ? base : base + 0.05, source: "file tags")
        }
        if strongSample { return Guess(role: .sample, confidence: 0.75, source: "names") }
        if trackName { return Guess(role: .track, confidence: 0.7, source: "names") }
        if weakSample { return Guess(role: .sample, confidence: 0.65, source: "names") }
        if !clues.genre.isEmpty { return Guess(role: .track, confidence: 0.6, source: "file tags") }
        guard let duration = clues.duration else { return Guess(role: .sample, confidence: 0.5, source: "length") }
        return Guess(role: duration >= 90 ? .track : .sample, confidence: 0.5, source: "length")
    }
}
