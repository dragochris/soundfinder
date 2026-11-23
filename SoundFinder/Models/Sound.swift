import Foundation

/// A single audio file known to the library.
nonisolated struct Sound: Identifiable, Hashable, Sendable {
    let id: Int64
    let path: String
    let fileName: String
    let format: String
    let duration: Double?
    let addedAt: Date
    /// First folder under the scanned root (the root's own name for loose files).
    let library: String
    /// Folder path relative to the scanned root.
    let folders: String
    var starred: Bool
    var title = ""
    var description = ""
    var designer = ""
    var keywords = ""
    var metadataEdited = false
    /// The file is no longer where it was last seen. The row, with all its tags, stars and
    /// playlists, is kept until the file turns up again or the user relocates or removes it.
    var missing = false
    var sampleRate: Double?
    var channels: Int?
    /// Bits per sample of PCM files; nil for lossy formats or when the file does not say.
    var bitDepth: Int?
    var fileSize: Int64 = 0
    var modified = Date(timeIntervalSince1970: 0)
    /// The scanned folder this sound belongs to.
    var rootID: Int64 = 0
    /// Foley/Field, Sound design, Processed or Music; nil = not classified.
    var kind: SoundKind?
    /// The type comes from the folder (the sound has none of its own).
    var kindInherited = false
    /// The type is to be looked at again (the old "Effects" became Sound design).
    var kindToReview = false
    /// 0 (not rated) ... 5.
    var rating = 0
    var label: ColorLabel?
    /// Where it comes from and how it was recorded (read from iXML/BWF, editable).
    var info = RecordingInfo()
    /// Loudness and level, once the analysis has run.
    var analysis: SoundLevels?
    /// Content fingerprint ("" until computed); keys the preview cache.
    var fingerprint = ""
    /// Tempo, key, losslessness and faults, once a sound of type Music has been analysed.
    var music: MusicInfo?
    /// How many times it was handed to another application (Open in, dragged out) or exported, and when last.
    var uses = 0
    var lastUsed: Date?
    /// Music tags read from the file (Club's collection).
    var artist = ""
    var album = ""
    var genre = ""
    var year: Int?
    /// Cinema: scene and take of a recording from the set.
    var scene = ""
    var take = ""
    /// Studio: what plays in it, decided or proposed (`instrumentDecided` tells which).
    var instrument: Instrument?
    var instrumentDecided = false
    /// What the file says about looping.
    var loopHint = MusicRole.LoopHint.none
    /// A cover kept by SoundFinder (a file name in the Covers folder), shown instead of the file's own; '' = none.
    var cover = ""

    /// Studio: a loop or a one-shot (nil when nothing says).
    var shape: SampleShape? { SampleShape.of(loopHint: loopHint, fileName: fileName, folders: folders, duration: duration) }
    /// Studio: the sample pack it comes from.
    var pack: String { Pack.name(folders: folders, library: library) }

    var url: URL { URL(fileURLWithPath: path) }
    /// The title when one is set, otherwise the file name.
    var displayName: String { title.isEmpty ? fileName : title }
    /// What the Name column shows: the title, or the file name without its extension (the Format column has it).
    var listName: String { title.isEmpty ? ListText.nameWithoutExtension(fileName) : title }
    /// Non-optional duration so table columns can sort on it.
    var durationSeconds: Double { duration ?? 0 }

    /// "96 kHz · 24 bit"; just the rate when the bit depth is unknown, empty when nothing is known.
    var sampleFormat: String { AudioFormatText.sampleFormat(sampleRate: sampleRate, bitDepth: bitDepth) }
    /// "96 · 24": the list's Sample Format column (units are in the tooltip, `sampleFormat`).
    var sampleFormatShort: String { ListText.sampleFormat(sampleRate: sampleRate, bitDepth: bitDepth) }
    /// "Mono", "Stereo", "5.1"…
    var channelLabel: String { AudioFormatText.channels(channels) }
    /// Finder-style "3.2 MB".
    var sizeText: String { ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file) }
    /// Sort keys for the table (a nil sorts first).
    var sampleFormatSort: Double { (sampleRate ?? 0) * 100 + Double(bitDepth ?? 0) }
    var channelCount: Int { channels ?? 0 }
    var kindTitle: String { kind?.title ?? "" }
    /// Sort keys: sounds not analysed (or silent) sort first.
    var loudnessSort: Double { analysis?.loudness ?? -1_000 }
    var bpmSort: Double { music?.bpm ?? -1 }
    /// Around the Camelot wheel: 1A, 1B, 2A…
    var keySort: Int {
        guard let camelot = music?.camelot, let number = Int(camelot.dropLast()) else { return 99 }
        return number * 2 + (camelot.hasSuffix("B") ? 1 : 0)
    }
    /// More problems sort later; not analysed last.
    var qualitySort: Int {
        guard let music else { return 99 }
        var issues = music.faults.count
        if case .suspect = music.losslessness(format: format, sampleRate: sampleRate, bitDepth: bitDepth) { issues += 1 }
        return issues
    }

    /// "Genuine lossless", "From a lossy file? (16 kHz)", "Lossy", then the faults ("Clipping (12)").
    var qualityText: String {
        guard let music else { return "" }
        var parts: [String]
        switch music.losslessness(format: format, sampleRate: sampleRate, bitDepth: bitDepth) {
        case .genuine: parts = [String(localized: "Lossless")]
        case .suspect(let cutoff): parts = [String(format: String(localized: "From a lossy file? (%.1f kHz)"), cutoff / 1_000)]
        case .lossyFormat: parts = [String(localized: "Lossy")]
        case .unknown: parts = []
        }
        parts += music.faults
        return parts.joined(separator: " · ")
    }
    var truePeakSort: Double { analysis?.truePeak ?? -1_000 }
    var loudnessRangeSort: Double { analysis?.loudnessRange ?? -1 }
    var crestSort: Double { analysis?.crest ?? -1 }
    var centroidSort: Double { analysis?.centroid ?? -1 }
    var recordedSort: Date { info.recordedAt ?? .distantPast }
    /// Channels with the exact layout when the analysis read one: "7.1.4 · 12 channels", "Mid/Side · 2 channels".
    /// The Channels column shows the short form; this goes in its tooltip and the player's readout.
    var channelDetail: String {
        guard let count = channels, count > 0 else { return "" }
        let layout = analysis?.layout ?? ""
        let name = layout.isEmpty ? channelLabel : layout
        return "\(name) · \(count) \(count == 1 ? "channel" : "channels")"
    }
}

