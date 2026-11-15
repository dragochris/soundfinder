import Foundation

/// Ranks sounds by how close their feature vectors are to a reference vector.
nonisolated struct SimilarityIndex: Sendable {
    struct Match: Sendable {
        let id: Int64
        /// 0...100. The reference itself scores 100; a typical library sound scores about 50.
        let score: Int
    }

    private let ids: [Int64]
    private let normalized: [[Float]]
    private let mean: [Float]
    private let deviation: [Float]
    private let weights: [Float]

    var isEmpty: Bool { ids.isEmpty }

    /// Vectors of the wrong length (for example from a file that failed analysis) or with values that are not numbers
    /// (a file of NaN samples, analysed before that was caught) are ignored.
    init(entries: [(id: Int64, vector: [Float])]) {
        let dimension = AudioFeatures.dimension
        let valid = entries.filter { $0.vector.count == dimension && $0.vector.allSatisfy(\.isFinite) }
        let count = Float(max(valid.count, 1))

        var mean = [Float](repeating: 0, count: dimension)
        for entry in valid { for index in 0..<dimension { mean[index] += entry.vector[index] / count } }
        var deviation = [Float](repeating: 0, count: dimension)
        for entry in valid {
            for index in 0..<dimension {
                let difference = entry.vector[index] - mean[index]
                deviation[index] += difference * difference / count
            }
        }
        // A dimension that never varies carries no information; the floor keeps it from exploding.
        deviation = deviation.map { max($0.squareRoot(), 1e-3) }

        self.ids = valid.map(\.id)
        self.mean = mean
        self.deviation = deviation
        // Duration matters less than timbre and envelope: a long and a short version of the
        // same sound should still be neighbours.
        self.weights = (0..<dimension).map { $0 == 0 ? 0.5 : 1 }
        self.normalized = valid.map { Self.normalize($0.vector, mean: mean, deviation: deviation) }
    }

    /// All indexed sounds ordered from most to least similar to `reference`.
    func rank(_ reference: [Float]) -> [Match] {
        guard reference.count == mean.count, reference.allSatisfy(\.isFinite), !ids.isEmpty else { return [] }
        let target = Self.normalize(reference, mean: mean, deviation: deviation)

        let distances = normalized.map { vector -> Float in
            var sum: Float = 0
            for index in 0..<vector.count {
                let difference = vector[index] - target[index]
                sum += weights[index] * difference * difference
            }
            return sum.squareRoot()
        }
        let median = distances.sorted()[distances.count / 2]
        let scale = max(median, 1e-3)

        return zip(ids, distances)
            .map { Match(id: $0, score: Int((100 * exp(-0.7 * $1 / scale)).rounded())) }
            .sorted { $0.score > $1.score }
    }

    private static func normalize(_ vector: [Float], mean: [Float], deviation: [Float]) -> [Float] {
        (0..<vector.count).map { index in
            min(max((vector[index] - mean[index]) / deviation[index], -4), 4)
        }
    }

    // MARK: - Storage format

    static func data(from vector: [Float]) -> Data {
        vector.withUnsafeBytes { Data($0) }
    }

    static func vector(from data: Data) -> [Float] {
        data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    }
}
