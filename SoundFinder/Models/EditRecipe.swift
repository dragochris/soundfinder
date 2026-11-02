import Foundation

/// A sound's edit, kept in the catalogue as an instruction: where it starts and ends, fades, a gain and whether it
/// is normalised. The file is never changed; a rendered copy is what you hear, send and export.
nonisolated struct EditRecipe: Codable, Hashable, Sendable {
    /// Seconds into the file; nil = from the start, to the end.
    var start: Double?
    var end: Double?
    var fadeIn = 0.0
    var fadeOut = 0.0
    var gainDB = 0.0
    /// Peak brought to −1 dBFS (before the gain).
    var normalize = false

    init(start: Double? = nil, end: Double? = nil, fadeIn: Double = 0, fadeOut: Double = 0, gainDB: Double = 0, normalize: Bool = false) {
        self.start = start
        self.end = end
        self.fadeIn = fadeIn
        self.fadeOut = fadeOut
        self.gainDB = gainDB
        self.normalize = normalize
    }

    var isTrimmed: Bool { start != nil || end != nil }

    /// Nothing to do: the sound as it is.
    var isEmpty: Bool { start == nil && end == nil && fadeIn == 0 && fadeOut == 0 && gainDB == 0 && !normalize }

    var json: String { isEmpty ? "" : (try? String(data: JSONEncoder().encode(self), encoding: .utf8)) ?? "" }

    /// Nil for an empty text (no edit).
    init?(json: String) {
        guard !json.isEmpty, let decoded = try? JSONDecoder().decode(EditRecipe.self, from: Data(json.utf8)) else { return nil }
        self = decoded
    }

    /// "Trim 0.50–3.20 s, fade in 0.1 s, +2.0 dB, normalized".
    var summary: String {
        var parts: [String] = []
        if start != nil || end != nil {
            parts.append(String(format: String(localized: "trim %.2f–%@ s"), start ?? 0, end.map { String(format: "%.2f", $0) } ?? String(localized: "end")))
        }
        if fadeIn > 0 { parts.append(String(format: String(localized: "fade in %.2f s"), fadeIn)) }
        if fadeOut > 0 { parts.append(String(format: String(localized: "fade out %.2f s"), fadeOut)) }
        if normalize { parts.append(String(localized: "normalized")) }
        if gainDB != 0 { parts.append(String(format: String(localized: "%+.1f dB"), gainDB)) }
        let text = parts.joined(separator: ", ")
        return text.isEmpty ? String(localized: "Original") : text.prefix(1).uppercased() + text.dropFirst()
    }
}

/// An earlier edit of a sound, to go back to.
nonisolated struct EditVersion: Codable, Hashable, Sendable {
    let date: Date
    let recipe: String
}
