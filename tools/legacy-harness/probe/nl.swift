import NaturalLanguage
import Foundation

func clean(_ name: String) -> String {
    var s = (name as NSString).deletingPathExtension
    s = s.replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: ".", with: " ")
    // split camelCase
    var out = ""
    var prev: Character = " "
    for c in s { if c.isUppercase && prev.isLowercase { out.append(" ") }; out.append(c); prev = c }
    let words = out.split(separator: " ").filter { w in w.contains(where: { $0.isLetter }) }
    return words.joined(separator: " ").lowercased()
}
let root = URL(fileURLWithPath: "/Users/dragochristian/Triennio")
var names: [(String, String)] = []
if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
    for case let u as URL in e where ["wav","flac","mp3","aif","aiff","m4a"].contains(u.pathExtension.lowercased()) {
        let t = clean(u.lastPathComponent)
        if !t.isEmpty { names.append((u.lastPathComponent, t)) }
    }
}
print("docs:", names.count)
let emb = NLEmbedding.sentenceEmbedding(for: .english)!
let t0 = Date()
func norm(_ v: [Double]) -> [Float] { let n = sqrt(v.reduce(0) { $0 + $1 * $1 }); return v.map { Float($0 / max(n, 1e-9)) } }
var vecs: [[Float]?] = names.map { emb.vector(for: $0.1).map(norm) }
print("embedded in \(String(format: "%.2f", Date().timeIntervalSince(t0))) s, missing: \(vecs.filter { $0 == nil }.count)")
for q in ["heavy door slam", "explosion", "rain", "footsteps on gravel", "synth level up", "game over jingle", "microphone noise", "vinyl turntable"] {
    guard let qv = emb.vector(for: q).map(norm) else { print(q, ": no vector"); continue }
    var scored: [(Float, String)] = []
    for (i, v) in vecs.enumerated() { if let v { scored.append((zip(qv, v).reduce(0) { $0 + $1.0 * $1.1 }, names[i].0)) } }
    scored.sort { $0.0 > $1.0 }
    print("\n\"\(q)\"")
    for s in scored.prefix(4) { print(String(format: "  %.2f  %@", s.0, s.1)) }
    print(String(format: "  median %.2f", scored[scored.count / 2].0))
}
