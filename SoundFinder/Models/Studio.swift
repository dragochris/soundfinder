import Foundation

/// What plays in a sample, for the Studio room: proposed from the file and folder names (English and Italian), or by
/// Apple's sound classifier when the names say nothing (Full analysis), and decided in Review or by hand.
nonisolated enum Instrument: String, CaseIterable, Identifiable, Codable, Sendable {
    case kick, snare, hiHat, clap, cymbal, percussion, drums, bass, synth, pad, lead, keys, guitar, strings, brass,
         woodwind, vocal, fx

    var id: String { rawValue }

    var title: String {
        switch self {
        case .kick: return String(localized: "Kick")
        case .snare: return String(localized: "Snare")
        case .hiHat: return String(localized: "Hi-Hat")
        case .clap: return String(localized: "Clap")
        case .cymbal: return String(localized: "Cymbal")
        case .percussion: return String(localized: "Percussion")
        case .drums: return String(localized: "Drums")
        case .bass: return String(localized: "Bass")
        case .synth: return String(localized: "Synth")
        case .pad: return String(localized: "Pad")
        case .lead: return String(localized: "Lead")
        case .keys: return String(localized: "Keys")
        case .guitar: return String(localized: "Guitar")
        case .strings: return String(localized: "Strings")
        case .brass: return String(localized: "Brass")
        case .woodwind: return String(localized: "Woodwind")
        case .vocal: return String(localized: "Vocal")
        case .fx: return String(localized: "FX")
        }
    }

    /// Name words of each instrument, the most specific first: "bass drum" is a kick before it is a bass.
    static let words: [(Instrument, Set<String>)] = [
        (.kick, ["kick", "kicks", "bassdrum", "kickdrum", "cassa", "casse"]),
        (.snare, ["snare", "snares", "rim", "rimshot", "rullante", "rullanti"]),
        (.hiHat, ["hat", "hats", "hihat", "hihats", "charleston"]),
        (.clap, ["clap", "claps", "snap", "snaps", "applauso"]),
        (.cymbal, ["cymbal", "cymbals", "crash", "ride", "splash", "china", "piatto", "piatti"]),
        (.percussion, ["perc", "percs", "percussion", "percussions", "shaker", "shakers", "conga", "congas", "bongo", "bongos",
                       "tom", "toms", "tambourine", "cowbell", "tabla", "clave", "guiro", "maracas", "percussioni"]),
        (.drums, ["drum", "drums", "drumloop", "drumloops", "beat", "beats", "break", "breaks", "breakbeat", "top", "tops",
                  "groove", "grooves", "batteria"]),
        (.bass, ["bass", "basses", "sub", "subs", "808", "reese", "basso", "bassi"]),
        (.pad, ["pad", "pads", "atmos", "drone", "drones"]),
        (.lead, ["lead", "leads", "arp", "arps", "pluck", "plucks", "stab", "stabs", "hook", "hooks"]),
        (.keys, ["keys", "piano", "pianos", "rhodes", "wurli", "organ", "organs", "epiano", "tastiera", "pianoforte", "organo"]),
        (.guitar, ["guitar", "guitars", "gtr", "chitarra", "chitarre"]),
        (.strings, ["strings", "string", "violin", "violins", "viola", "cello", "cellos", "orchestra", "orchestral", "archi", "violino", "violoncello"]),
        (.brass, ["brass", "trumpet", "trumpets", "horn", "horns", "trombone", "tromba", "ottoni"]),
        (.woodwind, ["flute", "flutes", "sax", "saxophone", "clarinet", "oboe", "woodwind", "woodwinds", "flauto", "clarinetto"]),
        (.vocal, ["vocal", "vocals", "vox", "voice", "voices", "chant", "chants", "choir", "acapella", "voce", "voci", "coro"]),
        (.synth, ["synth", "synths", "chord", "chords", "sintetizzatore", "accordi"]),
        (.fx, ["fx", "sfx", "riser", "risers", "impact", "impacts", "sweep", "sweeps", "downlifter", "uplifter", "noise", "transition"]),
    ]

    /// Drum abbreviations: they count only when no other word says what plays, as "SD" is also a maker's code.
    private static let abbreviations: [String: Instrument] = ["bd": .kick, "sd": .snare, "hh": .hiHat]

    /// Two-word names: "bass drum", "hi hat", "open hat".
    private static let pairs: [(String, String, Instrument)] = [
        ("bass", "drum", .kick), ("kick", "drum", .kick), ("hi", "hat", .hiHat), ("open", "hat", .hiHat),
        ("closed", "hat", .hiHat), ("snare", "drum", .snare),
    ]

    /// From the file name first, then the folders (the nearest folder first), and how sure that is: the file's own
    /// name says more than a folder's. Nil when no word says it.
    static func fromNames(fileName: String, folders: String) -> (instrument: Instrument, confidence: Double)? {
        let places = [(fileName as NSString).deletingPathExtension] + folders.split(separator: "/").reversed().map(String.init)
        for (index, place) in places.enumerated() {
            let confidence = index == 0 ? 0.85 : 0.7
            var words = SuggestionEngine.words(in: place)
            // a maker's code before the first underscore ("SD_MIDNIGHT_hat") is not a word of the name
            if index == 0, let code = SuggestionEngine.prefixCode(inFileName: fileName), words.first == code.lowercased() {
                words.removeFirst()
            }
            for (first, second, instrument) in pairs where zip(words, words.dropFirst()).contains(where: { $0 == first && $1 == second }) {
                return (instrument, confidence)
            }
            let set = Set(words)
            if let found = Self.words.first(where: { !$0.1.isDisjoint(with: set) }) { return (found.0, confidence) }
            if let found = words.lazy.compactMap({ abbreviations[$0] }).first { return (found, confidence - 0.1) }
        }
        return nil
    }

    /// Apple's sound classifier's labels for each instrument.
    static let classifierLabels: [String: Instrument] = [
        "bass_drum": .kick, "snare_drum": .snare, "hi_hat": .hiHat, "clapping": .clap, "cymbal": .cymbal,
        "percussion": .percussion, "tambourine": .percussion, "tabla": .percussion, "cowbell": .percussion,
        "mallet_percussion": .percussion, "marimba_xylophone": .percussion, "vibraphone": .percussion,
        "drum_kit": .drums, "drum": .drums, "bass_guitar": .bass, "double_bass": .bass, "synthesizer": .synth,
        "keyboard_musical": .keys, "piano": .keys, "electric_piano": .keys, "organ": .keys, "electronic_organ": .keys,
        "hammond_organ": .keys, "harpsichord": .keys, "guitar": .guitar, "electric_guitar": .guitar,
        "acoustic_guitar": .guitar, "steel_guitar_slide_guitar": .guitar, "guitar_strum": .guitar,
        "plucked_string_instrument": .guitar, "banjo": .guitar, "mandolin": .guitar, "ukulele": .guitar,
        "bowed_string_instrument": .strings, "violin_fiddle": .strings, "cello": .strings, "orchestra": .strings,
        "harp": .strings, "brass_instrument": .brass, "french_horn": .brass, "trumpet": .brass, "trombone": .brass,
        "wind_instrument": .woodwind, "flute": .woodwind, "saxophone": .woodwind, "clarinet": .woodwind,
        "bassoon": .woodwind, "singing": .vocal, "choir_singing": .vocal, "rapping": .vocal,
    ]
}

