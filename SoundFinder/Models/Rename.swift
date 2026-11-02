import Foundation

/// A naming pattern for renaming many sounds at once: text with fields in braces, such as
/// "{category}_{name}_{n}" → "DOOR_Slam_01".
nonisolated struct RenamePattern: Equatable, Sendable {
    var template = "{name}"
    /// The first number {n} gives, and how many digits it has at least.
    var start = 1
    var digits = 2

    /// The fields a pattern can use, with what they mean.
    static let fields: [(token: String, title: String)] = [
        ("{name}", String(localized: "Current name")), ("{n}", String(localized: "Number")), ("{category}", String(localized: "First category")), ("{tag}", String(localized: "First tag")),
        ("{type}", String(localized: "Type")), ("{bpm}", String(localized: "BPM")), ("{key}", String(localized: "Key")), ("{duration}", String(localized: "Duration (s)")),
        ("{channels}", String(localized: "Channels")), ("{date}", String(localized: "Date added")), ("{library}", String(localized: "Library")), ("{folder}", String(localized: "Folder")),
    ]

    private static let dateFormat: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// The new name (without extension) of the `index`-th sound (0 based). Fields with nothing to say are dropped
    /// together with the separator before them, so "{name}_{bpm}" stays "Door" for a sound without a tempo.
    func name(for sound: Sound, index: Int, categories: [String], tags: [String]) -> String {
        let number = String(start + index)
        let values: [String: String] = [
            "{name}": ListText.nameWithoutExtension(sound.listName),
            "{n}": String(repeating: "0", count: max(digits - number.count, 0)) + number,
            "{category}": categories.first ?? "",
            "{tag}": (tags.first ?? "").replacingOccurrences(of: "/", with: "-"),
            "{type}": sound.kind?.title.replacingOccurrences(of: "/", with: "-") ?? "",
            "{bpm}": sound.music?.bpm.map { $0 == $0.rounded() ? String(Int($0)) : String(format: "%.1f", $0) } ?? "",
            "{key}": sound.music?.key ?? "",
            "{duration}": sound.duration.map { String(format: "%.1f", $0) } ?? "",
            "{channels}": sound.channelLabel,
            "{date}": Self.dateFormat.string(from: sound.addedAt),
            "{library}": sound.library,
            "{folder}": (sound.folders as NSString).lastPathComponent,
        ]
        var result = ""
        var pendingSeparator = ""
        var rest = Substring(template)
        while !rest.isEmpty {
            if rest.first == "{", let close = rest.firstIndex(of: "}") {
                let token = String(rest[...close])
                if let value = values[token] {
                    if !value.isEmpty { result += pendingSeparator + value }
                    pendingSeparator = ""
                    rest = rest[rest.index(after: close)...]
                    continue
                }
            }
            let character = rest.removeFirst()
            if "_- .".contains(character) {
                pendingSeparator.append(character)
            } else {
                result += pendingSeparator + String(character)
                pendingSeparator = ""
            }
        }
        return Self.sanitized(result + pendingSeparator)
    }

    /// No "/" or ":" (not allowed in a file name), no leading dot, single spaces, trimmed.
    static func sanitized(_ name: String) -> String {
        var cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while cleaned.contains("  ") { cleaned = cleaned.replacingOccurrences(of: "  ", with: " ") }
        cleaned = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: " ._-"))
        return String(cleaned.prefix(200))
    }
}

/// One line of a renaming: the sound, its new name and, when it cannot be renamed, why.
nonisolated struct RenameItem: Identifiable, Sendable {
    let sound: Sound
    let newName: String
    /// The new file name with the extension (renaming on disk).
    let newFileName: String
    let problem: String?

    var id: Int64 { sound.id }
    var changes: Bool { problem == nil }
}

nonisolated enum RenamePlan {
    /// What each sound would be called, and what stands in the way: an empty name, no change, two sounds getting
    /// the same file name in one folder, a file of that name already there, a missing file.
    static func make(_ sounds: [Sound], pattern: RenamePattern, onDisk: Bool,
                     categories: [Int64: [String]], tags: [Int64: [String]],
                     fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [RenameItem] {
        var taken: [String: Int] = [:]
        let named = sounds.enumerated().map { index, sound -> (Sound, String, String) in
            let name = pattern.name(for: sound, index: index, categories: categories[sound.id] ?? [], tags: tags[sound.id] ?? [])
            let ext = (sound.fileName as NSString).pathExtension
            let file = ext.isEmpty ? name : name + "." + ext
            let folder = (sound.path as NSString).deletingLastPathComponent
            taken[(folder as NSString).appendingPathComponent(file).lowercased(), default: 0] += 1
            return (sound, name, file)
        }
        return named.map { sound, name, file in
            let folder = (sound.path as NSString).deletingLastPathComponent
            let target = (folder as NSString).appendingPathComponent(file)
            var problem: String?
            if name.isEmpty {
                problem = String(localized: "No name")
            } else if onDisk ? file == sound.fileName : name == sound.listName {
                problem = String(localized: "Unchanged")
            } else if onDisk && sound.missing {
                problem = String(localized: "File missing")
            } else if onDisk && (taken[target.lowercased()] ?? 0) > 1 {
                problem = String(localized: "Same name as another")
            } else if onDisk && target.lowercased() != sound.path.lowercased() && fileExists(target) {
                problem = String(localized: "A file has that name")
            }
            return RenameItem(sound: sound, newName: name, newFileName: file, problem: problem)
        }
    }
}

/// A sound's title before a renaming in SoundFinder only, to put it back.
nonisolated struct TitleBefore: Codable, Equatable, Sendable {
    let title: String
    let edited: Bool
}
