import Foundation

// Organising without imposing: hierarchical tags, smart collections built from rules, facets.

/// Tag names with "/" form a tree: "Ambience/Rain/Heavy" is inside "Ambience/Rain", inside "Ambience".
nonisolated enum TagPath {
    /// "Ambience / Rain /" -> "Ambience/Rain": no empty parts, no spaces around the separators.
    static func normalized(_ name: String) -> String {
        name.split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "/")
    }

    /// "A/B/C" -> ["A", "A/B"].
    static func ancestors(of name: String) -> [String] {
        let parts = name.split(separator: "/").map(String.init)
        guard parts.count > 1 else { return [] }
        return (1..<parts.count).map { parts[0..<$0].joined(separator: "/") }
    }

    static func parent(of name: String) -> String? { ancestors(of: name).last }

    /// The last part, as the sidebar shows it.
    static func leaf(of name: String) -> String {
        name.split(separator: "/").last.map(String.init) ?? name
    }

    /// True when `name` is `ancestor` itself or inside it (case-insensitive, as tag names are).
    static func isWithin(_ name: String, _ ancestor: String) -> Bool {
        let name = name.lowercased(), ancestor = ancestor.lowercased()
        return name == ancestor || name.hasPrefix(ancestor + "/")
    }
}

/// A tag in the sidebar tree. `count` covers the tag and everything inside it.
nonisolated struct TagNode: Identifiable, Hashable, Sendable {
    let tag: Tag
    var children: [TagNode]?

    var id: Int64 { tag.id }
    var title: String { TagPath.leaf(of: tag.name) }

    /// Builds the tree from flat tags (parents are expected to exist; orphans become top-level nodes).
    static func tree(_ tags: [Tag]) -> [TagNode] {
        let byLowerName = Dictionary(tags.map { ($0.name.lowercased(), $0) }, uniquingKeysWith: { first, _ in first })
        var childrenOf: [String: [Tag]] = [:]
        var roots: [Tag] = []
        for tag in tags {
            if let parent = TagPath.parent(of: tag.name), byLowerName[parent.lowercased()] != nil {
                childrenOf[parent.lowercased(), default: []].append(tag)
            } else {
                roots.append(tag)
            }
        }
        func node(_ tag: Tag) -> TagNode {
            let kids = (childrenOf[tag.name.lowercased()] ?? [])
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                .map(node)
            return TagNode(tag: tag, children: kids.isEmpty ? nil : kids)
        }
        return roots.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.map(node)
    }
}

// MARK: - Smart collections

