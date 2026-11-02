import Foundation

// The import sheet's findings (summary, files already in the library, files that look wrong), where files end up,
// copying and moving without writing over anything, and the details given to every imported sound.

private func testImportFindings(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("import-sheet")
    defer { try? FileManager.default.removeItem(at: dir) }
    let source = dir.appendingPathComponent("Field 2026")
    try FileManager.default.createDirectory(at: source.appendingPathComponent("Rain"), withIntermediateDirectories: true)
    try writeSine(source.appendingPathComponent("Rain/roof.wav"), segments: [(1, -12)])
    try writeSine(source.appendingPathComponent("Rain/gutter.wav"), segments: [(2, -18)])
    try writeSine(source.appendingPathComponent("tick.wav"), segments: [(0.01, -12)])
    try Data().write(to: source.appendingPathComponent("empty.wav"))
    try Data("not audio".utf8).write(to: source.appendingPathComponent("broken.wav"))
    try Data("notes".utf8).write(to: source.appendingPathComponent("notes.txt"))
    let known: Set<String> = [FileIdentity.fingerprint(of: source.appendingPathComponent("Rain/roof.wav"))]

    let plan = await ImportPlan.make(url: source, analyze: false, watch: false, knownFingerprints: known, roots: [])
    equal(plan.totalFiles, 5, "every audio file, and only those")
    equal(plan.formats["wav"] ?? 0, 5, "formats counted")
    check(abs(plan.totalDuration - 3.01) < 0.05, "total duration from the headers: \(plan.totalDuration)")
    equal(plan.duplicates.map(\.lastPathComponent), ["roof.wav"], "the file already in the library")
    equal(Dictionary(uniqueKeysWithValues: plan.problems.map { ($0.url.lastPathComponent, $0.reason) }).keys.sorted(),
          ["broken.wav", "empty.wav", "tick.wav"], "the files that look wrong")
    check(plan.canStayInPlace && plan.destination == .inPlace, "a folder can be catalogued where it is")

    // loose files from outside the library must go somewhere
    let loose = await ImportPlan.make(url: source, files: [source.appendingPathComponent("tick.wav")], analyze: false, watch: false)
    check(!loose.canStayInPlace, "loose files outside the library cannot stay where they are")
    let inside = await ImportPlan.make(url: source, files: [source.appendingPathComponent("tick.wav")], analyze: false, watch: false,
                                       roots: [dir.path])
    check(inside.canStayInPlace && inside.insideRoot == dir.path, "unless they are inside a library folder already")

    // where files end up
    let library = dir.appendingPathComponent("Library")
    var copying = plan
    copying.destination = .copy(library)
    equal(copying.target(of: source.appendingPathComponent("Rain/gutter.wav")).path,
          library.appendingPathComponent("Field 2026/Rain/gutter.wav").path, "copied with the folder's name and subfolders")
    equal(copying.importedFolder.path, library.appendingPathComponent("Field 2026").path, "the imported folder in the library")
    equal(ImportPlan.relative(library.appendingPathComponent("Field 2026/Rain").path, to: library.path), "Field 2026/Rain", "path inside the root")
    equal(ImportPlan.relative(library.path, to: library.path), "", "the root itself")

    // copy: never over an existing file, originals stay
    try FileManager.default.createDirectory(at: library.appendingPathComponent("Field 2026/Rain"), withIntermediateDirectories: true)
    try Data("already here".utf8).write(to: library.appendingPathComponent("Field 2026/Rain/gutter.wav"))
    let copied = copying.place([source.appendingPathComponent("Rain/gutter.wav")], moving: false)
    equal(copied.placed.map(\.lastPathComponent), ["gutter 2.wav"], "a file already there is not written over")
    equal(try String(contentsOf: library.appendingPathComponent("Field 2026/Rain/gutter.wav"), encoding: .utf8), "already here", "and stays as it was")
    check(FileManager.default.fileExists(atPath: source.appendingPathComponent("Rain/gutter.wav").path), "copying leaves the original")

    // move on the same disk
    var moving = plan
    moving.destination = .move(library)
    let before = try Data(contentsOf: source.appendingPathComponent("tick.wav"))
    let moved = moving.place([source.appendingPathComponent("tick.wav")], moving: true)
    check(moved.failed.isEmpty && !FileManager.default.fileExists(atPath: source.appendingPathComponent("tick.wav").path), "moved away")
    equal(try Data(contentsOf: moved.placed[0]), before, "the same bytes in the new place")
}

private func testImportDetails(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("import-details")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    for (path, mic) in [("/R/Field/a.wav", ""), ("/R/Field/Sub/b.wav", "MKH 416"), ("/R/Other/c.wav", ""), ("/R/Field_x/d.wav", "")] {
        try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, microphone) VALUES(1, ?, ?, 'wav', 1, 1, 1, ?)",
                   [.text(path), .text((path as NSString).lastPathComponent), .text(mic)])
    }
    let inside = try repo.soundIDs(inside: "/R/Field")
    equal(inside.count, 2, "the sounds inside the folder, subfolders included, not a folder with a longer name")
    try repo.fillRecordingInfo(source: "Own recording", microphone: "Sennheiser MKH 8040", location: " ", licence: "", soundIDs: inside)
    let sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.fileName, $0) })
    equal(sounds["a.wav"]?.info.microphone ?? "", "Sennheiser MKH 8040", "filled where empty")
    equal(sounds["b.wav"]?.info.microphone ?? "", "MKH 416", "what the file said wins")
    equal(sounds["b.wav"]?.info.source ?? "", "Own recording", "source for all of them")
    equal(sounds["c.wav"]?.info.source ?? "", "", "others untouched")
    equal(try repo.soundIDs(paths: ["/R/Other/c.wav"]).count, 1, "found by path")
    check(try repo.fingerprints().isEmpty, "no fingerprints yet")
}

let importSheetTests: [TestCase] = [
    ("import findings and placing", testImportFindings),
    ("import details for all", testImportDetails),
]
