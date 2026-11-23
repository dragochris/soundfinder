import Foundation

// The list's text rules, and the background reader that fetches what the list shows.

private func testListText(_ ctx: Context) async throws {
    equal(ListText.duration(nil), "–", "unknown")
    equal(ListText.duration(0), "0 s", "zero")
    equal(ListText.duration(-3), "0 s", "never negative")
    equal(ListText.duration(0.04), "<0.1 s", "shorter than a tenth")
    equal(ListText.duration(0.4), "0.4 s", "tenths under 10 s")
    equal(ListText.duration(6), "6 s", "whole seconds drop the decimal")
    equal(ListText.duration(6.04), "6 s", "rounded to a tenth first")
    equal(ListText.duration(6.2), "6.2 s", "6.2")
    equal(ListText.duration(9.96), "10 s", "rounds up into the next form")
    equal(ListText.duration(10), "10 s", "10")
    equal(ListText.duration(12.4), "12 s", "whole seconds up to a minute")
    equal(ListText.duration(59.4), "59 s", "59")
    equal(ListText.duration(59.6), "01:00", "rounds up into minutes")
    equal(ListText.duration(66), "01:06", "mm:ss")
    equal(ListText.duration(600), "10:00", "ten minutes")
    equal(ListText.duration(3_599.4), "59:59", "last second before an hour")
    equal(ListText.duration(3_599.6), "1:00:00", "an hour")
    equal(ListText.duration(3_606), "1:00:06", "h:mm:ss")
    equal(ListText.duration(36_061), "10:01:01", "ten hours")

    equal(ListText.nameWithoutExtension("Door slam 01.wav"), "Door slam 01", "extension removed")
    equal(ListText.nameWithoutExtension("Door.slam.01.wav"), "Door.slam.01", "only the last one")
    equal(ListText.nameWithoutExtension("noextension"), "noextension", "none to remove")
    equal(ListText.nameWithoutExtension("...Baby One More Time.mp3"), "...Baby One More Time", "leading dots stay")

    equal(ListText.sampleFormat(sampleRate: 44_100, bitDepth: 24), "44.1 · 24", "44.1 kHz 24 bit")
    equal(ListText.sampleFormat(sampleRate: 192_000, bitDepth: 32), "192 · 32", "192 kHz")
    equal(ListText.sampleFormat(sampleRate: 22_050, bitDepth: 16), "22.05 · 16", "22.05 kHz")
    equal(ListText.sampleFormat(sampleRate: 96_000, bitDepth: nil), "96", "no bit depth (lossy)")
    equal(ListText.sampleFormat(sampleRate: nil, bitDepth: 24), "", "no rate, nothing")

    equal(ListText.elapsed(14), "14 s", "seconds")
    equal(ListText.elapsed(192), "3 min 12 s", "minutes")
    equal(ListText.elapsed(3_900), "1 h 05 min", "hours")
    equal(ListText.remaining(3), "about 5 s", "a few seconds")
    equal(ListText.remaining(38), "about 40 s", "rounded to five")
    equal(ListText.remaining(61), "about 2 min", "rounded up to a minute")
    equal(ListText.remaining(3_700), "about 1 h 02 min", "hours")

    var named = Sound(id: 1, path: "/x/Door slam.wav", fileName: "Door slam.wav", format: "wav", duration: 1,
                      addedAt: Date(), library: "", folders: "", starred: false)
    equal(named.listName, "Door slam", "the file name without extension")
    named.title = "Heavy door"
    equal(named.listName, "Heavy door", "a title replaces it")
    equal(named.sampleFormatShort, "", "unknown format")
    named.sampleRate = 96_000
    named.bitDepth = 24
    equal(named.sampleFormatShort, "96 · 24", "short sample format")
    equal(named.sampleFormat, "96 kHz · 24 bit", "the long one stays for the tooltip")
}

