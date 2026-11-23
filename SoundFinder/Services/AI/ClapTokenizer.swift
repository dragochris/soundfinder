import Foundation

/// RoBERTa's byte-level BPE, as CLAP's text model was trained with: `<s>` + tokens + `</s>`, at most 512.
nonisolated final class ClapTokenizer: @unchecked Sendable {
    static let length = 512
    static let start: Int32 = 0, pad: Int32 = 1, end: Int32 = 2, unknown: Int32 = 3

    private let vocabulary: [String: Int32]
    private let ranks: [String: Int]   // "a b" → order of the merge
    private let pattern = try! NSRegularExpression(
        pattern: #"'s|'t|'re|'ve|'m|'ll|'d| ?\p{L}+| ?\p{N}+| ?[^\s\p{L}\p{N}]+|\s+(?!\S)|\s+"#)
    private var cache: [String: [Int32]] = [:]
    private let lock = NSLock()

    /// Each byte as the printable character GPT-2's vocabulary spells it with (a space is "Ġ").
    private static let byteCharacters: [Character] = {
        var printable = Array(33...126) + Array(161...172) + Array(174...255)
        var characters = printable.map { Character(Unicode.Scalar($0)!) }
        var extra = 0
        for byte in 0..<256 where !printable.contains(byte) {
            printable.append(byte)
            characters.append(Character(Unicode.Scalar(256 + extra)!))
            extra += 1
        }
        var table = [Character](repeating: " ", count: 256)
        for (byte, character) in zip(printable, characters) { table[byte] = character }
        return table
    }()

    init(vocabulary url: URL, merges mergesURL: URL) throws {
        vocabulary = try JSONDecoder().decode([String: Int32].self, from: Data(contentsOf: url))
        let lines = try String(contentsOf: mergesURL, encoding: .utf8).split(separator: "\n")
        var ranks: [String: Int] = [:]
        for (index, line) in lines.enumerated() where !line.hasPrefix("#version") { ranks[String(line)] = index }
        self.ranks = ranks
    }

    /// Token ids and the attention mask, both padded to 512.
    func encode(_ text: String) -> (ids: [Int32], mask: [Int32]) {
        var ids: [Int32] = [Self.start]
        let range = NSRange(text.startIndex..., in: text)
        for match in pattern.matches(in: text, range: range) {
            guard let piece = Range(match.range, in: text) else { continue }
            ids += word(String(text[piece]))
            if ids.count >= Self.length - 1 { break }
        }
        ids = Array(ids.prefix(Self.length - 1)) + [Self.end]
        let mask = [Int32](repeating: 1, count: ids.count) + [Int32](repeating: 0, count: Self.length - ids.count)
        return (ids + [Int32](repeating: Self.pad, count: Self.length - ids.count), mask)
    }

    private func word(_ text: String) -> [Int32] {
        lock.lock(); defer { lock.unlock() }
        if let known = cache[text] { return known }
        var parts = text.utf8.map { String(Self.byteCharacters[Int($0)]) }
        while parts.count > 1 {
            var best: (rank: Int, index: Int)?
            for index in 0..<(parts.count - 1) {
                if let rank = ranks[parts[index] + " " + parts[index + 1]], rank < (best?.rank ?? .max) { best = (rank, index) }
            }
            guard let best else { break }
            let (left, right) = (parts[best.index], parts[best.index + 1])
            var merged: [String] = []
            var index = 0
            while index < parts.count {
                if index < parts.count - 1, parts[index] == left, parts[index + 1] == right {
                    merged.append(left + right)
                    index += 2
                } else {
                    merged.append(parts[index])
                    index += 1
                }
            }
            parts = merged
        }
        let ids = parts.map { vocabulary[$0] ?? Self.unknown }
        cache[text] = ids
        return ids
    }
}
