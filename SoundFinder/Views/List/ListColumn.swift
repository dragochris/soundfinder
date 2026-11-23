import AppKit

/// One column of the sound list: what it is called, how wide, how it is aligned, and what its cells show.
struct ListColumn {
    enum Kind {
        /// Play and star.
        case controls
        /// Icon, name, "Missing" marker.
        case name
        case rating
        /// Tags and categories popover, show in Finder, the ⋯ menu.
        case actions
        case waveform
        case text
    }

    enum Width {
        /// Same width always (the content never needs more or less).
        case fixed(CGFloat)
        /// The user can resize it; `grows` columns share the room left in the window.
        case flexible(min: CGFloat, ideal: CGFloat, grows: Bool)
    }

    let id: String
    let title: String
    let kind: Kind
    let width: Width
    var alignment: NSTextAlignment = .left
    var hiddenByDefault = false
    /// The header menu lists it only when it can be hidden.
    var canHide = true
    var primaryText = false
    var monospacedDigits = false
    var truncation: NSLineBreakMode = .byTruncatingTail
    /// What a text cell says.
    var text: (Sound, LibraryViewModel) -> String = { _, _ in "" }
    /// What its tooltip says, when more than the cell shows.
    var tooltip: ((Sound, LibraryViewModel) -> String?)?
    /// A text cell's own colour (nil: the column's usual one).
    var color: ((Sound, LibraryViewModel) -> NSColor?)?

