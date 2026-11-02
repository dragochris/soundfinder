import Foundation

/// Cheap, local proposals made from names alone (no audio is read): a type from folder and file names,
/// tags from folder names, a category from the start of a file name (a UCS CatID, or a short code in capitals
/// such as "ESM_" or "FF_"). Processed has no clues: a name rarely says a sound was processed. They only become
/// suggestions; nothing is applied without the user.
nonisolated enum SuggestionEngine {
    /// Stored with each proposal, so a better version of these rules can tell which ones it made.
    static let version = 2

    /// What the proposals are made from: one sound's name, folders and length.
    struct Item: Sendable {
        let soundID: Int64
        let fileName: String
        /// Relative to the scanned folder, "Pack/Rain/Heavy".
        let folders: String
        let duration: Double?
    }

    // MARK: - Type

    /// Words that point to each type. Matched as whole words (or word starts) in folder and file names.
    static let clues: [SoundKind: [String]] = [
        .music: [
            "loop", "loops", "bpm", "oneshot", "oneshots", "drum", "drums", "kick", "kicks", "snare", "snares", "hat",
            "hats", "hihat", "hihats", "clap", "claps", "perc", "percussion", "bass", "synth", "synths", "chord", "chords",
            "melody", "melodies", "vocal", "vocals", "vox", "stem", "stems", "track", "tracks", "song", "beat", "beats",
            "pad", "pads", "lead", "leads", "arp", "808", "909", "piano", "guitar", "keys", "music", "musical", "midi",
        ],
        .foley: [
            "amb", "ambience", "ambiences", "ambiance", "ambient", "atmos", "atmosphere", "atmospheres", "roomtone",
            "foley", "field", "recording", "recordings", "nature", "city", "traffic", "crowd", "walla", "birds", "rain",
            "wind", "forest", "interior", "exterior", "int", "ext", "footsteps", "steps", "cloth", "props", "room",
            "street", "ocean", "sea", "river", "water", "insects", "night", "day", "urban", "rural", "location",
        ],
        .design: [
            "whoosh", "whooshes", "impact", "impacts", "hit", "hits", "riser", "risers", "drone", "drones", "glitch",
            "glitches", "braam", "transition", "transitions", "swoosh", "sweep", "sweeps", "designed", "design", "ui",
            "interface", "magic", "spell", "scifi", "laser", "lasers", "explosion", "explosions", "boom", "booms",
            "trailer", "stinger", "stingers", "texture", "textures", "swell", "swells", "downer", "uplifter", "fx", "sfx",
            "creature", "monster", "robot", "weapon", "weapons", "gun", "guns",
        ],
    ]

    /// Splits "Heavy_Rain-Loop 120BPM" into lowercased words: heavy, rain, loop, 120bpm, 120, bpm.
    static func words(in text: String) -> [String] {
        var spaced = ""
        var previous: Character = " "
        for character in text {
            // camelCase and letters next to digits become separate words too
            if (character.isUppercase && previous.isLowercase) || (character.isLetter && previous.isNumber)
                || (character.isNumber && previous.isLetter) {
                spaced.append(" ")
            }
            spaced.append(character.isLetter || character.isNumber ? character : " ")
            previous = character
        }
        return spaced.lowercased().split(separator: " ").map(String.init)
    }

    /// The proposed type with its confidence (0...1), or nil when the names say nothing clear.
    static func kind(for item: Item) -> (kind: SoundKind, confidence: Double)? {
        let folderWords = words(in: item.folders)
        let fileWords = words(in: (item.fileName as NSString).deletingPathExtension)
        var scores: [SoundKind: Double] = [:]
        for (kind, list) in clues {
            let set = Set(list)
            scores[kind] = Double(folderWords.filter(set.contains).count) * 1.0
                + Double(fileWords.filter(set.contains).count) * 0.6
        }
        // A tempo ("120 bpm") in the name is a strong musical clue; a key ("_Cmin_") a weaker one,
        // since a lone letter can also be a take ("Door_A").
        if fileWords.contains("bpm") { scores[.music, default: 0] += 1.2 }
        let stem = (item.fileName as NSString).deletingPathExtension
        if stem.range(of: #"[ _-][A-G](#|b)?(m|min|maj|minor|major)?([ _-]|$)"#, options: .regularExpression) != nil {
            scores[.music, default: 0] += 0.8
        }
        if let duration = item.duration, duration > 60 { scores[.foley, default: 0] += 0.4 }   // long ambiences

        let ranked = scores.sorted { $0.value > $1.value }
        guard let best = ranked.first, best.value >= 1 else { return nil }
        let second = ranked.dropFirst().first?.value ?? 0
        guard best.value > second else { return nil }   // a tie says nothing
        let confidence = min(0.95, 0.45 + 0.5 * (best.value - second) / (best.value + 1))
        return (best.key, confidence)
    }

    // MARK: - Tags

    /// Folder names that are only containers ("Audio", "SFX", "Vol 2", "01").
    static let genericFolderWords: Set<String> = [
        "audio", "sound", "sounds", "sfx", "fx", "samples", "sample", "files", "wav", "wavs", "mp3", "aiff", "flac",
        "vol", "volume", "pack", "library", "libraries", "collection", "misc", "various", "other", "new", "old",
        "final", "export", "exports", "bounce", "bounces", "render", "renders", "edit", "edits", "the", "and", "of",
    ]

    /// One tag per meaningful folder name, below the library folder (the library itself is already searchable).
    static func tags(for item: Item) -> [String] {
        let parts = item.folders.split(separator: "/").map(String.init).dropFirst()
        var result: [String] = []
        for part in parts {
            let meaningful = words(in: part).filter {
                !genericFolderWords.contains($0) && $0.count > 2 && Int($0) == nil
            }
            guard !meaningful.isEmpty else { continue }
            let tag = part.trimmingCharacters(in: .whitespaces)
            if tag.count <= 40, !result.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                result.append(tag)
            }
        }
        return result
    }

    // MARK: - Categories

    /// A code in capitals before the first underscore: "ESM_Door slam.wav" -> "ESM". Two to six letters or digits,
    /// at least one letter, so "Rain_heavy_01.wav" or "01_take.wav" give nothing.
    static func prefixCode(inFileName fileName: String) -> String? {
        guard let underscore = fileName.firstIndex(of: "_") else { return nil }
        let code = fileName[..<underscore]
        guard (2...6).contains(code.count),
              code.allSatisfy({ ($0.isUppercase && $0.isASCII) || ($0.isNumber && $0.isASCII) }),
              code.contains(where: \.isLetter) else { return nil }
        return String(code)
    }

    // MARK: - All together

    /// Proposals for these sounds, honouring which kinds of proposals are switched on.
    static func proposals(
        for items: [Item], kinds: Bool, tags: Bool, categories: Bool, ucs: [String: UCSCategories.Entry]
    ) -> [NewSuggestion] {
        var result: [NewSuggestion] = []
        for item in items {
            if kinds, let guess = kind(for: item) {
                result.append(NewSuggestion(
                    soundID: item.soundID, field: .kind, value: guess.kind.rawValue, confidence: guess.confidence,
                    source: "names", sourceVersion: version))
            }
            if tags {
                for tag in Self.tags(for: item) {
                    result.append(NewSuggestion(
                        soundID: item.soundID, field: .tag, value: tag, confidence: 0.6,
                        source: "folder-names", sourceVersion: version))
                }
            }
            if categories {
                if !ucs.isEmpty, let catID = UCSCategories.catID(inFileName: item.fileName, entries: ucs) {
                    result.append(NewSuggestion(
                        soundID: item.soundID, field: .category, value: catID, confidence: 0.95,
                        source: "ucs-filename", sourceVersion: version))
                } else if let code = prefixCode(inFileName: item.fileName) {
                    result.append(NewSuggestion(
                        soundID: item.soundID, field: .category, value: code, confidence: 0.9,
                        source: "name-prefix", sourceVersion: version))
                }
            }
        }
        return result
    }

    // MARK: - What Review learnt

    /// Confidence of a proposal that repeats a decision the user made for the same folder or prefix.
    static let learnedConfidence = 0.95

    /// Follows the user's decisions in Review: where a value was said no to (in a folder, or for a prefix) it is not
    /// proposed again; where one was said yes to it is proposed for every sound there, sure, and for a type it
    /// replaces the other types the names suggested. Only for the fields that are switched on.
    static func applying(
        _ rules: [ReviewRule], to proposals: [NewSuggestion], items: [Item], rootID: Int64, fields: Set<SuggestionField>
    ) -> [NewSuggestion] {
        guard !rules.isEmpty else { return proposals }
        let active = rules.filter { fields.contains($0.field) }
        var byItem = Dictionary(grouping: proposals, by: \.soundID)
        for item in items {
            let covering = active.filter { $0.covers(rootID: rootID, folders: item.folders, fileName: item.fileName) }
            guard !covering.isEmpty else { continue }
            var list = byItem[item.soundID] ?? []
            for rule in covering where !rule.accepted {
                list.removeAll { $0.field == rule.field && $0.value.caseInsensitiveCompare(rule.value) == .orderedSame }
            }
            for rule in covering where rule.accepted {
                if rule.field == .kind { list.removeAll { $0.field == .kind && $0.value != rule.value } }
                list.removeAll { $0.field == rule.field && $0.value.caseInsensitiveCompare(rule.value) == .orderedSame }
                list.append(NewSuggestion(
                    soundID: item.soundID, field: rule.field, value: rule.value, confidence: learnedConfidence,
                    source: "learned", sourceVersion: version))
            }
            byItem[item.soundID] = list
        }
        return byItem.values.flatMap { $0 }
    }
}
