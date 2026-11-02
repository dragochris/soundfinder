import Foundation
setbuf(stdout, nil)
func check(_ c: Bool, _ m: String) { print(c ? "PASS" : "FAIL", m); if !c { exit(1) } }
let base = "/private/tmp/claude-501/harness/nl"
let schema = URL(fileURLWithPath: CommandLine.arguments[1])

// ---- document text
check(TextEmbedder.words(in: "SPLC-6884_DoorCreakWood.215") == "splc door creak wood", "words: \(TextEmbedder.words(in: "SPLC-6884_DoorCreakWood.215"))")
check(TextEmbedder.words(in: "20250604 [155517] 03") == "", "numbers and dates dropped")
let doc = TextEmbedder.documentText(fileName: "BRS_Door_Wood_Solid.wav", folders: "Foley/Doors", library: "Foley",
    title: "", description: "Heavy oak door", keywords: "close", tags: ["slam"], categories: ["Doors"])
check(doc == "brs door wood solid foley doors foley Heavy oak door close slam Doors", "document text: \(doc)")
check(TextEmbedder.hash("a") == TextEmbedder.hash("a") && TextEmbedder.hash("a") != TextEmbedder.hash("b"), "stable hash")

// ---- model
let embedder = TextEmbedder()
check(embedder.isAvailable, "sentence embedding model available")
check(TextEmbedder.language(of: "una porta di legno che sbatte") == .italian, "italian detected")
check(TextEmbedder.language(of: "heavy wooden door slam") == .english, "english detected")
let a = embedder.vector(for: "explosion", language: .english)!
check(abs(TextEmbedder.similarity(a, a) - 1) < 1e-4, "self similarity 1")
let blast = embedder.vector(for: "big blast", language: .english)!
let creak = embedder.vector(for: "door creak", language: .english)!
check(TextEmbedder.similarity(a, blast) > TextEmbedder.similarity(a, creak), "explosion closer to blast than door creak")
let ita = embedder.vector(for: "esplosione", language: .italian)!
let itaFar = embedder.vector(for: "porta che cigola", language: .italian)!
let itaNear = embedder.vector(for: "scoppio fortissimo", language: .italian)!
check(TextEmbedder.similarity(ita, itaNear) > TextEmbedder.similarity(ita, itaFar), "italian model works")
check(embedder.vector(for: "", language: .english) == nil, "empty text -> nil")

// ---- ranker
func docs(_ items: [(Int64, String)]) -> [NaturalLanguageRanker.Document] {
    items.map { NaturalLanguageRanker.Document(id: $0.0, vector: embedder.vector(for: $0.1, language: .english)!,
                                               words: Set($0.1.split(separator: " ").map(String.init))) }
}
check(NaturalLanguageRanker.significantWords(in: "the heavy Door_Slam of wood") == ["heavy", "door", "slam", "wood"], "significant words: \(NaturalLanguageRanker.significantWords(in: "the heavy Door_Slam of wood"))")
let q = embedder.vector(for: "rain", language: .english)!
let corpus = docs([(1, "rain on window"), (2, "laser gun"), (3, "heavy drizzle")])
let ranked = NaturalLanguageRanker.rank(query: q, queryWords: ["rain"], documents: corpus)
check(ranked.first?.id == 1, "literal + semantic match leads: \(ranked)")
check(ranked.contains { $0.id == 3 } && !ranked.contains { $0.id == 2 }, "similar meaning kept, unrelated dropped: \(ranked)")
let lexical = NaturalLanguageRanker.rank(query: q, queryWords: ["laser"], documents: corpus)
check(lexical.contains { $0.id == 2 }, "a literal word match is kept even when meaning is far: \(lexical)")
let partial = docs([(10, "door wood"), (11, "door"), (12, "gravel")])
let pr = NaturalLanguageRanker.rank(query: embedder.vector(for: "wooden door", language: .english)!, queryWords: ["wooden", "door"], documents: partial)
check(pr.first?.id == 10 || pr.first?.id == 11, "door sounds first: \(pr)")
check(NaturalLanguageRanker.rank(query: q, queryWords: [], documents: []).isEmpty, "empty corpus")

// ---- storage + migration v1 -> v8
let dbURL = URL(fileURLWithPath: "\(base)/old.db")
try? FileManager.default.removeItem(at: dbURL)
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
p.arguments = [dbURL.path, ".read \(base)/v1.sql"]; try p.run(); p.waitUntilExit()
let db = try DatabaseManager(url: dbURL, schemaURL: schema)
let repo = SoundRepository(db: db)
check(try db.query("PRAGMA user_version") { Int($0.int(0)) }[0] == 8, "migrated v1 -> v8")

let pending = try repo.pendingEmbeddings()
check(pending.count == 5, "all sounds pending")
let results = await TextEmbedder.embed(pending)
let textByID = Dictionary(uniqueKeysWithValues: pending.map { ($0.id, $0.text) })
check(results.count == 5 && results.allSatisfy { r in r.hash == TextEmbedder.hash(textByID[r.id]!) }, "embedded with hashes")
try repo.saveEmbeddings(results)
check(try repo.pendingEmbeddings().isEmpty, "none pending after save")
let en = try repo.embeddings(language: .english)
check(en.count == 5 && en[0].vector.count == 512, "english vectors stored (\(en.count) x \(en.first?.vector.count ?? 0))")
let itV = try repo.embeddings(language: .italian)
check(itV.first?.vector.count == 640, "italian vectors stored")

// description edit -> only that sound becomes pending
try db.run("UPDATE sounds SET description = 'completely different words about thunder' WHERE file_name = 'Rain.wav'")
let again = try repo.pendingEmbeddings()
check(again.count == 1 && again[0].text.contains("thunder"), "edited description makes one sound pending")
try repo.saveEmbeddings(await TextEmbedder.embed(again))
check(try repo.pendingEmbeddings().isEmpty, "re-embedded")

// tag change also counts
try db.run("INSERT INTO tags(name) VALUES('splash')")
try db.run("INSERT INTO sound_tags(sound_id, tag_id) VALUES(1, 1)")
check(try repo.pendingEmbeddings().count == 1, "tag change makes a sound pending")

// end to end ranking over the stored vectors
let sources = try repo.embeddings(language: .english)
let query = embedder.vector(for: "thunder storm", language: .english)!
let words = Dictionary(uniqueKeysWithValues: try repo.embeddingSources().map { ($0.id, Set($0.text.split(separator: " ").map(String.init))) })
let top = NaturalLanguageRanker.rank(query: query, queryWords: ["thunder", "storm"], documents: sources.map { NaturalLanguageRanker.Document(id: $0.id, vector: $0.vector, words: words[$0.id] ?? []) })
let rain = try repo.search(SearchQuery.parse("rain")).first!
check(top.first?.id == rain.id, "'thunder storm' finds the sound whose description mentions thunder: \(top.prefix(2))")
