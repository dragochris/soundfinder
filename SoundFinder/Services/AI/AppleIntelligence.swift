import Foundation
import FoundationModels

/// Apple Intelligence's on-device language model (it runs on this Mac; nothing leaves it), for what is about words:
/// turning a description into search words, and a sentence into a smart list. Nothing here is used when the Mac does
/// not have Apple Intelligence (off, not supported, or the model still downloading).
nonisolated enum AppleIntelligence {
    static var isAvailable: Bool {
        if case .available = SystemLanguageModel.default.availability { return true }
        return false
    }

    // MARK: - Search

    @Generable
    struct SearchWords {
        @Guide(description: "3 to 8 short English words or two-word terms a sound-effects or music library would use for this sound: the sound itself, its source, material, place and character, with common synonyms. Leave out what must not be heard entirely: no words for it and none for its absence (never \"silence\" or \"no thunder\").", .count(1...10))
        var words: [String]
    }

    /// Search words for a description in any language ("pioggia leggera su un tetto di lamiera" → light rain, metal
    /// roof, tin roof…).
    static func searchWords(for description: String) async throws -> [String] {
        let session = LanguageModelSession(instructions: """
            You help people find sounds in a sound library. Turn what they describe, in any language, into English search \
            words.
            """)
        let answer = try await session.respond(to: description, generating: SearchWords.self)
        return answer.content.words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
    }

    // MARK: - Smart lists

    /// What a request for a list asks for, slot by slot: easier for a small model than free rules, and turned into
    /// rules by the app (`rules(for:)`).
    @Generable
    struct ListRequest {
        @Guide(description: "A short name for the list, in the language of the request")
        var name: String
        @Guide(description: "foley for recorded sounds (ambiences, field recordings, foley), design for sounds made from scratch, processed for recorded then processed, music for music; empty when not said", .anyOf(["", "foley", "design", "processed", "music"]))
        var kind: String
        @Guide(description: "track for whole songs, sample for loops and one-shots; empty when not said", .anyOf(["", "track", "sample"]))
        var role: String
        @Guide(description: "The instrument of a sample when one is named; empty when not", .anyOf([""] + Instrument.allCases.map(\.rawValue)))
        var instrument: String
        @Guide(description: "A musical genre in English (house, techno, jazz…); empty when none")
        var genre: String
        @Guide(description: "English words for the subject, place or source (rain, city, door); no genres, instruments, numbers or types", .count(0...3))
        var words: [String]
        @Guide(description: "Shortest length in seconds (a minute is 60); 0 when not said")
        var minSeconds: Double
        @Guide(description: "Longest length in seconds (half a second is 0.5); 0 when not said")
        var maxSeconds: Double
        @Guide(description: "Lowest tempo in BPM; 0 when not said")
        var minBPM: Double
        @Guide(description: "Highest tempo in BPM; 0 when not said")
        var maxBPM: Double
        @Guide(description: "The key in letters, minor with m (A minor is Am, C sharp major is C#); empty when not said")
        var key: String
        @Guide(description: "Earliest release year (the nineties start in 1990); 0 when not said")
        var minYear: Int
        @Guide(description: "Latest release year (the nineties end in 1999); 0 when not said")
        var maxYear: Int
        @Guide(description: "Fewest stars, 0 to 5; 0 when not said")
        var minStars: Int
        @Guide(description: "Added in the last so many days (a week is 7); 0 when not said")
        var addedWithinDays: Int
    }

    /// A smart list's name and rules from a sentence ("tracce house tra 120 e 126 BPM in La minore"), in any
    /// language.
    static func smartList(from sentence: String) async throws -> (name: String, rules: CollectionRules) {
        let session = LanguageModelSession(instructions: """
            You read a request for a list of sounds from a sound and music library, in any language, and fill in what it \
            asks for. Leave empty (or 0) what it does not say.
            """)
        let request = try await session.respond(to: sentence, generating: ListRequest.self).content
        let name = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name.isEmpty ? String(sentence.prefix(40)) : name, rules(for: request, sentence: sentence))
    }

    /// The rules for what a request asks (a sound must pass all of them), checked like any proposed rule. What a small
    /// model gets wrong is put right: an instrument is Music, words that repeat the instrument, the genre or a note
    /// are left out, a key in Italian ("La minore", also read from the sentence) becomes "Am", a length "between" the
    /// same two values is "under" it.
    static func rules(for request: ListRequest, sentence: String = "") -> CollectionRules {
        var proposed: [(field: String, op: String, value: String, value2: String)] = []
        func add(_ field: RuleField, _ op: RuleOperator, _ value: String, _ value2: String = "") {
            proposed.append((field.rawValue, op.rawValue, value, value2))
        }
        func number(_ value: Double) -> String { value == value.rounded() ? String(Int(value)) : String(value) }
        let instrument = Instrument(rawValue: request.instrument)
        let musical = instrument != nil || request.role == "sample" || request.role == "track" || !request.genre.isEmpty
        if musical { add(.kind, .equals, "music") } else if !request.kind.isEmpty { add(.kind, .equals, request.kind) }
        if let instrument { add(.instrument, .equals, instrument.rawValue) }
        if !request.genre.isEmpty { add(.genre, .contains, request.genre) }
        let key = keyName(inSentence: sentence) ?? keyName(request.key)
        let repeated = Set([request.instrument, instrument?.title ?? "", request.genre, request.kind].map { $0.lowercased() })
            .union(Instrument.words.first { $0.0 == instrument }?.1 ?? [])
            .union(solfege.map(\.name))
        for word in request.words {
            let trimmed = word.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !repeated.contains(trimmed.lowercased()) else { continue }
            add(.name, .contains, trimmed)
        }
        switch (request.minSeconds > 0, request.maxSeconds > 0) {
        case (true, true) where request.minSeconds >= request.maxSeconds: add(.duration, .lessThan, number(request.maxSeconds))
        case (true, true): add(.duration, .between, number(request.minSeconds), number(request.maxSeconds))
        case (true, false): add(.duration, .greaterThan, number(request.minSeconds))
        case (false, true): add(.duration, .lessThan, number(request.maxSeconds))
        default: break
        }
        switch (request.minBPM > 0, request.maxBPM > 0) {
        case (true, true): add(.bpm, .between, number(request.minBPM), number(request.maxBPM))
        case (true, false): add(.bpm, .greaterThan, number(request.minBPM))
        case (false, true): add(.bpm, .lessThan, number(request.maxBPM))
        default: break
        }
        if let key { add(.musicalKey, .equals, key) }
        switch (request.minYear > 0, request.maxYear > 0) {
        case (true, true): add(.year, .between, String(request.minYear), String(request.maxYear))
        case (true, false): add(.year, .greaterThan, String(request.minYear - 1))
        case (false, true): add(.year, .lessThan, String(request.maxYear + 1))
        default: break
        }
        if request.minStars > 0 { add(.rating, .greaterThan, String(request.minStars - 1)) }
        if request.addedWithinDays > 0 { add(.addedWithin, .lessThan, String(request.addedWithinDays)) }
        return rules(from: proposed, matchAll: true)
    }

    /// The rules the model proposed, kept only where the field exists, the operator fits it and the value is one the
    /// field takes (a choice by its value or its title, a number, a non-empty text).
    static func rules(from proposed: [(field: String, op: String, value: String, value2: String)], matchAll: Bool) -> CollectionRules {
        var rules: [CollectionRule] = []
        for item in proposed {
            guard let field = RuleField(rawValue: item.field) else { continue }
            let op = RuleOperator(rawValue: item.op).flatMap { field.operators.contains($0) ? $0 : nil } ?? field.operators[0]
            let value = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
            switch field.valueType {
            case .choice:
                let wanted = value.lowercased()
                guard let choice = field.choices.first(where: { $0.value.lowercased() == wanted || $0.title.lowercased() == wanted })
                    ?? field.choices.first(where: { $0.title.lowercased().hasPrefix(wanted) && !wanted.isEmpty }) else { continue }
                rules.append(CollectionRule(field: field, op: op, value: choice.value))
            case .number:
                guard let first = numberText(value) else { continue }
                let second = numberText(item.value2)
                if op == .between, second == nil { continue }
                rules.append(CollectionRule(field: field, op: op, value: first, value2: op == .between ? second ?? "" : ""))
            case .flag:
                rules.append(CollectionRule(field: field, op: op, value: "1"))
            case .text:
                guard !value.isEmpty else { continue }
                rules.append(CollectionRule(field: field, op: op, value: value))
            }
        }
        return CollectionRules(matchAll: matchAll, rules: rules)
    }

    /// Italian note names and their English letters.
    private static let solfege: [(name: String, letter: String)] = [
        ("do", "C"), ("re", "D"), ("mi", "E"), ("fa", "F"), ("sol", "G"), ("la", "A"), ("si", "B"),
    ]

    /// "Am", "A minor", "C#", "La minore", "Fa diesis maggiore", "si bemolle" as the app writes keys ("Am", "F#", "Bb");
    /// nil when it is not a key.
    static func keyName(_ text: String) -> String? {
        let words = text.lowercased().replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
            .split(whereSeparator: { $0 == " " || $0 == "-" }).map(String.init)
        guard let first = words.first else { return nil }
        var root: String
        if let note = solfege.first(where: { $0.name == first }) {
            root = note.letter
        } else if let letter = first.first, "abcdefg".contains(letter) {
            root = String(letter).uppercased()
            let rest = first.dropFirst()
            if rest.hasPrefix("#") { root += "#" } else if rest.hasPrefix("b") { root += "b" }
            if rest.hasSuffix("m") && !rest.hasSuffix("maj") { root += "m" }
            if first.count > 3 { return nil }   // a word that starts with a letter, not a key
        } else {
            return nil
        }
        let rest = Set(words.dropFirst())
        if !rest.isDisjoint(with: ["diesis", "sharp", "#"]) { root = root.replacingOccurrences(of: "m", with: "") + "#" + (root.hasSuffix("m") ? "m" : "") }
        if !rest.isDisjoint(with: ["bemolle", "flat"]) { root = root.replacingOccurrences(of: "m", with: "") + "b" + (root.hasSuffix("m") ? "m" : "") }
        if !rest.isDisjoint(with: ["minore", "minor", "min"]) && !root.hasSuffix("m") { root += "m" }
        // the app's spelling: sharps as it names them, else the flat
        let names = ProjectKey.all
        if names.contains(root) { return root }
        let enharmonic = ["Db": "C#", "D#": "Eb", "Gb": "F#", "G#": "Ab", "A#": "Bb", "Dbm": "C#m", "D#m": "Ebm", "Gbm": "F#m", "G#m": "Abm", "A#m": "Bbm"]
        return enharmonic[root].flatMap { names.contains($0) ? $0 : nil }
    }

    /// A key named in Italian in the sentence itself ("… in La minore"), which a small model often misses.
    static func keyName(inSentence sentence: String) -> String? {
        let pattern = #"(?i)\b(do|re|mi|fa|sol|la|si)(\s+(diesis|bemolle))?\s+(maggiore|minore)\b"#
        guard let range = sentence.range(of: pattern, options: .regularExpression) else { return nil }
        return keyName(String(sentence[range]))
    }

    /// The first number in a text (":120" and "120 BPM" are 120).
    static func numberText(_ text: String) -> String? {
        guard let range = text.range(of: #"-?\d+([.,]\d+)?"#, options: .regularExpression) else { return nil }
        return text[range].replacingOccurrences(of: ",", with: ".")
    }
}
