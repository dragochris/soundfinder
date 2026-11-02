import Foundation

/// What was decided for a sound on the bench.
nonisolated enum BenchDecision: Int, Codable, Sendable {
    case undecided = 0, keep = 1, discard = 2
}

/// A sound waiting on the bench.
nonisolated struct BenchEntry: Identifiable, Hashable, Sendable {
    let soundID: Int64
    var decision: BenchDecision
    /// What speech recognition heard at the start (nil until it listened; "" when it heard nothing).
    var slate: String?
    var id: Int64 { soundID }
}

/// A part of a sound to become a sound of its own once printed.
nonisolated struct SoundRegion: Identifiable, Hashable, Sendable {
    var id: Int64
    let soundID: Int64
    var start: Double
    var end: Double
    var name: String
    var keep: Bool

    var length: Double { end - start }
}

/// What the bench's check found in a file: things a recordist would want to know before keeping it.
nonisolated struct BenchCheck: Hashable, Sendable {
    var peak: Double            // dBFS
    var clippedSamples: Int
    var dcOffset: Double
    var leadingSilence: Double  // seconds
    var trailingSilence: Double
    var duration: Double
    /// Takes separated by silence: proposed regions (seconds), empty when the sound is one piece.
    var takes: [ClosedRange<Double>]

    /// Short warnings, most serious first.
    var issues: [String] {
        var found: [String] = []
        if clippedSamples > 0 { found.append(String(localized: "Clipping (\(clippedSamples) samples at full scale)")) }
        if peak < -30 { found.append(String(format: String(localized: "Very low level (peak %.0f dBFS)"), peak)) }
        if abs(dcOffset) > 0.01 { found.append(String(format: String(localized: "DC offset %.3f"), dcOffset)) }
        if leadingSilence > 1 { found.append(String(format: String(localized: "%.1f s of silence at the start"), leadingSilence)) }
        if trailingSilence > 1 { found.append(String(format: String(localized: "%.1f s of silence at the end"), trailingSilence)) }
        if takes.count > 1 { found.append(String(localized: "\(takes.count) takes separated by silence")) }
        return found
    }
}
