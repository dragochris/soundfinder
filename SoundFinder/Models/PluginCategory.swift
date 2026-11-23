import Foundation

/// What kind of effect a plug-in is, for the plug-in menu: from the categories it declares (few do: 25 of 199 on the
/// development Mac) and otherwise from words in its name ("Pro-Q" is an EQ, "MiniMeters - VU" a meter).
nonisolated enum PluginCategory: String, CaseIterable, Identifiable, Sendable {
    case eq, dynamics, reverb, delay, modulation, distortion, filter, pitch, spatial, restoration, meter, other

    var id: String { rawValue }

    var title: String {
        switch self {
        case .eq: return String(localized: "EQ")
        case .dynamics: return String(localized: "Dynamics")
        case .reverb: return String(localized: "Reverb")
        case .delay: return String(localized: "Delay and Echo")
        case .modulation: return String(localized: "Modulation")
        case .distortion: return String(localized: "Distortion and Saturation")
        case .filter: return String(localized: "Filter")
        case .pitch: return String(localized: "Pitch and Time")
        case .spatial: return String(localized: "Spatial and Stereo")
        case .restoration: return String(localized: "Restoration and Noise")
        case .meter: return String(localized: "Meters and Analysis")
        case .other: return String(localized: "Other")
        }
    }

    var symbol: String {
        switch self {
        case .eq: return "slider.vertical.3"
        case .dynamics: return "waveform.path.ecg"
        case .reverb: return "dot.radiowaves.left.and.right"
        case .delay: return "repeat"
        case .modulation: return "water.waves"
        case .distortion: return "bolt"
        case .filter: return "line.3.horizontal.decrease"
        case .pitch: return "tuningfork"
        case .spatial: return "headphones"
        case .restoration: return "bandage"
        case .meter: return "gauge.with.dots.needle.33percent"
        case .other: return "puzzlepiece.extension"
        }
    }

    /// Words, in the order they are tried: a meter called "Loudness" is a meter, a "De-click" is restoration, not a
    /// click effect. Matched against the lower-cased name.
    private static let words: [(PluginCategory, [String])] = [
        (.meter, ["meter", "insight", "analyzer", "analyser", "scope", "spectrum", "spectrogram", "loudness", " vu",
                  "correlation", "tonal balance", "ppm", "phase"]),
        (.restoration, ["denoise", "de-noise", "declick", "de-click", "decrackle", "de-crackle", "dehum", "de-hum",
                        "declip", "de-clip", "dereverb", "de-reverb", "repair", "restor", "dialogue isolate",
                        "voice de", "noise reduction", "spectral de", "mouth de", "breath control", "rx ", "isolation"]),
        // before EQ: "FreqEcho" holds "eq"
        (.delay, ["delay", "echo"]),
        (.eq, ["eq", "equaliz", "equalis", "pro-q", "q10", "tilt", "strip", "channel"]),
        (.dynamics, ["comp", "limit", "gate", "expander", "de-ess", "deess", "transient", "dynamic", "maximiz",
                     "leveler", "leveller", "ducker", "multiband", "clipper", "punch", "vocal rider", "esser", "pro-c",
                     "pro-ds", "pro-g", "pro-l", "pro-mb", "dyna"]),
        (.reverb, ["reverb", "verb", "room", "hall", "plate", "chamber", "convolution", "shimmer", "space", "spring",
                   "csr", "pro-r"]),
        (.modulation, ["chorus", "flanger", "phaser", "tremolo", "vibrato", "rotary", "ensemble", "movement", "modulat", "leslie"]),
        (.distortion, ["distort", "saturat", "overdrive", "drive", "fuzz", "crush", "decimat", "tape", "tube",
                       "amp", "lofi", "lo-fi", "dirt", "fire"]),
        (.filter, ["filter", "lowpass", "highpass", "low pass", "high pass", "wah"]),
        (.pitch, ["pitch", "tune", "harmoni", "formant", "stretch", "varispeed", "speed", "time", "melodyne"]),
        (.spatial, ["dearvr", "binaural", "panner", "imager", "stereo", "width", "ambi", "surround", "spatial",
                    "upmix", "downmix"]),
    ]

    /// The categories Audio Units can declare (their `tags`), and what they mean here.
    private static let tags: [String: PluginCategory] = [
        "equalizer": .eq, "filter": .filter, "dynamics processor": .dynamics, "dynamics": .dynamics,
        "reverb": .reverb, "delay": .delay, "distortion": .distortion, "pitch": .pitch, "time effect": .pitch,
        "modulation": .modulation, "imaging": .spatial, "spatial": .spatial, "analyzer": .meter, "metering": .meter,
    ]

    static func of(name: String, tags declared: [String]) -> PluginCategory {
        for tag in declared {
            if let category = tags[tag.lowercased()] { return category }
        }
        let lower = " " + name.lowercased()
        for (category, keys) in words where keys.contains(where: { lower.contains($0) }) { return category }
        return .other
    }
}