private func insertSounds(_ db: DatabaseManager, _ names: [String]) throws {
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/Volumes/T/SFX', 1)")
    for name in names {
        try db.run(
            """
            INSERT INTO sounds(root_id, path, file_name, format, duration, file_size, file_mtime, added_at, library, folders)
            VALUES(1, ?, ?, 'wav', 1, 1, 1, 1, 'Lib', 'Lib')
            """,
            [.text("/Volumes/T/SFX/Lib/\(name)"), .text(name)])
    }
}

private func input(
    reload: Bool = true, query: String = "", tagIDs: Set<Int64> = [], playlistID: Int64? = nil, hidden: Bool = false
) -> RefreshInput {
    RefreshInput(
        reloadCatalog: reload, libraries: [], tags: [], categories: [], query: query,
        selectedTagIDs: tagIDs, selectedCategoryIDs: [], disabledLibraries: [], starredOnly: false, showHidden: hidden,
        showMissing: false, folder: nil, showRecents: false, suggestionFilter: nil, playlistID: playlistID,
        kind: nil, thesaurus: nil, wantsSpellingSuggestion: true)
}

/// A refresh gives what the repository's own search gives, drops selections that no longer exist, and
/// only loads the catalogue lists when asked.
private func testRefreshWork(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("refresh")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try insertSounds(db, ["rain.wav", "wind.wav", "door slam.wav"])
    try repo.addTag(named: "Weather/Rain", to: 1)

    let output = try RefreshWork.run(input(), repository: repo)
    equal(output.sounds.map(\.fileName), try repo.search(SearchQuery()).map(\.fileName), "same sounds as a plain search")
    equal(output.totalCount, 3, "total")
    equal(output.catalog?.tags.map(\.name).sorted() ?? [], ["Weather", "Weather/Rain"], "catalogue loaded")
    equal(output.catalog?.tagsBySound[1]?.map(\.name) ?? [], ["Weather/Rain"], "tags of each sound")
    equal(output.catalog?.libraries.map(\.name) ?? [], ["Lib"], "libraries")

    let cached = try RefreshWork.run(input(reload: false), repository: repo)
    check(cached.catalog == nil, "no catalogue reload when nothing changed")

    let searched = try RefreshWork.run(input(query: "door"), repository: repo)
    equal(searched.sounds.map(\.fileName), ["door slam.wav"], "the query applies")
    let none = try RefreshWork.run(input(query: "dorr"), repository: repo)
    equal(none.sounds.count, 0, "no match")
    equal(none.suggestion ?? "", "door", "spelling suggestion when nothing matches")

    let gone = try RefreshWork.run(input(tagIDs: [999], playlistID: 42, hidden: true), repository: repo)
    check(gone.selectedTagIDs.isEmpty, "a tag that does not exist is dropped from the selection")
    check(gone.playlistID == nil, "a playlist that does not exist is dropped")
    check(!gone.showHidden, "Hidden Clips with nothing hidden is switched off")
    equal(gone.sounds.count, 3, "and the list is the whole library")

    let tagged = try RefreshWork.run(input(tagIDs: [output.catalog!.tags.first { $0.name == "Weather" }!.id]), repository: repo)
    equal(tagged.sounds.map(\.fileName), ["rain.wav"], "a parent tag includes its children")

    // The sidebar's counts: starred, added this week, and each type.
    try db.run("UPDATE sounds SET starred = 1 WHERE id = 2")
    try db.run("UPDATE sounds SET kind = 'foley' WHERE id IN (1, 2)")
    try db.run("UPDATE sounds SET added_at = ? WHERE id = 3", [.double(Date().timeIntervalSince1970)])
    var typed = input()
    typed.kind = .foley
    let counted = try RefreshWork.run(typed, repository: repo)
    equal(counted.starredCount, 1, "starred count")
    equal(counted.recentCount, 1, "added in the last week")
    equal(counted.catalog?.kindCounts["foley"] ?? 0, 2, "sounds of a type")
    equal(counted.catalog?.kindCounts[""] ?? 0, 1, "not classified")
    equal(counted.sounds.map(\.fileName).sorted(), ["rain.wav", "wind.wav"], "the type item lists only that type")
}

