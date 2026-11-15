import Foundation

/// Tracks that mix with a reference track, as DJ software suggests them: in key on the Camelot wheel (the same
/// position, one step around it, or the relative major or minor) and in tempo (within a few percent, also at half or
/// double speed).
nonisolated enum Compatibility {
    /// How far the tempo may be from the reference's, as a share of it (a pitch fader's usual reach).
    static let tempoTolerance = 0.06

    /// How a candidate fits: the smaller, the better.
    struct Fit: Comparable, Sendable {
        /// 0 the same Camelot position, 1 a step around the wheel or the relative key; nil when the key is not compared.
        let keyStep: Int?
        /// Relative tempo difference (0…tolerance), after halving or doubling; nil when the tempo is not compared.
        let tempoGap: Double?

        var rank: Double { Double(keyStep ?? 0) + (tempoGap ?? 0) / Compatibility.tempoTolerance }
        static func < (a: Fit, b: Fit) -> Bool { a.rank < b.rank }
    }

    /// The Camelot positions that mix with `code` ("8A"), with their step: itself 0; 7A, 9A and 8B 1.
    static func neighbours(of code: String) -> [String: Int] {
        guard let letter = code.last, letter == "A" || letter == "B", let number = Int(code.dropLast()),
              (1...12).contains(number) else { return [:] }
        let previous = number == 1 ? 12 : number - 1, next = number == 12 ? 1 : number + 1
        let other: Character = letter == "A" ? "B" : "A"
        return ["\(number)\(letter)": 0, "\(previous)\(letter)": 1, "\(next)\(letter)": 1, "\(number)\(other)": 1]
    }

    /// Relative difference between two tempos, the candidate also taken at half and double speed; nil when over the
    /// tolerance.
    static func tempoGap(_ reference: Double, _ candidate: Double) -> Double? {
        guard reference > 0, candidate > 0 else { return nil }
        let gap = [candidate, candidate * 2, candidate / 2].map { abs($0 - reference) / reference }.min() ?? 1
        return gap <= tempoTolerance + 1e-9 ? gap : nil
    }

    /// Whether `candidate` mixes with `reference`, and how well. What the reference knows is compared (key, tempo or
    /// both); a candidate that does not know it does not fit.
    static func fit(_ reference: MusicInfo, _ candidate: MusicInfo?) -> Fit? {
        let referenceKey = reference.camelot, referenceTempo = reference.bpm
        guard referenceKey != nil || referenceTempo != nil, let candidate else { return nil }
        var keyStep: Int?
        if let referenceKey {
            guard let key = candidate.camelot, let step = neighbours(of: referenceKey)[key] else { return nil }
            keyStep = step
        }
        var tempoGap: Double?
        if let referenceTempo {
            guard let tempo = candidate.bpm, let gap = Self.tempoGap(referenceTempo, tempo) else { return nil }
            tempoGap = gap
        }
        return Fit(keyStep: keyStep, tempoGap: tempoGap)
    }
}