/// What the loudness analysis found (`sound_analysis`).
nonisolated struct SoundLevels: Hashable, Sendable {
    /// Integrated LUFS; nil for silence.
    var loudness: Double?
    var loudnessRange: Double?
    var samplePeak: Double?
    var truePeak: Double?
    var rms: Double?
    /// Spectral centroid in Hz (how bright it is).
    var centroid: Double?
    var layout = ""

    var crest: Double? {
        guard let samplePeak, let rms, samplePeak > LoudnessMeter.silence, rms > LoudnessMeter.silence else { return nil }
        return samplePeak - rms
    }

    static func text(_ value: Double?, unit: String, digits: Int = 1) -> String {
        guard let value, value > LoudnessMeter.silence else { return value == nil ? "" : "-∞ \(unit)" }
        return String(format: "%.\(digits)f \(unit)", value)
    }
}

/// Where a sound comes from and how it was recorded.
nonisolated struct RecordingInfo: Hashable, Sendable {
    var source = ""
    var licence = ""
    var licenceExpires: Date?
    var microphone = ""
    var location = ""
    var latitude: Double?
    var longitude: Double?
    var recordedAt: Date?
    var gear = ""

    var isEmpty: Bool { self == RecordingInfo() }
    var hasCoordinates: Bool { latitude != nil && longitude != nil }
    /// True when the licence has an expiry date that has passed.
    func licenceExpired(at now: Date = Date()) -> Bool { licenceExpires.map { $0 < now } ?? false }
}

/// Finder's seven colour labels.
nonisolated enum ColorLabel: Int, CaseIterable, Identifiable, Codable, Sendable {
    case red = 1, orange, yellow, green, blue, purple, gray

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .red: return String(localized: "Red")
        case .orange: return String(localized: "Orange")
        case .yellow: return String(localized: "Yellow")
        case .green: return String(localized: "Green")
        case .blue: return String(localized: "Blue")
        case .purple: return String(localized: "Purple")
        case .gray: return String(localized: "Gray")
        }
    }
}

/// Text for sample rate, bit depth and channel count, shared by the table, the player and the dock.
nonisolated enum AudioFormatText {
    /// 44100 -> "44.1", 48000 -> "48", 22050 -> "22.05".
    static func kilohertz(_ rate: Double) -> String {
        var text = String(format: "%.2f", rate / 1000)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    static func sampleFormat(sampleRate: Double?, bitDepth: Int?) -> String {
        guard let sampleRate, sampleRate > 0 else { return "" }
        let rate = "\(kilohertz(sampleRate)) kHz"
        guard let bitDepth, bitDepth > 0 else { return rate }
        return "\(rate) · \(bitDepth) bit"
    }

    /// Compact "96|24", as in the player's readout.
    static func compact(sampleRate: Double?, bitDepth: Int?) -> String {
        guard let sampleRate, sampleRate > 0 else { return "" }
        guard let bitDepth, bitDepth > 0 else { return kilohertz(sampleRate) }
        return "\(kilohertz(sampleRate))|\(bitDepth)"
    }

    static func channels(_ count: Int?) -> String {
        switch count ?? 0 {
        case 0: return ""
        case 1: return String(localized: "Mono")
        case 2: return String(localized: "Stereo")
        case 4: return String(localized: "Quad")
        case 6: return "5.1"
        case 8: return "7.1"
        case let other: return String(localized: "\(other) ch")
        }
    }
}

/// A free-form label. `count` is how many sounds carry it (only filled by the tag list query).
nonisolated struct Tag: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    var count: Int = 0
}

