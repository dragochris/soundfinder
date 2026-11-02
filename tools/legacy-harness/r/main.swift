import Foundation
let root = URL(fileURLWithPath: "/Users/dragochristian/Triennio")
var urls: [URL] = []
if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
    for case let u as URL in e where ["wav","flac","mp3","aif","aiff","m4a"].contains(u.pathExtension.lowercased()) {
        urls.append(u); if urls.count >= 60 { break }
    }
}
let items = urls.enumerated().map { SoundRepository.PendingAnalysis(id: Int64($0.offset), path: $0.element.path, modified: 0) }
let t0 = Date()
let res = await FeatureAnalyzer.analyze(items)
let dt = Date().timeIntervalSince(t0)
let ok = res.filter { $0.vector != nil }
print("files: \(items.count), analysed: \(ok.count), total \(String(format: "%.1f", dt)) s, \(String(format: "%.2f", dt / Double(items.count))) s/file")
let index = SimilarityIndex(entries: ok.map { ($0.item.id, $0.vector!) })
if let first = ok.first {
    print("reference: \(urls[Int(first.item.id)].lastPathComponent)")
    for m in index.rank(first.vector!).prefix(5) { print("  \(m.score)%  \(urls[Int(m.id)].lastPathComponent)") }
}