/// The reader's own connection sees what the main connection has committed, and a refresh that was
/// replaced before its turn is skipped.
private func testListReader(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("reader")
    defer { try? FileManager.default.removeItem(at: dir) }
    let url = dir.appendingPathComponent("library.sqlite")
    let db = try DatabaseManager(url: url, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try insertSounds(db, ["rain.wav", "wind.wav"])
    let reader = try ListReader(url: url)

    var output = try await reader.run(input())
    equal(output?.sounds.count ?? -1, 2, "two sounds")
    equal(output?.sounds.first?.rating ?? -1, 0, "not rated")

    try repo.setRating(4, for: [1])
    try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, '/x/new.wav', 'new.wav', 'wav', 1, 1, 1)")
    output = try await reader.run(input())
    equal(output?.sounds.count ?? -1, 3, "a sound added on the main connection is seen")
    equal(output?.sounds.first { $0.fileName == "rain.wav" }?.rating ?? -1, 4, "and a rating")

    let skipped = Task { () -> RefreshOutput? in
        withUnsafeCurrentTask { $0?.cancel() }
        return try await reader.run(input())
    }
    let result = try await skipped.value
    check(result == nil, "a cancelled refresh is skipped")

    // Many refreshes queued behind each other all finish, in order.
    let tasks = (0..<5).map { index in Task { try await reader.run(input(query: index % 2 == 0 ? "rain" : "wind")) } }
    var counts: [Int] = []
    for task in tasks { counts.append(try await task.value?.sounds.count ?? -1) }
    equal(counts, [1, 1, 1, 1, 1], "queued refreshes")
}


private func makeSound(_ id: Int64, _ name: String, duration: Double = 1, rating: Int = 0) -> Sound {
    var sound = Sound(id: id, path: "/x/\(name)", fileName: name, format: "wav", duration: duration, addedAt: Date(),
                      library: "", folders: "", starred: false)
    sound.rating = rating
    return sound
}

/// Names sort the way the Finder sorts them, descending reverses, ties keep their order, the index matches.
private func testListSort(_ ctx: Context) async throws {
    let sounds = [
        makeSound(1, "Take 10.wav", duration: 3, rating: 2), makeSound(2, "take 2.wav", duration: 1, rating: 2),
        makeSound(3, "Éclair.wav", duration: 2), makeSound(4, "Take 1.wav", duration: 1, rating: 5),
    ]
    let byName = ListSort.sorted(sounds, by: "name", ascending: true)
    equal(byName.rows.map(\.id), [3, 4, 2, 1], "names: numbers count as numbers, case and accents are ignored")
    equal(ListSort.sorted(sounds, by: "name", ascending: false).rows.map(\.id), [1, 2, 4, 3], "descending")
    equal(byName.rows.map { byName.index[$0.id] ?? -1 }, [0, 1, 2, 3], "index agrees with the order")
    equal(ListSort.sorted(sounds, by: "duration", ascending: true).rows.map(\.id), [2, 4, 3, 1], "duration, ties keep their order")
    equal(ListSort.sorted(sounds, by: "duration", ascending: false).rows.map(\.id), [1, 3, 2, 4], "longest first, ties keep their order")
    equal(ListSort.sorted(sounds, by: "rating", ascending: false).rows.map(\.id), [4, 1, 2, 3], "rating")
    equal(ListSort.sorted(sounds, by: "tags", ascending: true).rows.map(\.id), [1, 2, 3, 4], "an unsortable column leaves the order alone")
    check(ListSort.isSortable("name") && !ListSort.isSortable("controls") && !ListSort.isSortable("tags"), "which columns sort")
    for column in ListSort.sortable { check(ListSort.ascending(column) != nil, "\(column) has a comparator") }
    for column in ["artist", "album", "genre", "year", "instrument", "pack", "scene", "take"] {
        check(ListSort.isSortable(column), "the rooms' own column \(column) sorts (it did not in Club)")
    }
    check(!ListSort.isSortable("label"), "no label column any more: the label colours the row")
    equal(ListSort.sorted([], by: "name", ascending: true).rows.count, 0, "empty list")
}