/// UCS-style category: short code (e.g. "DOOR") plus a human label.
nonisolated struct SoundCategory: Identifiable, Hashable, Sendable {
    let id: Int64
    let code: String
    let label: String
    /// How many sounds have this category (only filled by the category list query).
    var count: Int = 0
}

/// A "library": the first folder under a scanned root, like a sound pack.
nonisolated struct LibraryInfo: Identifiable, Hashable, Sendable {
    let rootID: Int64
    let name: String
    let count: Int

    /// Stable key used to remember which libraries are switched off.
    var key: String { "\(rootID)|\(name)" }
    var id: String { key }
}

/// Which library and folder path a file belongs to, derived from its location under a root.
nonisolated enum LibraryPath {
    /// macOS spells a few system folders two ways (/tmp and /private/tmp, /var and /private/var);
    /// Foundation and the file enumerator do not always agree. Comparisons use the short form.
    static func normalized(_ path: String) -> String {
        for prefix in ["/private/var/", "/private/tmp/", "/private/etc/"] where path.hasPrefix(prefix) {
            return String(path.dropFirst("/private".count))
        }
        for exact in ["/private/var", "/private/tmp", "/private/etc"] where path == exact {
            return String(path.dropFirst("/private".count))
        }
        return path
    }

    /// True when `path` is inside the folder `root` (whatever spelling either uses).
    static func isInside(_ path: String, root: String) -> Bool {
        let root = normalized(root)
        return normalized(path).hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    static func parts(root: String, path: String) -> (library: String, folders: String) {
        let root = normalized(root)
        let path = normalized(path)
        let rootName = (root as NSString).lastPathComponent
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.hasPrefix(prefix) else { return (rootName, "") }
        let directories = path.dropFirst(prefix.count).split(separator: "/").dropLast().map(String.init)
        guard let first = directories.first else { return (rootName, "") }
        return (first, directories.joined(separator: "/"))
    }
}

/// Narrowing applied on top of the search text.
nonisolated struct SearchFilters: Sendable {
    var tagIDs: Set<Int64> = []
    var categoryIDs: Set<Int64> = []
    /// Keys of libraries that are switched off (see `LibraryInfo.key`).
    var disabledLibraries: Set<String> = []
    var starredOnly = false
    /// List only hidden ("removed") clips instead of the visible ones.
    var hiddenOnly = false
    /// List only sounds whose file is missing (hidden ones included).
    var missingOnly = false
    /// Only sounds inside this folder, subfolders included.
    var folder: FolderFilter?
    /// Only sounds added to the library since this moment.
    var addedAfter: Date?
    /// Only sounds a scan found changed or moved since this moment (Library Health).
    var changedAfter: Date?
    /// Only these sounds (a duplicates group).
    var soundIDs: Set<Int64>?
    /// Only sounds with this proposal pending ("show me what would get this tag").
    var pendingSuggestion: SuggestionKey?
    /// Only sounds in this list (put in by hand, or passing its rules when it is smart), in list order when
    /// there is no search text.
    var playlistID: Int64?
    /// Only sounds of this type.
    var kind: SoundKind?
    /// Only sounds that live in this room (nil, or Import: no narrowing).
    var room: Room?
    /// Only sounds with no type yet.
    var unclassifiedOnly = false
    /// Only sounds that pass these rules; with `playlistID`, the list's own sounds pass as well (a smart list).
    var rules: CollectionRules?
    /// Only the sounds of one import (Import's history).
    var importID: Int64?
}

/// One group of proposals: a field and the value proposed for it.
nonisolated struct SuggestionKey: Hashable, Sendable {
    let field: SuggestionField
    let value: String
}

/// A folder of a scanned root, as the path bar and the folder breadcrumbs name it.
nonisolated struct FolderFilter: Hashable, Sendable {
    let rootID: Int64
    /// Relative to the root; "" is the root itself.
    let path: String
}

/// A list: the sounds put in by hand and, when smart, every sound that passes its rules. `count` ignores hidden clips.
nonisolated struct PlaylistInfo: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    var count: Int
    var smart = false
    var rules = CollectionRules()
}

/// A saved combination of library checkboxes, tag/category filters and the starred switch.
/// Tags and categories are kept by name and code so a preset survives edits to their ids.
nonisolated struct FilterState: Codable, Hashable, Sendable {
    var disabledLibraries: [String] = []
    var tags: [String] = []
    var categories: [String] = []
    var starredOnly = false
}

nonisolated struct FilterPreset: Identifiable, Hashable, Sendable {
    let id: Int64
    let name: String
    let state: FilterState
}
