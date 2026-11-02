import Foundation

/// How the list writes things: short, without repeating units the column header already implies.
nonisolated enum ListText {
    /// "0.4 s", "6 s", "6.2 s", "12 s", "01:06", "1:00:06"; "–" when unknown.
    /// Under 10 s one decimal (most effects are that short), whole seconds up to a minute, then mm:ss, then h:mm:ss.
    static func duration(_ seconds: Double?) -> String {
        guard let seconds else { return "–" }
        let value = max(seconds, 0)
        if value < 10 {
            let tenths = (value * 10).rounded() / 10
            if tenths >= 10 { return "10 s" }
            if tenths == 0 { return value == 0 ? "0 s" : "<0.1 s" }
            return tenths == tenths.rounded() ? "\(Int(tenths)) s" : String(format: "%.1f s", tenths)
        }
        let whole = Int(value.rounded())
        if whole < 60 { return "\(whole) s" }
        if whole < 3_600 { return String(format: "%02d:%02d", whole / 60, whole % 60) }
        return String(format: "%d:%02d:%02d", whole / 3_600, whole % 3_600 / 60, whole % 60)
    }

    /// "Door slam 01.wav" -> "Door slam 01"; only the last extension goes.
    static func nameWithoutExtension(_ fileName: String) -> String {
        (fileName as NSString).deletingPathExtension
    }

    /// "44.1 · 24" (kHz, bits); just "44.1" when the bit depth is unknown (mp3, m4a); empty when nothing is known.
    static func sampleFormat(sampleRate: Double?, bitDepth: Int?) -> String {
        guard let sampleRate, sampleRate > 0 else { return "" }
        let rate = AudioFormatText.kilohertz(sampleRate)
        guard let bitDepth, bitDepth > 0 else { return rate }
        return "\(rate) · \(bitDepth)"
    }

    /// How long something took: "14 s", "3 min 12 s", "1 h 05 min".
    static func elapsed(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded()), 0)
        if total < 60 { return "\(total) s" }
        if total < 3_600 { return String(format: "%d min %02d s", total / 60, total % 60) }
        return String(format: "%d h %02d min", total / 3_600, total % 3_600 / 60)
    }

    /// How long is left, roughly: "about 40 s", "about 3 min", "about 1 h 05 min".
    static func remaining(_ seconds: TimeInterval) -> String {
        let total = max(Int(seconds.rounded(.up)), 1)
        if total < 60 { return "about \((total + 4) / 5 * 5) s" }
        if total < 3_600 { return "about \((total + 59) / 60) min" }
        let minutes = (total + 59) / 60
        return String(format: "about %d h %02d min", minutes / 60, minutes % 60)
    }

    /// Thousands separated the way the system does it: "8 412" or "8,412".
    static func count(_ number: Int) -> String {
        number.formatted(.number.grouping(.automatic))
    }
}
