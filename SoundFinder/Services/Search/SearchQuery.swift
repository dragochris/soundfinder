import Foundation

/// A search string parsed with Soundly's documented syntax:
///
///     door slam            all words must match (as prefixes)
///     -metal               exclude sounds containing "metal"
///     "door slam"          exact phrase
///     golden era: cat      "cat" only inside the library "Golden Era"
///     anno1:               everything in the library "anno1"
nonisolated struct SearchQuery: Equatable, Sendable {
    enum Term: Hashable, Sendable {
        case word(String)        // lowercase letters/digits, matched as a prefix
        case phrase([String])    // exact consecutive words
    }

    struct Scoped: Equatable, Sendable {
        /// Library name as typed, or the exact known name when `isExactName`.
        var library: String
        var isExactName: Bool
        var term: Term?
    }

    var include: [Term] = []
    var exclude: [Term] = []
    var scoped: [Scoped] = []

    var isEmpty: Bool { include.isEmpty && exclude.isEmpty && scoped.isEmpty }

    /// Lowercased words of a string, split on anything that is not a letter or digit.
    static func tokens(in text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    // MARK: - Parsing

    private enum Item {
        case word(String), phrase(String), library(String)
        case notWord(String), notPhrase(String)
    }

    /// - Parameter knownLibraries: names of existing libraries, used so that a library name
    ///   with spaces ("golden era library: cat") can be told apart from ordinary search words.
    static func parse(_ text: String, knownLibraries: [String] = []) -> SearchQuery {
        let items = scan(text)
        let known = knownLibraries.map { (name: $0, key: tokens(in: $0).joined(separator: " ")) }

        var query = SearchQuery()
        // How many of the last `include` entries are plain words typed one right after another.
        var trailingWords = 0
        var index = 0

        func term(from text: String, forceExact: Bool) -> Term? {
            let words = tokens(in: text)
            switch words.count {
            case 0: return nil
            case 1: return forceExact ? .phrase(words) : .word(words[0])
            default: return .phrase(words)
            }
        }

        while index < items.count {
            defer { index += 1 }
            switch items[index] {
            case .word(let text):
                if let found = term(from: text, forceExact: false) {
                    query.include.append(found)
                    if case .word = found { trailingWords += 1 } else { trailingWords = 0 }
                }
            case .phrase(let text):
                if let found = term(from: text, forceExact: true) { query.include.append(found) }
                trailingWords = 0
            case .notWord(let text):
                if let found = term(from: text, forceExact: false) { query.exclude.append(found) }
            case .notPhrase(let text):
                if let found = term(from: text, forceExact: true) { query.exclude.append(found) }
            case .library(let typed):
                let typedWords = tokens(in: typed)
                guard !typedWords.isEmpty else { continue }

                // Try to extend the name leftwards with preceding words, longest match first.
                var chosen: (name: String, exact: Bool, take: Int)?
                for take in stride(from: min(3, trailingWords), through: 0, by: -1) {
                    let before = query.include.suffix(take).compactMap { term -> String? in
                        if case .word(let word) = term { return word }
                        return nil
                    }
                    let candidate = (before + typedWords).joined(separator: " ")
                    if let match = known.first(where: { $0.key == candidate }) {
                        chosen = (match.name, true, take)
                        break
                    }
                }
                let resolved = chosen ?? (typedWords.joined(separator: " "), false, 0)
                query.include.removeLast(resolved.take)
                trailingWords = 0

                // The next word or phrase, if any, is searched inside that library.
                var scopedTerm: Term?
                if index + 1 < items.count {
                    switch items[index + 1] {
                    case .word(let text):
                        scopedTerm = term(from: text, forceExact: false)
                        if scopedTerm != nil { index += 1 }
                    case .phrase(let text):
                        scopedTerm = term(from: text, forceExact: true)
                        if scopedTerm != nil { index += 1 }
                    default: break
                    }
                }
                query.scoped.append(
                    Scoped(library: resolved.name, isExactName: resolved.exact, term: scopedTerm))
            }
        }
        return query
    }

    private static func scan(_ text: String) -> [Item] {
        let chars = Array(text)
        var items: [Item] = []
        var i = 0
        while i < chars.count {
            if chars[i].isWhitespace { i += 1; continue }

            var negated = false
            if chars[i] == "-", i + 1 < chars.count, !chars[i + 1].isWhitespace {
                negated = true
                i += 1
            }
            if i < chars.count, chars[i] == "\"" {
                i += 1
                var phrase = ""
                while i < chars.count, chars[i] != "\"" { phrase.append(chars[i]); i += 1 }
                i += 1  // closing quote, or past the end for an unterminated one
                items.append(negated ? .notPhrase(phrase) : .phrase(phrase))
                continue
            }

            var word = ""
            while i < chars.count, !chars[i].isWhitespace, chars[i] != "\"" {
                word.append(chars[i])
                i += 1
            }
            if negated {
                items.append(.notWord(word))
            } else if let colon = word.firstIndex(of: ":"), colon != word.startIndex {
                items.append(.library(String(word[..<colon])))
                let rest = String(word[word.index(after: colon)...])
                if !rest.isEmpty { items.append(.word(rest)) }
            } else {
                items.append(.word(word))
            }
        }
        return items
    }

    // MARK: - FTS5 expressions

    /// MATCH expression for everything that must be present, or nil if there is nothing to match.
    func matchExpression(thesaurus: Thesaurus?) -> String? {
        var parts = include.map { Self.expression($0, thesaurus: thesaurus) }
        parts += scoped.compactMap(\.term).map { Self.expression($0, thesaurus: thesaurus) }
        return parts.isEmpty ? nil : parts.joined(separator: " AND ")
    }

    /// MATCH expression for sounds to leave out. Exact words, not prefixes: `-door` keeps "doorbell".
    func exclusionExpression() -> String? {
        let parts = exclude.map(Self.exact)
        return parts.isEmpty ? nil : parts.joined(separator: " OR ")
    }

    private static func expression(_ term: Term, thesaurus: Thesaurus?) -> String {
        switch term {
        case .word(let word):
            var alternatives = ["\"\(word)\"*"]
            for synonym in thesaurus?.synonyms(for: word) ?? [] {
                alternatives.append("\"\(synonym)\"")
            }
            return alternatives.count == 1 ? alternatives[0] : "(" + alternatives.joined(separator: " OR ") + ")"
        case .phrase:
            return exact(term)
        }
    }

    private static func exact(_ term: Term) -> String {
        switch term {
        case .word(let word): return "\"\(word)\""
        case .phrase(let words): return "\"\(words.joined(separator: " "))\""
        }
    }
}
