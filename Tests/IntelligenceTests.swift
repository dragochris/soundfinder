import Foundation

// Apple Intelligence's answers turned into rules: what a small model may get wrong is put right or left out. The
// model itself is not called here (it may be off, and its answers vary).

private func describe(_ rules: CollectionRules) -> [String] {
    rules.rules.map { "\($0.field.rawValue) \($0.op.rawValue) \($0.value)\($0.value2.isEmpty ? "" : "…" + $0.value2)" }
}

private func request(kind: String = "", role: String = "", instrument: String = "", genre: String = "", words: [String] = [],
                     minSeconds: Double = 0, maxSeconds: Double = 0, minBPM: Double = 0, maxBPM: Double = 0, key: String = "",
                     minYear: Int = 0, maxYear: Int = 0, minStars: Int = 0, days: Int = 0) -> AppleIntelligence.ListRequest {
    AppleIntelligence.ListRequest(name: "x", kind: kind, role: role, instrument: instrument, genre: genre, words: words,
                                  minSeconds: minSeconds, maxSeconds: maxSeconds, minBPM: minBPM, maxBPM: maxBPM, key: key,
                                  minYear: minYear, maxYear: maxYear, minStars: minStars, addedWithinDays: days)
}

private func testKeyNames(_ ctx: Context) async throws {
    let cases: [(String, String?)] = [("Am", "Am"), ("A minor", "Am"), ("la minore", "Am"), ("Do maggiore", "C"),
                                      ("Fa diesis minore", "F#m"), ("si bemolle", "Bb"), ("C#", "C#"), ("Db", "C#"),
                                      ("G#m", "Abm"), ("house", nil), ("", nil)]
    for (text, expected) in cases { equal(AppleIntelligence.keyName(text), expected, "“\(text)”") }
    equal(AppleIntelligence.keyName(inSentence: "pad di synth in Do maggiore"), "C", "read from an Italian sentence")
    check(AppleIntelligence.keyName(inSentence: "la pioggia sul tetto") == nil, "not every “la” is a key")
    equal(AppleIntelligence.numberText(":120"), "120", "numbers with something around them")
    equal(AppleIntelligence.numberText("0,5 s"), "0.5", "a decimal comma")
}

private func testRulesFromRequests(_ ctx: Context) async throws {
    equal(describe(AppleIntelligence.rules(for: request(genre: "house", minBPM: 120, maxBPM: 126), sentence: "brani house tra 120 e 126 BPM in La minore")),
          ["kind equals music", "genre contains house", "bpm between 120…126", "musicalKey equals Am"], "house in A minor")
    equal(describe(AppleIntelligence.rules(for: request(kind: "foley", instrument: "kick", words: ["kick", "punchy"], minSeconds: 0.5, maxSeconds: 0.5, minStars: 4))),
          ["kind equals music", "instrument equals kick", "name contains punchy", "duration lessThan 0.5", "rating greaterThan 3"],
          "an instrument is Music, the repeated word goes, the same length twice is “under”")
    equal(describe(AppleIntelligence.rules(for: request(kind: "foley", words: ["city"], minSeconds: 60, days: 7))),
          ["kind equals foley", "name contains city", "duration greaterThan 60", "addedWithin lessThan 7"], "city ambiences")
    equal(describe(AppleIntelligence.rules(for: request(genre: "techno", words: ["techno"], minYear: 1990, maxYear: 1999))),
          ["kind equals music", "genre contains techno", "year between 1990…1999"], "techno of the nineties")
    check(AppleIntelligence.rules(for: request()).rules.isEmpty, "nothing asked, no rules")
}

private func testRulesChecked(_ ctx: Context) async throws {
    let rules = AppleIntelligence.rules(from: [
        ("nonsense", "equals", "x", ""), ("kind", "equals", "Sound design", ""), ("kind", "equals", "ufo", ""),
        ("bpm", "between", "120", ""), ("bpm", "contains", "128", ""), ("duration", "lessThan", "short", ""),
        ("starred", "isTrue", "", ""), ("name", "contains", "  ", ""), ("musicalKey", "equals", "A minor", ""),
    ], matchAll: true)
    equal(describe(rules), ["kind equals design", "bpm lessThan 128", "starred isTrue 1", "musicalKey equals Am"],
          "unknown fields, values and incomplete ranges left out; a title taken for its value; a wrong operator replaced")
}

let intelligenceTests: [TestCase] = [
    ("key names", testKeyNames),
    ("rules from requests", testRulesFromRequests),
    ("proposed rules checked", testRulesChecked),
]