/// What a rule looks at.
nonisolated enum RuleField: String, CaseIterable, Codable, Identifiable, Sendable {
    case name, folder, duration, loudness, truePeak, loudnessRange, brightness
    case format, sampleRate, bitDepth, channels, kind, tag, label, rating, starred
    case source, licence, microphone, location, licenceExpired, missing, addedWithin, fileSize, bpm, musicalKey, uses
    case artist, album, genre, year, instrument, scene, take

    var id: String { rawValue }

    enum ValueType { case number, text, choice, flag }

    var valueType: ValueType {
        switch self {
        case .name, .folder, .tag, .source, .licence, .microphone, .location, .artist, .album, .genre, .scene, .take: return .text
        case .duration, .loudness, .truePeak, .loudnessRange, .brightness, .sampleRate, .bitDepth,
             .rating, .addedWithin, .fileSize, .bpm, .uses, .year: return .number
        case .format, .channels, .kind, .label, .musicalKey, .instrument: return .choice
        case .starred, .missing, .licenceExpired: return .flag
        }
    }

    var title: String {
        switch self {
        case .name: return String(localized: "Name")
        case .folder: return String(localized: "Folder")
        case .duration: return String(localized: "Duration")
        case .loudness: return String(localized: "Loudness")
        case .truePeak: return String(localized: "True peak")
        case .loudnessRange: return String(localized: "Loudness range")
        case .brightness: return String(localized: "Brightness")
        case .format: return String(localized: "Format")
        case .sampleRate: return String(localized: "Sample rate")
        case .bitDepth: return String(localized: "Bit depth")
        case .channels: return String(localized: "Channels")
        case .kind: return String(localized: "Type")
        case .tag: return String(localized: "Tag")
        case .label: return String(localized: "Color label")
        case .rating: return String(localized: "Rating")
        case .starred: return String(localized: "Starred")
        case .source: return String(localized: "Source")
        case .licence: return String(localized: "Licence")
        case .microphone: return String(localized: "Microphone")
        case .location: return String(localized: "Location")
        case .licenceExpired: return String(localized: "Licence expired")
        case .missing: return String(localized: "File missing")
        case .addedWithin: return String(localized: "Added in the last")
        case .fileSize: return String(localized: "File size")
        case .bpm: return String(localized: "BPM")
        case .musicalKey: return String(localized: "Key")
        case .uses: return String(localized: "Uses")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .genre: return String(localized: "Genre")
        case .year: return String(localized: "Year")
        case .instrument: return String(localized: "Instrument")
        case .scene: return String(localized: "Scene")
        case .take: return String(localized: "Take")
        }
    }

    /// Unit shown after the number.
    var unit: String {
        switch self {
        case .duration: return "s"
        case .loudness: return "LUFS"
        case .truePeak: return "dBTP"
        case .loudnessRange: return "LU"
        case .brightness: return "Hz"
        case .sampleRate: return "kHz"
        case .bitDepth: return "bit"
        case .rating: return "★"
        case .addedWithin: return "days"
        case .fileSize: return "MB"
        default: return ""
        }
    }

    var operators: [RuleOperator] {
        switch valueType {
        case .text: return self == .tag ? [.has, .hasNot] : [.contains, .notContains, .equals]
        case .number: return self == .addedWithin ? [.lessThan] : [.lessThan, .greaterThan, .between, .equals]
        case .choice: return [.equals, .notEquals]
        case .flag: return [.isTrue, .isFalse]
        }
    }

    /// The values a choice can take (stored value, title).
    var choices: [(value: String, title: String)] {
        switch self {
        case .format: return ["wav", "aif", "aiff", "flac", "mp3", "m4a", "caf", "ogg"].map { ($0, $0.uppercased()) }
        case .channels: return [("1", "Mono"), ("2", "Stereo"), ("4", "Quad"), ("6", "5.1"), ("8", "7.1")]
        case .kind: return [("", "Not classified")] + SoundKind.allCases.map { ($0.rawValue, $0.title) }
        case .instrument: return Instrument.allCases.map { ($0.rawValue, $0.title) }
        case .label: return [("0", "No label")] + ColorLabel.allCases.map { (String($0.rawValue), $0.title) }
        case .musicalKey:
            return ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"].flatMap { root in
                [root, root + "m"].map { key in
                    let info = MusicInfo(key: key)
                    return (key, "\(info.keyName ?? key) (\(info.camelot ?? ""))")
                }
            }
        default: return []
        }
    }
}

nonisolated enum RuleOperator: String, CaseIterable, Codable, Sendable {
    case lessThan, greaterThan, between, equals, notEquals, contains, notContains, has, hasNot, isTrue, isFalse

    func title(for field: RuleField) -> String {
        switch self {
        case .lessThan: return field == .addedWithin ? "" : String(localized: "is less than")
        case .greaterThan: return String(localized: "is more than")
        case .between: return String(localized: "is between")
        case .equals: return String(localized: "is")
        case .notEquals: return String(localized: "is not")
        case .contains: return String(localized: "contains")
        case .notContains: return String(localized: "does not contain")
        case .has: return String(localized: "includes")
        case .hasNot: return String(localized: "does not include")
        case .isTrue: return String(localized: "yes")
        case .isFalse: return String(localized: "no")
        }
    }
}

nonisolated struct CollectionRule: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var field: RuleField
    var op: RuleOperator
    var value: String = ""
    /// Upper bound of `between`.
    var value2: String = ""

    init(field: RuleField, op: RuleOperator? = nil, value: String = "", value2: String = "") {
        self.field = field
        self.op = op ?? field.operators[0]
        self.value = value.isEmpty ? (field.choices.first?.value ?? "") : value
        self.value2 = value2
    }

    /// Number typed by the user ("−23", "-23,5").
    static func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "−", with: "-")
            .trimmingCharacters(in: .whitespaces))
    }
}

/// A smart collection's rules: every one must hold, or any one of them.
nonisolated struct CollectionRules: Codable, Hashable, Sendable {
    var matchAll = true
    var rules: [CollectionRule] = []

    var json: String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    init(matchAll: Bool = true, rules: [CollectionRule] = []) {
        self.matchAll = matchAll
        self.rules = rules
    }

    init(json: String) {
        self = (try? JSONDecoder().decode(CollectionRules.self, from: Data(json.utf8))) ?? CollectionRules()
    }
}


// MARK: - Facets

