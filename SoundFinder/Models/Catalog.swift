import Foundation

// The "freedom" model: which automations run (globally and per scanned folder), what the app proposes
// and the user has not decided yet, and the log of what was done.

/// Something the app can do on its own. Each one can be switched on or off for the whole app, and
/// overridden for a single scanned folder.
nonisolated enum Automation: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Audio analysis: loudness, peaks, brightness, waveform previews and what Find Similar compares (all one read).
    case analysis
    /// Listen to each sound and propose Music when it is (Apple's sound classifier, on this Mac).
    case detectMusic
    /// For sounds of type Music: tempo, key, whether a lossless file really is, faults, duplicates.
    case analyzeMusic
    /// Propose a type (Foley/Field, Sound design, Music) from folder and file names.
    case suggestKind
    /// Propose tags from the names of the folders a sound is in.
    case suggestTags
    /// Propose a category when a file name starts with a UCS CatID or a short code in capitals ("ESM_").
    case suggestCategories
    /// Scan the folder by itself when files are added or changed.
    case watchFolder

    var id: String { rawValue }

    /// Used when neither the folder nor the app's settings say otherwise.
    var builtInDefault: Bool {
        switch self {
        case .analysis, .suggestKind, .suggestCategories: return true
        case .detectMusic, .analyzeMusic, .suggestTags, .watchFolder: return false
        }
    }

    var title: String {
        switch self {
        case .analysis: return String(localized: "Analyze audio (loudness, peaks, brightness, waveform previews, Find Similar)")
        case .detectMusic: return String(localized: "Listen for music and propose the Music type")
        case .analyzeMusic: return String(localized: "Analyze Music: tempo, key, lossless check, faults, duplicates")
        case .suggestKind: return String(localized: "Suggest a type (Foley/Field, Sound design, Music)")
        case .suggestTags: return String(localized: "Suggest tags from folder names")
        case .suggestCategories: return String(localized: "Suggest categories from file names (a UCS CatID, or a code like ESM_)")
        case .watchFolder: return String(localized: "Watch the folder for new files")
        }
    }
}

/// How much SoundFinder does by itself, chosen at first launch and changeable in Settings (for the app and for
/// each scanned folder). Watching folders is apart: it is about files arriving, not about analysis.
nonisolated enum AutomationLevel: String, CaseIterable, Identifiable, Sendable {
    /// Only what the files say: name, format, length. No analysis, no proposals, no Review.
    case finderOnly
    /// Loudness, peaks, brightness, waveform previews and Find Similar (one read of each file), and proposals from
    /// names and folders (type, categories).
    case basic
    /// Also listens to each sound to propose Music, and analyses Music (tempo, key, quality, duplicates).
    case full

    var id: String { rawValue }

    var title: String {
        switch self {
        case .finderOnly: return String(localized: "Finder only")
        case .basic: return String(localized: "Basic analysis")
        case .full: return String(localized: "Full analysis")
        }
    }

    var detail: String {
        switch self {
        case .finderOnly: return String(localized: "Name, format and length, as in Finder. No analysis, no proposals, no Review.")
        case .basic: return String(localized: "Also reads each file once for loudness, peaks, brightness, waveform previews and Find Similar, and proposes type and category from names and folders.")
        case .full: return String(localized: "Also listens to each sound to propose Music, and analyses Music for tempo, key, losslessness, faults and duplicates.")
        }
    }

    /// The switch this level sets for an automation; nil leaves it as it is.
    func setting(for automation: Automation) -> Bool? {
        switch automation {
        case .analysis, .suggestKind, .suggestCategories: return self != .finderOnly
        case .detectMusic, .analyzeMusic: return self == .full
        case .suggestTags: return self == .finderOnly ? false : nil
        case .watchFolder: return nil
        }
    }

    /// The level these switches amount to, nil when they are a mix of the user's own.
    static func matching(_ isOn: (Automation) -> Bool) -> AutomationLevel? {
        allCases.first { level in
            Automation.allCases.allSatisfy { automation in level.setting(for: automation).map { $0 == isOn(automation) } ?? true }
        }
    }
}

