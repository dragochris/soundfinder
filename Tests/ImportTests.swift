import Foundation

// Import: name-based proposals, the import plan, watched folders.

private func item(_ path: String, duration: Double? = nil) -> SuggestionEngine.Item {
    SuggestionEngine.Item(
        soundID: 1, fileName: (path as NSString).lastPathComponent,
        folders: (path as NSString).deletingLastPathComponent, duration: duration)
}

/// Types are proposed only when the names say something clear.
private func testKindProposals(_ ctx: Context) async throws {
    equal(SuggestionEngine.kind(for: item("Pack/Loops/Bass_Cmin_120BPM.wav"))?.kind, .music, "loops, key and tempo")
    equal(SuggestionEngine.kind(for: item("Library/Ambiences/City Night/traffic_01.wav"))?.kind, .foley, "ambiences")
    equal(SuggestionEngine.kind(for: item("SFX/Whooshes/Whoosh_Fast_03.wav"))?.kind, .design, "whooshes")
    equal(SuggestionEngine.kind(for: item("Foley/Footsteps/gravel_walk.wav"))?.kind, .foley, "foley")
    check(SuggestionEngine.kind(for: item("Misc/take 1.wav")) == nil, "nothing to go on: no proposal")
    check(SuggestionEngine.kind(for: item("Doors/Door_A.wav")) == nil, "a lone letter is not enough for a key")
    check(SuggestionEngine.kind(for: item("Loops/Whooshes/take.wav")) == nil, "a tie says nothing")
    if let guess = SuggestionEngine.kind(for: item("Drums/Loops/Kick_Loop_128BPM.wav")) {
        check(guess.confidence > 0.6 && guess.confidence <= 0.95, "strong clues, high confidence: \(guess.confidence)")
    } else {
        check(false, "drum loop proposed")
    }
    equal(SuggestionEngine.words(in: "HeavyRain-Loop 120BPM"), ["heavy", "rain", "loop", "120", "bpm"], "word splitting")
}

/// Tags come from meaningful folder names below the library folder.
private func testTagProposals(_ ctx: Context) async throws {
    equal(SuggestionEngine.tags(for: item("Pack/Rain/Heavy/a.wav")), ["Rain", "Heavy"], "folders below the library")
    equal(SuggestionEngine.tags(for: item("Pack/Audio/Vol 2/01/a.wav")), [], "container folders are skipped")
    equal(SuggestionEngine.tags(for: item("a.wav")), [], "loose file")

    let entries = UCSCategories.parse("Category,SubCategory,CatID\nDOORS,WOOD,DOORWood\n")
    let proposals = SuggestionEngine.proposals(
        for: [item("Pack/Doors/DOORWood_Heavy slam.wav")], kinds: true, tags: true, categories: true, ucs: entries)
    check(proposals.contains { $0.field == .category && $0.value == "DOORWood" }, "UCS category from the file name")
    check(proposals.contains { $0.field == .tag && $0.value == "Doors" }, "tag from the folder")
    let off = SuggestionEngine.proposals(
        for: [item("Pack/Doors/DOORWood_Heavy slam.wav")], kinds: false, tags: false, categories: false, ucs: entries)
    check(off.isEmpty, "switched off: nothing proposed")
}

/// The import plan groups a folder by first-level subfolder and proposes a type for each.
private func testImportPlan(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("import-plan")
    defer { try? FileManager.default.removeItem(at: dir) }
    for name in ["Loops/Drum_Loop_120BPM.wav", "Loops/Bass_Loop_Cmin.wav", "Ambiences/City/traffic.wav",
                 "Ambiences/Forest/birds_morning.wav", "loose.wav"] {
        try writeWAV(dir.appendingPathComponent(name), seed: name.count, frames: 100)
    }
    try Data("x".utf8).write(to: dir.appendingPathComponent("Ambiences/notes.txt"))

    let plan = await ImportPlan.make(url: dir, analyze: false, watch: true)
    equal(plan.totalFiles, 5, "audio files only")
    equal(plan.folders.map(\.path), ["", "Ambiences", "Loops"], "loose files first, then folders")
    equal(plan.folders.first { $0.path == "Loops" }?.proposal, .music, "loops look musical")
    equal(plan.folders.first { $0.path == "Ambiences" }?.proposal, .foley, "ambiences look like Foley/Field")
    check(plan.folders.allSatisfy { $0.choice == .later }, "nothing is decided by default")
    check(!plan.analyze && plan.watch, "options carried")
}

/// A choice made in the import sheet sets the type; the rest becomes proposals, decided later.
private func testImportChoices(_ ctx: Context) async throws {
    let env = try Env(schema: ctx.schema)
    for name in ["Loops/Drum_Loop_120BPM.wav", "Ambiences/City/traffic.wav"] {
        try env.wav(name, seed: name.count, frames: 200)
    }
    try await env.scan()
    let repo = env.repo
    let root = try repo.libraryRoots()[0]
    let loops = try repo.soundIDs(rootID: root.id, folder: "Loops")
    equal(loops.count, 1, "sounds of a folder")
    _ = try repo.setKind(.music, soundIDs: loops)
    let items = try repo.suggestionItems(rootID: root.id)
    equal(items.count, 2, "items for the rules")
    let proposals = SuggestionEngine.proposals(for: items, kinds: true, tags: true, categories: false, ucs: [:])
    let added = try repo.addSuggestions(proposals)
    check(added >= 1, "proposals stored: \(added)")
    check(try repo.pendingSuggestions(for: loops[0]).allSatisfy { $0.field != .kind }, "no type proposal for a sound that has one")
    check(try repo.suggestionGroups().contains { $0.field == .kind && $0.value == "foley" }, "the ambience waits as a proposal")
}

private final class Box: @unchecked Sendable { var roots: [String] = [] }

/// A watched folder reports new files.
private func testFolderWatcher(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("watch")
    defer { try? FileManager.default.removeItem(at: dir) }
    let box = Box()
    let watcher = FolderWatcher { roots in box.roots += roots }
    watcher.watch([dir.path])
    try await Task.sleep(for: .milliseconds(500))
    try writeWAV(dir.appendingPathComponent("new.wav"), seed: 3, frames: 100)
    var waited = 0
    while box.roots.isEmpty && waited < 100 {
        try await Task.sleep(for: .milliseconds(100))
        waited += 1
    }
    equal(box.roots, [dir.path], "the folder was reported")
    watcher.stop()
}

let importTests: [TestCase] = [
    ("type proposals from names", testKindProposals),
    ("tag and UCS proposals", testTagProposals),
    ("import plan", testImportPlan),
    ("import choices and proposals", testImportChoices),
    ("watched folder", testFolderWatcher),
]
