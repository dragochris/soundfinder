import Accelerate
import Foundation
import NaturalLanguage

/// Turns short texts into vectors with Apple's on-device sentence embeddings, so that a query like
/// "heavy wooden door slam" can be compared with the words describing each sound.
///
/// This is a general language model, not an audio model: it understands the *words* attached to a
/// sound (file name, folders, title, description, keywords, tags, categories), not the sound itself.
nonisolated final class TextEmbedder: @unchecked Sendable {
    enum Language: String, Sendable, CaseIterable {
        case english, italian
    }

    /// Bump when the document text or model usage changes, so stored vectors are recomputed.
    static let version = 1

    private let english = NLEmbedding.sentenceEmbedding(for: .english)
    private let italian = NLEmbedding.sentenceEmbedding(for: .italian)

    /// False if the system has no sentence-embedding model installed.
    var isAvailable: Bool { english != nil }

    /// Unit-length vector, or nil when the text contains no words the model knows.
    func vector(for text: String, language: Language) -> [Float]? {
        let model = language == .italian ? italian : english
        guard let raw = model?.vector(for: text) else { return nil }
        var norm = 0.0
        for value in raw { norm += value * value }
        norm = norm.squareRoot()
        guard norm > 0 else { return nil }
        return raw.map { Float($0 / norm) }
    }

    /// Italian queries use the Italian model; everything else the English one.
    static func language(of text: String) -> Language {
        NLLanguageRecognizer.dominantLanguage(for: text) == .italian ? .italian : .english
    }

    /// Cosine similarity of two unit vectors.
    static func similarity(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 0 }
        var result: Float = 0
        vDSP_dotpr(a, 1, b, 1, &result, vDSP_Length(a.count))
        return result
    }

    // MARK: - Document text

    /// The words that describe a sound, cleaned of file-name noise (separators, numbers, dates,
    /// camelCase glue).
    static func documentText(
        fileName: String, folders: String, library: String, title: String,
        description: String, keywords: String, tags: [String], categories: [String]
    ) -> String {
        let stem = (fileName as NSString).deletingPathExtension
        let parts = [
            words(in: stem), words(in: folders), words(in: library),
            words(in: title), description, keywords,
            tags.joined(separator: " "), categories.joined(separator: " "),
        ]
        let joined = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        return String(joined.prefix(500))
    }

    /// "SPLC-6884_DoorCreakWood.wav" -> "splc door creak wood": letters only, camelCase split.
    static func words(in text: String) -> String {
        var spaced = ""
        var previous: Character = " "
        for character in text {
            if character.isUppercase && previous.isLowercase { spaced.append(" ") }
            spaced.append(character.isLetter ? character : " ")
            previous = character
        }
        return spaced.split(separator: " ").map { $0.lowercased() }
            .filter { $0.count > 1 }.joined(separator: " ")
    }

    /// Stable between launches, so a changed description is detected.
    static func hash(_ text: String) -> String {
        var value: UInt64 = 0xcbf29ce484222325
        for byte in text.utf8 { value = (value ^ UInt64(byte)) &* 0x100000001b3 }
        return String(value, radix: 16)
    }

    // MARK: - Batch embedding

    struct Result: Sendable {
        let id: Int64
        let hash: String
        /// Empty when the model knows none of the words.
        let english: [Float]
        let italian: [Float]
    }

    /// Embeds many documents off the main actor.
    @concurrent
    static func embed(_ items: [(id: Int64, text: String)]) async -> [Result] {
        let embedder = TextEmbedder()
        var results: [Result] = []
        results.reserveCapacity(items.count)
        for item in items {
            if Task.isCancelled { break }
            results.append(Result(
                id: item.id, hash: hash(item.text),
                english: embedder.vector(for: item.text, language: .english) ?? [],
                italian: embedder.vector(for: item.text, language: .italian) ?? []))
        }
        return results
    }
}

/// Orders sounds for a natural-language query: meaning (embedding similarity) plus a bonus for
/// sounds whose words literally contain the query's words.
nonisolated enum NaturalLanguageRanker {
    /// Largest bonus, given to a sound that contains every query word.
    static let wordBonus: Float = 0.3
    /// Below this similarity a sound is not shown unless it contains a query word.
    static let minimumSimilarity: Float = 0.45

    private static let stopWords: Set<String> = [
        "the", "and", "with", "for", "from", "that", "this", "into", "onto", "over", "under",
        "del", "della", "con", "per", "che", "una", "uno", "nel", "nella", "sul", "sulla", "dei", "delle",
    ]

    struct Document: Sendable {
        let id: Int64
        let vector: [Float]
        /// Lowercase words of the sound's description text.
        let words: Set<String>
    }

    struct Match: Sendable {
        let id: Int64
        /// 0...100 for display.
        let percent: Int
    }

    /// The words of the query that are worth matching literally.
    static func significantWords(in query: String) -> [String] {
        TextEmbedder.words(in: query).split(separator: " ").map(String.init)
            .filter { $0.count >= 3 && !stopWords.contains($0) }
    }

    /// What a sound sounds like counts this much at most, on top of its words (CLAP, when it has listened).
    static let heardWeight: Float = 0.6
    /// CLAP's cosine between a description and a sound: about 0.3 when the description fits, rarely over 0.23 when
    /// it does not (measured on 154 named sounds of the library). Below the floor it adds nothing; at floor + range,
    /// all of `heardWeight`.
    static let heardFloor: Float = 0.2
    static let heardRange: Float = 0.4

    /// `heard`: for the sounds CLAP has listened to, how close the description is to what each sounds like (cosine).
    static func rank(query: [Float], queryWords: [String], documents: [Document], heard: [Int64: Float] = [:],
                     limit: Int = 200) -> [Match] {
        var scored: [Int64: Float] = [:]
        for document in documents {
            let similarity = TextEmbedder.similarity(query, document.vector)
            var fraction: Float = 0
            if !queryWords.isEmpty {
                let matched = queryWords.filter { word in document.words.contains { $0.hasPrefix(word) } }.count
                fraction = Float(matched) / Float(queryWords.count)
            }
            guard similarity >= minimumSimilarity || fraction > 0 else { continue }
            scored[document.id] = similarity + wordBonus * fraction
        }
        for (id, cosine) in heard {
            let part = min(max((cosine - heardFloor) / heardRange, 0), 1)
            guard part > 0 else { continue }
            scored[id, default: 0] += heardWeight * part
        }
        let ordered = scored.sorted { (a: (key: Int64, value: Float), b: (key: Int64, value: Float)) -> Bool in
            a.value != b.value ? a.value > b.value : a.key < b.key
        }
        return ordered.prefix(limit).map { Match(id: $0.key, percent: Int((min($0.value, 1) * 100).rounded())) }
    }
}