/// A scanned folder's own choices: a missing key means "as in the app's settings".
nonisolated struct FolderSettings: Codable, Equatable, Sendable {
    var overrides: [Automation: Bool] = [:]

    init(overrides: [Automation: Bool] = [:]) { self.overrides = overrides }

    init(json: String) {
        let decoded = (try? JSONDecoder().decode([String: Bool].self, from: Data(json.utf8))) ?? [:]
        overrides = Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in
            Automation(rawValue: key).map { ($0, value) }
        })
    }

    var json: String {
        let plain = Dictionary(uniqueKeysWithValues: overrides.map { ($0.key.rawValue, $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(plain)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

/// A scanned folder, as the settings window lists it.
nonisolated struct LibraryRoot: Identifiable, Hashable, Sendable {
    let id: Int64
    let path: String
    var settings: FolderSettings
    var name: String { (path as NSString).lastPathComponent }

    static func == (a: LibraryRoot, b: LibraryRoot) -> Bool { a.id == b.id && a.path == b.path && a.settings == b.settings }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// What a sound is. One per sound; a sound may have none ("not classified"), and a folder's type passes to the
/// sounds inside that have none of their own. All four only classify, except Music, which gets checks of its own.
nonisolated enum SoundKind: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Existing sounds, recorded.
    case foley
    /// Made from scratch with a computer, a DAW or a synth.
    case design
    /// Started from a recording, then processed.
    case processed
    case music

    var id: String { rawValue }

    var title: String {
        switch self {
        case .foley: return String(localized: "Foley/Field")
        case .design: return String(localized: "Sound design")
        case .processed: return String(localized: "Processed")
        case .music: return String(localized: "Music")
        }
    }

    var detail: String {
        switch self {
        case .foley: return String(localized: "Recorded: foley, ambiences, field recordings")
        case .design: return String(localized: "Made from scratch with a computer, a DAW or a synth")
        case .processed: return String(localized: "Started from a recording, then processed")
        case .music: return String(localized: "Loops, one-shots, tracks, stems")
        }
    }

    /// SF Symbol of the type's icon.
    var symbol: String {
        switch self {
        case .foley: return "mic.fill"
        case .design: return "waveform.path"
        case .processed: return "slider.horizontal.3"
        case .music: return "music.note"
        }
    }

    /// Names used before schema v13 (an old log entry or rule may still hold them).
    static func storedValue(_ raw: String) -> String {
        switch raw {
        case "cinema": return SoundKind.foley.rawValue
        case "effects": return SoundKind.design.rawValue
        default: return raw
        }
    }

    init?(stored raw: String) {
        self.init(rawValue: Self.storedValue(raw))
    }
}

nonisolated enum SuggestionField: String, CaseIterable, Codable, Sendable {
    /// `role`: a Music sound is a track or a sample (`MusicRole`); `instrument`: what plays in a sample (`Instrument`).
    case kind, tag, category, role, instrument
    /// A Club track's details found online (`TrackInfo`); `cover` is a file name in the Covers folder.
    case genre, year, album, cover

    var title: String {
        switch self {
        case .kind: return String(localized: "Type")
        case .tag: return String(localized: "Tag")
        case .category: return String(localized: "Category")
        case .role: return String(localized: "Music")
        case .instrument: return String(localized: "Instrument")
        case .genre: return String(localized: "Genre")
        case .year: return String(localized: "Year")
        case .album: return String(localized: "Album")
        case .cover: return String(localized: "Cover")
        }
    }

    /// Filled in online for tracks that lack them.
    var isTrackInfo: Bool { [.genre, .year, .album, .cover].contains(self) }
}

nonisolated enum SuggestionStatus: Int, Sendable {
    case pending = 0, accepted = 1, rejected = 2
}

/// One proposal for one sound, before it is stored.
nonisolated struct NewSuggestion: Hashable, Sendable {
    let soundID: Int64
    let field: SuggestionField
    let value: String
    let confidence: Double
    let source: String
    let sourceVersion: Int
}

/// Pending proposals with the same field and value, decided together ("Type = Musical, 2 340 sounds").
nonisolated struct SuggestionGroup: Identifiable, Hashable, Sendable {
    let field: SuggestionField
    let value: String
    let count: Int
    let averageConfidence: Double
    let minimumConfidence: Double
    let sources: String

    var id: String { field.rawValue + "|" + value }
}

/// What reverses a logged operation.
nonisolated enum UndoAction: Codable, Equatable, Sendable {
    /// Remove the tag from these sounds (they did not have it before).
    case removeTag(name: String, soundIDs: [Int64])
    /// Give the tag back to these sounds.
    case addTag(name: String, soundIDs: [Int64])
    /// Put the previous type back on each sound.
    case setKinds([Int64: String])
    /// Put the previous track or sample decision back on each sound ('' = none).
    case setRoles([Int64: String])
    /// Put the previous instrument back on each sound: "decided|proposed" ('' each when none).
    case setInstruments([Int64: String])
    case unassignCategory(code: String, soundIDs: [Int64])
    case assignCategory(code: String, soundIDs: [Int64])
    /// Put the previous star state back.
    case setStarred([Int64: Bool])
    /// Put the previous hidden state back.
    case setHidden([Int64: Bool])
    /// Turn accepted or rejected proposals back into pending ones (after reverting what accepting did).
    case reopenSuggestions(ids: [Int64], then: [UndoAction])
    /// Put the previous rating (0...5) back.
    case setRatings([Int64: Int])
    /// Put the previous colour label (0 = none) back.
    case setLabels([Int64: Int])
    /// Several changes made in one go.
    case group([UndoAction])
    /// Put a folder's previous type back ('' = none).
    case setFolderKind(rootID: Int64, path: String, kind: String)
    /// Put the titles back (a renaming in SoundFinder only).
    case setTitles([Int64: TitleBefore])
    /// Give the files their earlier paths back (a renaming on disk).
    case renameFiles([Int64: String])
    /// Put back the tempo and key set by hand before (nil: none).
    case setTempoAndKey(soundID: Int64, bpm: Double?, key: String?)
    /// Put back the edit before ('' = none).
    case setEdit(soundID: Int64, recipe: String)
    /// Put back the album, genre, year and cover before (and whether the details were edited).
    case setTrackInfo([Int64: TrackInfoBefore])
}

/// A track's details before a proposal found online was accepted.
nonisolated struct TrackInfoBefore: Codable, Equatable, Sendable {
    var album: String
    var genre: String
    var year: Int?
    var cover: String
    var edited: Bool
}

/// One line of the operations log.
nonisolated struct OperationEntry: Identifiable, Hashable, Sendable {
    let id: Int64
    let date: Date
    let kind: String
    let summary: String
    let isError: Bool
    let canUndo: Bool
    let isUndone: Bool
}
