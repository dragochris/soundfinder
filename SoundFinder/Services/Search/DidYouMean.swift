import Foundation

/// Suggests a corrected query when nothing was found, using the words that exist in the library.
nonisolated enum DidYouMean {
    struct Entry: Sendable {
        let term: String
        let docs: Int
    }

    /// Returns the query with misspelled plain words replaced, or nil if nothing could be corrected.
    /// Operators, quoted phrases and `library:` parts are left untouched.
    static func suggest(for text: String, vocabulary: [Entry]) -> String? {
        let sorted = vocabulary.sorted { $0.term < $1.term }
        var changed = false

        let words = text.split(separator: " ", omittingEmptySubsequences: true).map { raw -> String in
            let word = String(raw)
            guard !word.hasPrefix("-"), !word.contains("\""), !word.contains(":"),
                  word.allSatisfy({ $0.isLetter || $0.isNumber }) else { return word }
            let lower = word.lowercased()
            guard !hasTermWithPrefix(lower, in: sorted),
                  let better = closest(to: lower, in: sorted) else { return word }
            changed = true
            return better
        }
        return changed ? words.joined(separator: " ") : nil
    }

    private static func maxDistance(for length: Int) -> Int {
        switch length {
        case ..<4: return 0
        case 4...5: return 1
        default: return 2
        }
    }

    private static func hasTermWithPrefix(_ prefix: String, in sorted: [Entry]) -> Bool {
        var low = 0, high = sorted.count
        while low < high {
            let mid = (low + high) / 2
            if sorted[mid].term < prefix { low = mid + 1 } else { high = mid }
        }
        return low < sorted.count && sorted[low].term.hasPrefix(prefix)
    }

    private static func closest(to word: String, in vocabulary: [Entry]) -> String? {
        let limit = maxDistance(for: word.count)
        guard limit > 0 else { return nil }
        var best: (term: String, distance: Int, docs: Int)?
        for entry in vocabulary where abs(entry.term.count - word.count) <= limit {
            guard let distance = editDistance(word, entry.term, limit: limit) else { continue }
            if let current = best {
                if (distance, -entry.docs, entry.term) < (current.distance, -current.docs, current.term) {
                    best = (entry.term, distance, entry.docs)
                }
            } else {
                best = (entry.term, distance, entry.docs)
            }
        }
        return best?.term
    }

    /// Levenshtein distance, or nil as soon as it is certain to exceed `limit`.
    static func editDistance(_ a: String, _ b: String, limit: Int) -> Int? {
        let a = Array(a.unicodeScalars), b = Array(b.unicodeScalars)
        var previous = Array(0...b.count)
        for i in 1...max(a.count, 1) where !a.isEmpty {
            var current = [i] + Array(repeating: 0, count: b.count)
            var rowMinimum = current[0]
            for j in 1...max(b.count, 1) where !b.isEmpty {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + cost)
                rowMinimum = min(rowMinimum, current[j])
            }
            if rowMinimum > limit { return nil }
            previous = current
        }
        let result = previous[b.count]
        return result <= limit ? result : nil
    }
}
