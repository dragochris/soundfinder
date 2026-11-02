import Foundation

// Sharing the library: who may connect, the invite code, and a real server and client on this Mac.

private func testShareRules(_ ctx: Context) async throws {
    check(ShareNetwork.isAllowed(ipv4: [100, 101, 7, 9]), "Tailscale")
    check(ShareNetwork.isAllowed(ipv4: [192, 168, 1, 20]) && ShareNetwork.isAllowed(ipv4: [10, 0, 0, 2]) && ShareNetwork.isAllowed(ipv4: [172, 20, 0, 1]),
          "the home network")
    check(ShareNetwork.isAllowed(ipv4: [127, 0, 0, 1]), "this Mac")
    check(!ShareNetwork.isAllowed(ipv4: [8, 8, 8, 8]) && !ShareNetwork.isAllowed(ipv4: [100, 128, 0, 1]) && !ShareNetwork.isAllowed(ipv4: [172, 32, 0, 1]),
          "the open internet is turned away")
    check(ShareNetwork.isAllowed(ipv6: [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0] + [UInt8](repeating: 1, count: 10)), "Tailscale IPv6")
    check(!ShareNetwork.isAllowed(ipv6: [0x20, 0x01] + [UInt8](repeating: 1, count: 14)), "public IPv6 turned away")

    let code = ShareCode(host: "100.101.7.9", port: 47_800, token: "abc", name: "Christian")
    equal(ShareCode(text: "  " + code.text + "\n"), code, "the invite code reads back")
    check(ShareCode(text: "hello") == nil, "other text is not a code")

    let invite = ShareInvite(name: "Marco")
    var settings = ShareSettings(catalogue: "/c")
    settings.invites = [invite]
    check(settings.invite(token: invite.token)?.name == "Marco", "the invite is known")
    check(settings.invite(token: invite.token + "x") == nil && settings.invite(token: "") == nil, "other tokens are not")
    check(invite.token.count >= 40 && ShareInvite(name: "x").token != invite.token, "tokens are long and random")
}

private func testShareServerAndClient(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("share")
    defer { try? FileManager.default.removeItem(at: dir) }
    let root = dir.appendingPathComponent("Sounds")
    for (library, name) in [("FX", "door.wav"), ("FX", "rain.wav"), ("Private", "voice.wav"), ("Loops", "beat.wav")] {
        let folder = root.appendingPathComponent(library)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try writeSine(folder.appendingPathComponent(name), segments: [(0.5, -12)])
    }
    let catalogue = dir.appendingPathComponent("library.sqlite")
    let db = try DatabaseManager(url: catalogue, schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    _ = try await LibraryIndexer(repository: repo).index(folder: root)
    let libraries = Dictionary(uniqueKeysWithValues: try repo.libraries().map { ($0.name, $0.key) })
    let sounds = Dictionary(uniqueKeysWithValues: try repo.search(SearchQuery()).map { ($0.fileName, $0.id) })
    try db.run("INSERT INTO tags(name) VALUES('Wood')")
    try db.run("INSERT INTO sound_tags(sound_id, tag_id) VALUES(?, 1)", [.int(sounds["door.wav"]!)])
    try db.run("INSERT INTO playlists(name, created_at) VALUES('Best', 1), ('Secret', 1)")
    try db.run("INSERT INTO playlist_sounds(playlist_id, sound_id, position, added_at) VALUES(1, ?, 1, 1)", [.int(sounds["rain.wav"]!)])

    let invite = ShareInvite(name: "Marco")
    var settings = ShareSettings(catalogue: catalogue.path)
    settings.isOn = true
    settings.port = UInt16.random(in: 48_000...48_900)
    settings.name = "Christian"
    settings.libraries = [libraries["FX"]!, libraries["Loops"]!]
    settings.downloadable = [libraries["Loops"]!]
    settings.lists = [1]
    settings.invites = [invite]
    let server = ShareServer()
    try server.start(catalogue: catalogue, settings: settings)
    defer { server.stop() }
    try await Task.sleep(for: .milliseconds(200))
    let code = ShareCode(host: "127.0.0.1", port: settings.port, token: invite.token, name: "Christian")

    let info = try await ShareClient.info(code)
    equal(Set(info.libraries.map(\.name)), ["FX", "Loops"], "only the shared libraries")
    equal(info.libraries.first { $0.name == "Loops" }?.downloadable, true, "and which can be downloaded")
    equal(info.lists.map(\.name), ["Best"], "only the shared lists")

    let all = try await ShareClient.search(code, text: "")
    equal(Set(all.sounds.map(\.fileName)), ["door.wav", "rain.wav", "beat.wav"], "the private library stays private")
    check(all.sounds.allSatisfy { !$0.folders.hasPrefix("/") }, "no paths of the other disk")
    equal(all.sounds.first { $0.fileName == "door.wav" }?.tags ?? [], ["Wood"], "with its tags")
    equal(try await ShareClient.search(code, text: "door").sounds.map(\.fileName), ["door.wav"], "search")
    equal(try await ShareClient.search(code, text: "", tagID: 1).sounds.map(\.fileName), ["door.wav"], "by tag")
    equal(try await ShareClient.search(code, text: "", listID: 1).sounds.map(\.fileName), ["rain.wav"], "by a shared list")
    let paged = try await ShareClient.search(code, text: "", limit: 2)
    check(paged.sounds.count == 2 && paged.hasMore, "a page at a time")

    let cache = dir.appendingPathComponent("cache")
    let heard = try await ShareClient.audio(code, soundID: sounds["door.wav"]!, download: false, into: cache)
    equal(try Data(contentsOf: heard), try Data(contentsOf: root.appendingPathComponent("FX/door.wav")), "the file arrives whole to listen to")
    do {
        _ = try await ShareClient.audio(code, soundID: sounds["door.wav"]!, download: true, into: cache)
        check(false, "no download from FX")
    } catch ShareError.refused { check(true, "no download where it is not allowed") }
    let kept = try await ShareClient.audio(code, soundID: sounds["beat.wav"]!, download: true, into: cache)
    equal(kept.lastPathComponent, "beat.wav", "download where it is allowed, under its own name")
    do {
        _ = try await ShareClient.audio(code, soundID: sounds["voice.wav"]!, download: false, into: cache)
        check(false, "the private sound must not come")
    } catch ShareError.refused { check(true, "a sound of a private library is refused") }

    var wrong = code
    wrong.token = ShareInvite(name: "x").token
    do {
        _ = try await ShareClient.info(wrong)
        check(false, "a wrong invite must be refused")
    } catch ShareError.refused { check(true, "a wrong or revoked invite is refused") }

    settings.isOn = false
    server.settings = settings
    do {
        _ = try await ShareClient.info(code)
        check(false, "sharing off must refuse")
    } catch ShareError.refused { check(true, "sharing off: nothing is answered") }
    check(FileManager.default.fileExists(atPath: root.appendingPathComponent("FX/door.wav").path), "the originals are untouched")
}

let shareTests: [TestCase] = [
    ("sharing rules and codes", testShareRules),
    ("sharing server and client", testShareServerAndClient),
]