/// A sample that repeats (a loop) or plays once (a one-shot), from what the file says, then its name, then its length.
nonisolated enum SampleShape: String, CaseIterable, Sendable {
    case loop
    case oneShot = "oneshot"

    var title: String {
        switch self {
        case .loop: return String(localized: "Loop")
        case .oneShot: return String(localized: "One-Shot")
        }
    }

    static func of(loopHint: MusicRole.LoopHint, fileName: String, folders: String, duration: Double?) -> SampleShape? {
        switch loopHint {
        case .loop: return .loop
        case .oneShot: return .oneShot
        case .none: break
        }
        let words = SuggestionEngine.words(in: (fileName as NSString).deletingPathExtension + " " + folders)
        if zip(words, words.dropFirst()).contains(where: { $0 == "one" && ($1 == "shot" || $1 == "shots") })
            || words.contains(where: { ["oneshot", "oneshots", "hit", "hits", "shot", "shots"].contains($0) }) { return .oneShot }
        if words.contains(where: { ["loop", "loops", "drumloop", "drumloops", "bpm"].contains($0) }) { return .loop }
        guard let duration else { return nil }
        if duration < 1.5 { return .oneShot }
        return nil
    }
}

nonisolated enum Pack {
    /// The sample pack a sound comes from: the folder after "packs" (as Splice keeps them), else the first folder
    /// inside the library.
    static func name(folders: String, library: String) -> String {
        let parts = folders.split(separator: "/").map(String.init)
        if let index = parts.firstIndex(where: { $0.lowercased() == "packs" }), index + 1 < parts.count { return parts[index + 1] }
        let inside = parts.first == library ? Array(parts.dropFirst()) : parts
        return inside.first ?? library
    }
}

nonisolated enum ProjectKey {
    /// The 24 keys to choose from: "C" … "B", then "Cm" … "Bm".
    static let all: [String] = MusicAnalyzer.names + MusicAnalyzer.names.map { $0 + "m" }

    /// Semitones (−5…6) that bring `key` to `project`; a minor key counts as its relative major, so A minor in a C
    /// major project is not moved. Nil when either is not a key.
    static func shift(from key: String, to project: String) -> Int? {
        guard let from = majorPitch(key), let to = majorPitch(project) else { return nil }
        let up = ((to - from) % 12 + 12) % 12
        return up > 6 ? up - 12 : up
    }

    private static func majorPitch(_ key: String) -> Int? {
        guard let pitch = MusicAnalyzer.pitchClass(of: key) else { return nil }
        return key.hasSuffix("m") ? (pitch + 3) % 12 : pitch
    }
}
