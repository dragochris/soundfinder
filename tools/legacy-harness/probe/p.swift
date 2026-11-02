import NaturalLanguage
import Foundation
for lang in [NLLanguage.english, .italian] {
    let s = NLEmbedding.sentenceEmbedding(for: lang)
    let w = NLEmbedding.wordEmbedding(for: lang)
    print(lang.rawValue, "sentence:", s != nil ? "dim \(s!.dimension)" : "none", "word:", w != nil ? "dim \(w!.dimension)" : "none")
}
if let e = NLEmbedding.sentenceEmbedding(for: .english) {
    func d(_ a: String, _ b: String) -> Double { e.distance(between: a, and: b) }
    print("explosion vs big blast:", d("explosion", "big blast"))
    print("explosion vs door creak:", d("explosion", "door creak"))
    print("heavy wooden door slam vs door slam wood:", d("heavy wooden door slam", "door slam wood"))
    print("heavy wooden door slam vs rain on window:", d("heavy wooden door slam", "rain on window"))
    print("footsteps on gravel vs walking on stones:", d("footsteps on gravel", "walking on stones"))
    print("footsteps on gravel vs laser beam:", d("footsteps on gravel", "laser beam"))
}