/// A narrowing picked in the filter bar, applied to the loaded results.
nonisolated enum Facet: String, CaseIterable, Identifiable, Sendable {
    case format, sampleRate, bitDepth, channels, kind, label, rating
    /// Club's column browser.
    case genre, artist, album
    /// Studio's column browser.
    case instrument, shape, pack

    var id: String { rawValue }

    /// The facets of the filter bar.
    static let filterBar: [Facet] = [.format, .sampleRate, .bitDepth, .channels, .kind, .label, .rating]
    /// The columns of a room's browser, from the widest choice to the narrowest (none outside Club and Studio).
    static func browser(for room: Room) -> [Facet] {
        switch room {
        case .club: return [.genre, .artist, .album]
        case .studio: return [.instrument, .shape, .pack]
        default: return []
        }
    }

    var title: String {
        switch self {
        case .format: return String(localized: "Format")
        case .sampleRate: return String(localized: "Sample Rate")
        case .bitDepth: return String(localized: "Bit Depth")
        case .channels: return String(localized: "Channels")
        case .kind: return String(localized: "Type")
        case .label: return String(localized: "Label")
        case .rating: return String(localized: "Rating")
        case .genre: return String(localized: "Genre")
        case .artist: return String(localized: "Artist")
        case .album: return String(localized: "Album")
        case .instrument: return String(localized: "Instrument")
        case .shape: return String(localized: "Loop or One-Shot")
        case .pack: return String(localized: "Pack")
        }
    }

    /// The facet value of a sound, as a stable key ("" = not known / not set).
    func key(of sound: Sound) -> String {
        switch self {
        case .format: return sound.format.lowercased()
        case .sampleRate: return sound.sampleRate.map { String(Int($0)) } ?? ""
        case .bitDepth: return sound.bitDepth.map(String.init) ?? ""
        case .channels: return sound.channels.map(String.init) ?? ""
        case .kind: return sound.kind?.rawValue ?? ""
        case .label: return sound.label.map { String($0.rawValue) } ?? ""
        case .rating: return String(sound.rating)
        case .genre: return sound.genre
        case .artist: return sound.artist
        case .album: return sound.album
        case .instrument: return sound.instrument?.rawValue ?? ""
        case .shape: return sound.shape?.rawValue ?? ""
        case .pack: return sound.pack
        }
    }

    func title(for key: String) -> String {
        guard !key.isEmpty else {
            switch self {
            case .kind: return String(localized: "Not classified")
            case .label: return String(localized: "No label")
            default: return String(localized: "Unknown")
            }
        }
        switch self {
        case .format: return key.uppercased()
        case .sampleRate: return String(localized: "\(AudioFormatText.kilohertz(Double(key) ?? 0)) kHz")
        case .bitDepth: return String(localized: "\(key) bit")
        case .channels: return AudioFormatText.channels(Int(key))
        case .kind: return SoundKind(stored: key)?.title ?? key
        case .label: return Int(key).flatMap(ColorLabel.init(rawValue:))?.title ?? key
        case .rating: return key == "0" ? String(localized: "Not rated") : String(repeating: "★", count: Int(key) ?? 0)
        case .genre, .artist, .album, .pack: return key
        case .instrument: return Instrument(rawValue: key)?.title ?? key
        case .shape: return key == SampleShape.loop.rawValue ? SampleShape.loop.title : SampleShape.oneShot.title
        }
    }

    /// Order of the values in the menu.
    func sortKey(_ key: String) -> Double {
        switch self {
        case .format, .kind: return 0
        case .genre, .artist, .album, .pack, .shape: return key.isEmpty ? 1 : 0   // "Unknown" last
        case .instrument: return key.isEmpty ? 99 : Double(Instrument.allCases.firstIndex { $0.rawValue == key } ?? 98)
        default: return Double(key) ?? -1
        }
    }
}

/// One value of a facet and how many sounds have it.
nonisolated struct FacetCount: Hashable, Sendable {
    let key: String
    let count: Int
}

/// Counts of each value of each facet, and which ones are picked.
nonisolated struct FacetSelection: Hashable, Sendable {
    var picked: [Facet: Set<String>] = [:]

    var isEmpty: Bool { picked.values.allSatisfy(\.isEmpty) }

    func matches(_ sound: Sound, except skipped: Facet? = nil) -> Bool {
        for (facet, keys) in picked where facet != skipped && !keys.isEmpty {
            if !keys.contains(facet.key(of: sound)) { return false }
        }
        return true
    }

    /// For each facet, how many of `sounds` have each value once the other facets are applied.
    static func counts(_ sounds: [Sound], selection: FacetSelection) -> [Facet: [(key: String, count: Int)]] {
        var result: [Facet: [(key: String, count: Int)]] = [:]
        for facet in Facet.allCases {
            var counts: [String: Int] = [:]
            for sound in sounds where selection.matches(sound, except: facet) {
                counts[facet.key(of: sound), default: 0] += 1
            }
            result[facet] = counts.map { (key: $0.key, count: $0.value) }.sorted {
                let a = facet.sortKey($0.key), b = facet.sortKey($1.key)
                return a == b ? $0.key.localizedStandardCompare($1.key) == .orderedAscending : a < b
            }
        }
        return result
    }
}
