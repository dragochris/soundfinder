import Foundation

/// Groups of words that mean roughly the same thing. Searching for any member also finds the others.
/// Loaded from thesaurus.json: an array of arrays of words or short phrases.
nonisolated struct Thesaurus: Sendable {
    private let related: [String: [String]]

    init(groups: [[String]]) {
        var map: [String: [String]] = [:]
        for group in groups {
            let normalized = group
                .map { SearchQuery.tokens(in: $0).joined(separator: " ") }
                .filter { !$0.isEmpty }
            for word in normalized {
                for other in normalized where other != word && !(map[word] ?? []).contains(other) {
                    map[word, default: []].append(other)
                }
            }
        }
        related = map
    }

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url),
              let groups = try? JSONDecoder().decode([[String]].self, from: data) else { return nil }
        self.init(groups: groups)
    }

    /// Normalised synonyms for a single lowercase word (at most 6, to keep queries focused).
    func synonyms(for word: String) -> [String] {
        Array((related[word] ?? []).prefix(6))
    }
}
