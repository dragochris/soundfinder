import Foundation

// Phase 7: renaming many sounds at once, in SoundFinder or on disk, and putting the names back.

private func testRenamePattern(_ ctx: Context) async throws {
    var sound = Sound(id: 1, path: "/R/Doors/door slam.wav", fileName: "door slam.wav", format: "wav", duration: 2.5,
                      addedAt: Date(timeIntervalSince1970: 1_700_000_000), library: "Doors", folders: "Doors/Wood", starred: false)
    sound.kind = .foley
    var pattern = RenamePattern(template: "{category}_{name}_{n}", start: 7, digits: 3)
    equal(pattern.name(for: sound, index: 0, categories: ["DOOR"], tags: []), "DOOR_door slam_007", "fields and a padded number")
    equal(pattern.name(for: sound, index: 2, categories: [], tags: []), "door slam_009", "an empty field drops its separator")
    pattern.template = "{type} {folder} {bpm}"
    equal(pattern.name(for: sound, index: 0, categories: [], tags: []), "Foley-Field Wood", "type, folder; no tempo, no trailing space")
    sound.music = MusicInfo(bpm: 128, key: "Am")
    pattern.template = "{name}_{bpm}_{key}"
    equal(pattern.name(for: sound, index: 0, categories: [], tags: []), "door slam_128_Am", "tempo and key")
    equal(RenamePattern.sanitized(" a/b:c  d. "), "a-b-c d", "no slashes or colons, single spaces, trimmed")
}

private func testRenamePlanAndFiles(_ ctx: Context) async throws {
    let env = try Env(schema: ctx.schema)
    try env.wav("one.wav", seed: 1)
    try env.wav("two.wav", seed: 2)
    try env.wav("three.wav", seed: 3)
    try env.wav("taken.wav", seed: 4)
    try await env.scan()
    let sounds = try env.all().filter { $0.fileName != "taken.wav" }.sorted { $0.fileName < $1.fileName }   // one, three, two

    // Plan: numbered names are fine; one fixed name for all clashes; a name of a file already there is refused.
    let numbered = RenamePlan.make(sounds, pattern: RenamePattern(template: "Hit_{n}"), onDisk: true, categories: [:], tags: [:])
    equal(numbered.map(\.newFileName), ["Hit_01.wav", "Hit_02.wav", "Hit_03.wav"], "new file names keep the extension")
    check(numbered.allSatisfy(\.changes), "all can be renamed")
    let same = RenamePlan.make(sounds, pattern: RenamePattern(template: "Hit"), onDisk: true, categories: [:], tags: [:])
    check(same.allSatisfy { $0.problem == "Same name as another" }, "the same name for three files in one folder is refused")
    let clash = RenamePlan.make([sounds[0]], pattern: RenamePattern(template: "taken"), onDisk: true, categories: [:], tags: [:])
    equal(clash.first?.problem ?? "", "A file has that name", "an existing file is not overwritten")
    let unchanged = RenamePlan.make([sounds[0]], pattern: RenamePattern(template: "{name}"), onDisk: true, categories: [:], tags: [:])
    equal(unchanged.first?.problem ?? "", "Unchanged", "the same name is no renaming")

    // On disk: the files move, the sounds follow, and the undo puts the names back.
    var before: [Int64: String] = [:]
    for item in numbered { before[item.sound.id] = try env.repo.renameFile(of: item.sound.id, to: item.newFileName) }
    try env.repo.log("rename", "test", undo: .renameFiles(before))
    for name in ["Hit_01.wav", "Hit_02.wav", "Hit_03.wav"] {
        check(FileManager.default.fileExists(atPath: env.url(name).path), "\(name) is on disk")
    }
    check(!FileManager.default.fileExists(atPath: env.url("one.wav").path), "the old name is gone")
    equal(Set(try env.all().map(\.fileName)), ["Hit_01.wav", "Hit_02.wav", "Hit_03.wav", "taken.wav"], "the sounds follow their files")
    let summary = try await env.scan()
    equal(summary.missing + summary.added, 0, "a rescan finds nothing missing or new")
    guard let operation = try env.repo.lastUndoableOperation() else { throw TestFailure(description: "no undo") }
    check(try env.repo.undoOperation(operation.id), "undo")
    equal(Set(try env.all().map(\.fileName)), ["one.wav", "two.wav", "three.wav", "taken.wav"], "the names are back")
    check(FileManager.default.fileExists(atPath: env.url("one.wav").path), "on disk too")

    // In SoundFinder only: the title changes, the file does not; undo gives the old title.
    let id = sounds[0].id
    let undo = try env.repo.setTitles([id: "Big Door"])
    equal(try env.all().first { $0.id == id }?.listName ?? "", "Big Door", "the name shown changes")
    check(FileManager.default.fileExists(atPath: env.url("one.wav").path), "the file keeps its name")
    try env.repo.log("rename", "test", undo: undo)
    if let operation = try env.repo.lastUndoableOperation() { _ = try env.repo.undoOperation(operation.id) }
    equal(try env.all().first { $0.id == id }?.listName ?? "", "one", "undo puts the old name back")
}

let renameTests: [TestCase] = [
    ("rename pattern", testRenamePattern),
    ("rename plan and files", testRenamePlanAndFiles),
]
