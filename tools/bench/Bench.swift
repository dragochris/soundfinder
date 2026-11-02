import Foundation

// Synthetic catalogue + timings of the queries behind the library window. Not part of the app.

@main
struct Bench {
    static func main() throws {
        setvbuf(stdout, nil, _IOLBF, 0)
        let arguments = CommandLine.arguments
        let schema = URL(fileURLWithPath: arguments[1])
        let count = Int(arguments[2]) ?? 100_000
        let folder = URL(fileURLWithPath: arguments[3], isDirectory: true)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let db = try DatabaseManager(url: folder.appendingPathComponent("library.sqlite"), schemaURL: schema)
        let repo = SoundRepository(db: db)

        try time("build \(count) sounds") { try populate(db, count: count) }

        let words = ["door", "slam", "wood", "metal", "rain", "wind", "impact", "whoosh", "foley", "step"]
        try time("search: everything") { _ = try repo.search(SearchQuery(), limit: 1_000_000) }
        try time("search: everything, first 1000") { _ = try repo.search(SearchQuery(), limit: 1_000) }
        try time("search: \"door\"") { _ = try repo.search(SearchQuery.parse("door", knownLibraries: []), limit: 1_000_000) }
        try time("search: \"door slam -metal\"") {
            _ = try repo.search(SearchQuery.parse("door slam -metal", knownLibraries: []), limit: 1_000_000)
        }
        try time("libraries()") { _ = try repo.libraries() }
        try time("tags()") { _ = try repo.tags() }
        try time("categories()") { _ = try repo.categories() }
        try time("tagsBySound()") { _ = try repo.tagsBySound() }
        try time("categoriesBySound()") { _ = try repo.categoriesBySound() }
        try time("playlists()") { _ = try repo.playlists() }
        try time("totalCount + hidden + missing") {
            _ = try repo.totalCount(); _ = try repo.hiddenCount(); _ = try repo.missingCount()
        }
        try time("knownFiles(root 1)") { _ = try repo.knownFiles(rootID: 1) }
        try time("pendingAnalysis()") { _ = try repo.pendingAnalysis() }
        try time("suggestion (did you mean)") { _ = try repo.suggestion(for: "dorr") }
        _ = words
        print("catalogue left at \(folder.path)")
    }

    @discardableResult
    static func time<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let start = Date()
        let result = try body()
        let ms = Date().timeIntervalSince(start) * 1000
        print(String(format: "%8.1f ms  %@", ms, label))
        return result
    }

    static func populate(_ db: DatabaseManager, count: Int) throws {
        let words = ["door", "slam", "wood", "metal", "rain", "wind", "impact", "whoosh", "foley", "step",
                     "glass", "water", "fire", "crowd", "engine", "car", "bird", "forest", "city", "room"]
        let libraries = (1...40).map { "Library \($0)" }
        var seed: UInt64 = 42
        func next() -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int(seed >> 33) }
        try db.transaction {
            try db.run("INSERT INTO library_roots(path, added_at) VALUES('/Volumes/NotMounted/SFX', 1)")
            for index in 0..<200 { try db.run("INSERT INTO tags(name) VALUES(?)", [.text("tag\(index)")]) }
            for index in 0..<60 {
                try db.run("INSERT INTO categories(code, label) VALUES(?, ?)", [.text("CAT\(index)"), .text("Category \(index)")])
            }
            for index in 0..<20 { try db.run("INSERT INTO playlists(name, created_at) VALUES(?, 1)", [.text("Playlist \(index)")]) }
            for index in 0..<count {
                let library = libraries[next() % libraries.count]
                let folders = "\(library)/\(words[next() % words.count])/\(words[next() % words.count])"
                let name = "\(words[next() % words.count])_\(words[next() % words.count])_\(index).wav"
                try db.run(
                    """
                    INSERT INTO sounds(root_id, path, file_name, format, duration, sample_rate, channels, bit_depth,
                                       file_size, file_mtime, added_at, library, folders, starred, description, fingerprint)
                    VALUES(1, ?, ?, 'wav', ?, 48000, ?, 24, ?, 1, ?, ?, ?, ?, ?, ?)
                    """,
                    [.text("/Volumes/NotMounted/SFX/\(folders)/\(name)"), .text(name), .double(Double(next() % 30_000) / 1000),
                     .int(Int64(1 + next() % 2)), .int(Int64(next() % 50_000_000)), .double(Double(index)),
                     .text(library), .text(folders), .int(next() % 20 == 0 ? 1 : 0),
                     .text("\(words[next() % words.count]) \(words[next() % words.count]) recording"),
                     .text("\(index):fp")])
                let id = Int64(index + 1)
                for _ in 0..<3 {
                    try db.run("INSERT OR IGNORE INTO sound_tags(sound_id, tag_id) VALUES(?, ?)", [.int(id), .int(Int64(1 + next() % 200))])
                }
                if next() % 2 == 0 {
                    try db.run("INSERT OR IGNORE INTO sound_categories(sound_id, category_id) VALUES(?, ?)", [.int(id), .int(Int64(1 + next() % 60))])
                }
                if next() % 50 == 0 {
                    try db.run(
                        "INSERT OR IGNORE INTO playlist_sounds(playlist_id, sound_id, position, added_at) VALUES(?, ?, ?, 1)",
                        [.int(Int64(1 + next() % 20)), .int(id), .int(id)])
                }
            }
        }
    }
}