    /// Dates the way the Finder lists them.
    private static let dateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        return formatter
    }()

    private static let dateOnly: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        return formatter
    }()

    static func measurement(_ id: String, _ title: String, width: CGFloat, hidden: Bool = true,
                            _ text: @escaping (SoundLevels) -> String) -> ListColumn {
        var column = ListColumn(id: id, title: title, kind: .text, width: .fixed(width))
        column.alignment = .center
        column.hiddenByDefault = hidden
        column.monospacedDigits = true
        column.text = { sound, _ in sound.analysis.map(text) ?? "" }
        return column
    }

    static func info(_ id: String, _ title: String, hidden: Bool = true, _ text: @escaping (RecordingInfo) -> String) -> ListColumn {
        var column = ListColumn(id: id, title: title, kind: .text, width: .flexible(min: 70, ideal: 120, grows: false))
        column.hiddenByDefault = hidden
        column.text = { sound, _ in text(sound.info) }
        return column
    }

    /// In the order they appear until the user moves them.
    static let all: [ListColumn] = {
        var columns: [ListColumn] = []

        var controls = ListColumn(id: "controls", title: "", kind: .controls, width: .fixed(58))
        controls.canHide = false
        columns.append(controls)

        var name = ListColumn(id: "name", title: String(localized: "Name"), kind: .name, width: .flexible(min: 130, ideal: 260, grows: true))
        name.canHide = false
        columns.append(name)

        var match = ListColumn(id: "match", title: String(localized: "Match"), kind: .text, width: .fixed(56))
        match.alignment = .center
        match.hiddenByDefault = true   // shown while a similarity or natural-language search is active
        match.monospacedDigit()
        match.text = { sound, library in library.similarityScores[sound.id].map { "\($0)%" } ?? "" }
        columns.append(match)

        // Club's collection: the music tags of the file (shown at first in Club, whose columns are its own).
        for (id, title, ideal, text) in [
            ("artist", String(localized: "Artist"), 150.0, { (sound: Sound) in sound.artist }),
            ("album", String(localized: "Album"), 150.0, { (sound: Sound) in sound.album }),
            ("genre", String(localized: "Genre"), 100.0, { (sound: Sound) in sound.genre }),
        ] {
            var column = ListColumn(id: id, title: title, kind: .text, width: .flexible(min: 60, ideal: CGFloat(ideal), grows: false))
            column.hiddenByDefault = true
            column.text = { sound, _ in text(sound) }
            columns.append(column)
        }
        // Studio: what plays (decided or proposed: the tooltip says which) and the pack.
        var instrument = ListColumn(id: "instrument", title: String(localized: "Instrument"), kind: .text, width: .fixed(96))
        instrument.alignment = .center
        instrument.hiddenByDefault = true
        instrument.text = { sound, _ in sound.instrument?.title ?? "" }
        instrument.tooltip = { sound, _ in
            guard sound.instrument != nil else { return nil }
            return sound.instrumentDecided ? String(localized: "Decided") : String(localized: "Proposed: confirm it in Import ▸ Review, or right-click ▸ Instrument")
        }
        columns.append(instrument)
        var pack = ListColumn(id: "pack", title: String(localized: "Pack"), kind: .text, width: .flexible(min: 60, ideal: 140, grows: false))
        pack.hiddenByDefault = true
        pack.text = { sound, _ in sound.pack }
        columns.append(pack)
        // Cinema: scene and take from the set.
        for (id, title, text) in [("scene", String(localized: "Scene"), { (sound: Sound) in sound.scene }),
                                  ("take", String(localized: "Take"), { (sound: Sound) in sound.take })] {
            var column = ListColumn(id: id, title: title, kind: .text, width: .fixed(64))
            column.alignment = .center
            column.hiddenByDefault = true
            column.text = { sound, _ in text(sound) }
            columns.append(column)
        }

        var year = ListColumn(id: "year", title: String(localized: "Year"), kind: .text, width: .fixed(52))
        year.alignment = .center
        year.hiddenByDefault = true
        year.monospacedDigit()
        year.text = { sound, _ in sound.year.map(String.init) ?? "" }
        columns.append(year)

        var duration = ListColumn(id: "duration", title: String(localized: "Duration"), kind: .text, width: .fixed(80))
        duration.alignment = .center
        duration.monospacedDigit()
        duration.text = { sound, _ in ListText.duration(sound.duration) }
        columns.append(duration)

        var format = ListColumn(id: "format", title: String(localized: "Format"), kind: .text, width: .fixed(56))
        format.alignment = .center
        format.text = { sound, _ in sound.format.uppercased() }
        columns.append(format)

        var description = ListColumn(id: "description", title: String(localized: "Description"), kind: .text, width: .flexible(min: 70, ideal: 180, grows: true))
        description.text = { sound, _ in sound.description }
        columns.append(description)

        var library = ListColumn(id: "library", title: String(localized: "Library"), kind: .text, width: .flexible(min: 60, ideal: 100, grows: false))
        library.alignment = .center
        library.text = { sound, _ in sound.library }
        columns.append(library)

        var kind = ListColumn(id: "kind", title: String(localized: "Type"), kind: .text, width: .fixed(100))
        kind.alignment = .center
        kind.hiddenByDefault = true
        kind.text = { sound, _ in sound.kindTitle }
        columns.append(kind)

        var channels = ListColumn(id: "channels", title: String(localized: "Channels"), kind: .text, width: .fixed(68))
        channels.alignment = .center
        channels.text = { sound, _ in sound.channelLabel }
        channels.tooltip = { sound, _ in sound.channelDetail.isEmpty ? nil : sound.channelDetail }
        columns.append(channels)

        var sampleFormat = ListColumn(id: "sampleFormat", title: String(localized: "Sample Format"), kind: .text, width: .fixed(96))
        sampleFormat.alignment = .center
        sampleFormat.monospacedDigit()
        sampleFormat.text = { sound, _ in sound.sampleFormatShort }
        sampleFormat.tooltip = { sound, _ in sound.sampleFormat.isEmpty ? nil : sound.sampleFormat }
        columns.append(sampleFormat)

        var size = ListColumn(id: "size", title: String(localized: "Size"), kind: .text, width: .fixed(76))
        size.alignment = .center
        size.hiddenByDefault = true
        size.monospacedDigit()
        size.text = { sound, _ in sound.sizeText }
        columns.append(size)

        var modified = ListColumn(id: "modified", title: String(localized: "Modified"), kind: .text, width: .fixed(140))
        modified.alignment = .center
        modified.hiddenByDefault = true
        modified.text = { sound, _ in dateTime.string(from: sound.modified) }
        columns.append(modified)

        var folder = ListColumn(id: "folder", title: String(localized: "Folder"), kind: .text, width: .flexible(min: 90, ideal: 160, grows: false))
        folder.hiddenByDefault = true
        folder.truncation = .byTruncatingHead
        folder.text = { sound, _ in sound.folders }
        columns.append(folder)

        var categories = ListColumn(id: "categories", title: String(localized: "Categories"), kind: .text, width: .flexible(min: 60, ideal: 90, grows: false))
        categories.text = { sound, library in (library.categoriesBySound[sound.id] ?? []).map(\.code).joined(separator: ", ") }
        columns.append(categories)

        var tags = ListColumn(id: "tags", title: String(localized: "Tags"), kind: .text, width: .flexible(min: 60, ideal: 110, grows: false))
        tags.text = { sound, library in (library.tagsBySound[sound.id] ?? []).map(\.name).joined(separator: ", ") }
        columns.append(tags)

        var rating = ListColumn(id: "rating", title: String(localized: "Rating"), kind: .rating, width: .fixed(70))
        rating.alignment = .center
        columns.append(rating)

        // Times the sound was handed to another application (Open in, dragged out) or exported.
        var uses = ListColumn(id: "uses", title: String(localized: "Uses"), kind: .text, width: .fixed(52))
        uses.alignment = .center
        uses.monospacedDigit()
        uses.text = { sound, _ in sound.uses > 0 ? String(sound.uses) : "" }
        uses.tooltip = { sound, _ in
            guard sound.uses > 0 else { return nil }
            let last = sound.lastUsed.map { dateTime.string(from: $0) } ?? ""
            return String(localized: "Used \(sound.uses) times (Open in, dragged out, exported); last on \(last)")
        }
        columns.append(uses)

        columns.append(measurement("loudness", String(localized: "Loudness"), width: 88, hidden: false) { SoundLevels.text($0.loudness, unit: "LUFS") })
        columns.append(measurement("truePeak", String(localized: "True Peak"), width: 92) { SoundLevels.text($0.truePeak, unit: "dBTP") })
        columns.append(measurement("loudnessRange", String(localized: "Loudness Range"), width: 112) { SoundLevels.text($0.loudnessRange, unit: "LU") })
        columns.append(measurement("crest", String(localized: "Crest"), width: 76) { SoundLevels.text($0.crest, unit: "dB") })
        columns.append(measurement("brightness", String(localized: "Brightness"), width: 96) { SoundLevels.text($0.centroid, unit: "Hz", digits: 0) })

        // Music: from the music analysis (Full analysis), or the file name.
        // Tempo and key in one column, as the sample format shows rate and bits together.
        var bpm = ListColumn(id: "bpm", title: String(localized: "BPM · Key"), kind: .text, width: .fixed(120))
        bpm.alignment = .center
        bpm.hiddenByDefault = true
        bpm.monospacedDigit()
        bpm.text = { sound, _ in
            guard let music = sound.music else { return "" }
            var parts: [String] = []
            if let value = music.bpm {
                let text = value == value.rounded() ? String(Int(value)) : String(format: "%.1f", value)
                parts.append(music.bpmFromName || music.bpmConfidence >= 0.3 ? text : text + "?")
            }
            if let name = music.key { parts.append([name, music.camelot].compactMap { $0 }.joined(separator: " ")) }
            return parts.joined(separator: " · ")
        }
        bpm.tooltip = { sound, _ in
            guard let music = sound.music else { return nil }
            var lines: [String] = []
            if music.bpm != nil {
                lines.append(music.bpmFromName ? String(localized: "Tempo from the file name") : String(localized: "Tempo from the audio, \(Int(music.bpmConfidence * 100))% clear"))
            }
            if let name = music.keyName {
                lines.append(name + (music.keyFromName ? String(localized: ", from the file name") : String(localized: ", from the audio, \(Int(music.keyConfidence * 100))% sure"))
                    + (music.camelot.map { String(localized: " · Camelot \($0)") } ?? ""))
            }
            return lines.isEmpty ? nil : lines.joined(separator: "\n")
        }
        columns.append(bpm)

        // Club: whether the DJ players chosen play it (DJDevices.swift): a tick, or a cross with how many cannot.
        var players = ListColumn(id: "players", title: String(localized: "Players"), kind: .text, width: .fixed(64))
        players.alignment = .center
        players.hiddenByDefault = true
        players.text = { sound, library in
            guard !library.djDevices.isEmpty else { return "" }
            let failing = DJCompatibility.failures(sound, on: library.djDevices).count
            return failing == 0 ? "✓" : failing == library.djDevices.count ? "✕" : "✕ \(failing)"
        }
        players.color = { sound, library in
            library.djDevices.isEmpty ? nil : DJCompatibility.failures(sound, on: library.djDevices).isEmpty ? .systemGreen : .systemRed
        }
        players.tooltip = { sound, library in
            guard !library.djDevices.isEmpty else { return String(localized: "Choose your DJ players with the Players button above the list") }
            let failing = DJCompatibility.failures(sound, on: library.djDevices)
            if failing.isEmpty { return String(localized: "Plays on \(library.djDevices.map(\.name).joined(separator: ", "))") }
            return failing.map { "\($0.device.name): \($0.problems.map(DJCompatibility.describe).joined(separator: ", "))" }.joined(separator: "\n")
        }
        columns.append(players)

        var quality = ListColumn(id: "quality", title: String(localized: "Quality"), kind: .text, width: .flexible(min: 70, ideal: 140, grows: false))
        quality.hiddenByDefault = true
        quality.text = { sound, _ in sound.qualityText }
        quality.tooltip = { sound, _ in
            guard let music = sound.music else { return nil }
            let top = music.cutoff.map { String(format: String(localized: "Content stops at %.1f kHz"), $0 / 1_000) } ?? String(localized: "Content up to the top")
            return [top, String(format: String(localized: "DC offset %.4f"), music.dcOffset)].joined(separator: " · ")
        }
        columns.append(quality)

        var waveform = ListColumn(id: "waveform", title: String(localized: "Waveform"), kind: .waveform, width: .flexible(min: 60, ideal: 120, grows: false))
        waveform.hiddenByDefault = true
        columns.append(waveform)

        columns.append(info("source", String(localized: "Source")) { $0.source })
        columns.append(info("microphone", String(localized: "Microphone")) { $0.microphone })
        columns.append(info("location", String(localized: "Location")) { $0.location })
        columns.append(info("licence", String(localized: "Licence")) { info in
            info.licenceExpired() && !info.licence.isEmpty ? info.licence + String(localized: " (expired)") : info.licence
        })

        var recorded = ListColumn(id: "recorded", title: String(localized: "Recorded"), kind: .text, width: .fixed(110))
        recorded.alignment = .center
        recorded.hiddenByDefault = true
        recorded.text = { sound, _ in sound.info.recordedAt.map { dateOnly.string(from: $0) } ?? "" }
        columns.append(recorded)

        var added = ListColumn(id: "added", title: String(localized: "Added"), kind: .text, width: .fixed(110))
        added.alignment = .center
        added.hiddenByDefault = true
        added.text = { sound, _ in dateOnly.string(from: sound.addedAt) }
        columns.append(added)

        var actions = ListColumn(id: "actions", title: "", kind: .actions, width: .fixed(84))
        actions.canHide = false
        columns.append(actions)
        return columns
    }()

    static let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })

    mutating func monospacedDigit() { monospacedDigits = true }
}