/// What the status bar says while a job runs, and when it is over.
private func testActivity(_ ctx: Context) async throws {
    let start = Date(timeIntervalSinceReferenceDate: 1_000_000)
    func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    var analysis = Activity(kind: .analysis, title: "Analyzing audio", unit: "sounds", total: 1_000, started: start)
    check(analysis.statusText(at: at(0)).hasPrefix("Analyzing audio · 0 of 1"), "just started: the count, no speed yet: \(analysis.statusText(at: at(0)))")
    check(!analysis.statusText(at: at(0)).contains("/s"), "no speed yet")
    analysis.done = 20
    check(analysis.rate(at: at(1)) == nil, "no speed in the first second")
    analysis.done = 100
    equal(analysis.rate(at: at(10)) ?? 0, 10, "100 sounds in 10 s")
    equal(analysis.fraction ?? -1, 0.1, "a tenth")
    equal(analysis.remaining(at: at(10)) ?? 0, 90, "900 left at 10/s")
    check(analysis.statusText(at: at(10)).hasPrefix("Analyzing audio · 100 of 1"), "counts: \(analysis.statusText(at: at(10)))")
    check(analysis.statusText(at: at(10)).hasSuffix("10/s · about 2 min left"), "speed and time left (90 s rounds up to 2 min): \(analysis.statusText(at: at(10)))")

    analysis.done = 5
    check(analysis.remaining(at: at(10)) == nil, "no estimate under 2 % (too early to tell)")
    analysis.done = 1_000
    check(analysis.remaining(at: at(10)) == nil, "no estimate when done")

    var scan = Activity(kind: .scan, title: "Scanning", detail: "SFX", unit: "files", started: start)
    equal(scan.statusText(at: at(1)), "Scanning SFX", "total unknown, nothing counted yet")
    scan.done = 12_408
    check(scan.fraction == nil, "no fraction without a total")
    let scanText = scan.statusText(at: at(5))
    check(scanText.hasPrefix("Scanning SFX · 12") && scanText.contains("files") && scanText.hasSuffix("5 s"), "unknown total shows time spent: \(scanText)")
    check(scan.remaining(at: at(5)) == nil, "no time left without a total")

    scan.finished = at(192)
    scan.summary = "Scanned SFX: 8 added, 2 missing"
    equal(scan.statusText(at: at(500)), "Scanned SFX: 8 added, 2 missing in 3 min 12 s", "a finished job says how long it took, whatever the clock says")
    equal(scan.elapsed(at: at(500)), 192, "elapsed stops at the end")
    check(scan.isFinished, "finished")
    equal(Activity(kind: .export, title: "Exporting", unit: "sounds", total: 0, started: start).fraction == nil ? 1 : 0, 1, "an empty job has no fraction")
}

/// Finder's View Options: the default is today's list, rows grow with text and icons, odd sizes fall back.
private func testListAppearance(_ ctx: Context) async throws {
    let standard = ListAppearance(textSize: 13, largeIcons: false)
    equal(standard.rowHeight, 22, "13 pt with small icons is the list as it was")
    check(ListAppearance(textSize: 16, largeIcons: false).rowHeight > standard.rowHeight, "larger text, taller rows")
    check(ListAppearance(textSize: 13, largeIcons: true).rowHeight > standard.rowHeight, "large icons, taller rows")
    check(ListAppearance(textSize: 13, largeIcons: true).iconSize > standard.iconSize, "large icons are larger")
    equal(ListAppearance(textSize: 40, largeIcons: false).textSize, 13, "a size Finder does not offer falls back to 13")
}

let listTests: [TestCase] = [
    ("list text", testListText),
    ("list appearance", testListAppearance),
    ("list sort", testListSort),
    ("activity", testActivity),
    ("refresh work", testRefreshWork),
    ("list reader", testListReader),
]
