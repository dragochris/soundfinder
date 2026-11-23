import Foundation

/// Sorting the list by a column. Done off the main thread for big lists, so nothing here touches the interface.
nonisolated enum ListSort {
    typealias Comparator = @Sendable (Sound, Sound) -> Bool

    /// Column ids that can be sorted; the others (controls, tags, categories…) cannot.
    static let sortable: Set<String> = [
        "name", "duration", "format", "description", "library", "kind", "channels", "sampleFormat", "size", "modified",
        "folder", "added", "rating", "loudness", "truePeak", "loudnessRange", "crest", "brightness",
        "source", "microphone", "location", "licence", "recorded", "bpm", "quality", "uses",
        "artist", "album", "genre", "year", "instrument", "pack", "scene", "take",
    ]

    static func isSortable(_ column: String) -> Bool { sortable.contains(column) }

    /// "Take 2" before "Take 10", case and accents ignored, as the Finder sorts names.
    private static func text(_ key: @escaping @Sendable (Sound) -> String) -> Comparator {
        { key($0).localizedStandardCompare(key($1)) == .orderedAscending }
    }

    /// Smaller first.
    static func ascending(_ column: String) -> Comparator? {
        switch column {
        case "name": return text { $0.listName }
        case "duration": return { $0.durationSeconds < $1.durationSeconds }
        case "format": return text { $0.format }
        case "description": return text { $0.description }
        case "library": return text { $0.library }
        case "kind": return text { $0.kindTitle }
        case "channels": return { $0.channelCount < $1.channelCount }
        case "sampleFormat": return { $0.sampleFormatSort < $1.sampleFormatSort }
        case "size": return { $0.fileSize < $1.fileSize }
        case "uses": return { ($0.uses, $0.lastUsed ?? .distantPast) < ($1.uses, $1.lastUsed ?? .distantPast) }
        case "modified": return { $0.modified < $1.modified }
        case "folder": return text { $0.folders }
        case "added": return { $0.addedAt < $1.addedAt }
        case "rating": return { $0.rating < $1.rating }
        case "loudness": return { $0.loudnessSort < $1.loudnessSort }
        case "bpm": return { ($0.bpmSort, $0.keySort) < ($1.bpmSort, $1.keySort) }
        case "quality": return { $0.qualitySort < $1.qualitySort }
        case "truePeak": return { $0.truePeakSort < $1.truePeakSort }
        case "loudnessRange": return { $0.loudnessRangeSort < $1.loudnessRangeSort }
        case "crest": return { $0.crestSort < $1.crestSort }
        case "brightness": return { $0.centroidSort < $1.centroidSort }
        case "source": return text { $0.info.source }
        case "microphone": return text { $0.info.microphone }
        case "location": return text { $0.info.location }
        case "licence": return text { $0.info.licence }
        case "recorded": return { $0.recordedSort < $1.recordedSort }
        case "artist": return text { $0.artist }
        case "album": return text { $0.album }
        case "genre": return text { $0.genre }
        case "year": return { ($0.year ?? 0) < ($1.year ?? 0) }
        case "instrument": return text { $0.instrument?.title ?? "" }
        case "pack": return text { $0.pack }
        case "scene": return text { $0.scene }
        case "take": return text { $0.take }
        default: return nil
        }
    }

    /// The sounds in the column's order, and where each one is. Equal sounds keep their order.
    static func sorted(_ sounds: [Sound], by column: String, ascending isAscending: Bool) -> (rows: [Sound], index: [Int64: Int]) {
        var rows = sounds
        if let less = ascending(column) {
            rows = isAscending ? sounds.sorted(by: less) : sounds.sorted { less($1, $0) }
        }
        var index = [Int64: Int](minimumCapacity: rows.count)
        for (position, sound) in rows.enumerated() where index[sound.id] == nil { index[sound.id] = position }
        return (rows, index)
    }
}
