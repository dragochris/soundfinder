import Foundation

// Phase 7: Freesound (no network here): licences, requests, answers, sign-in tokens, the keychain, credits.

private func testFreesound(_ ctx: Context) async throws {
    equal(Freesound.licenseName("http://creativecommons.org/publicdomain/zero/1.0/"), "CC0 1.0", "CC0")
    equal(Freesound.licenseName("https://creativecommons.org/licenses/by/4.0/"), "CC BY 4.0", "CC BY")
    equal(Freesound.licenseName("http://creativecommons.org/licenses/by-nc/3.0/"), "CC BY-NC 3.0", "CC BY-NC")
    equal(Freesound.licenseNote("CC BY-NC 3.0"), "Credit the author, not for commercial use", "what the licence asks")
    equal(Freesound.licenseNote("CC0 1.0"), "No conditions", "CC0 asks nothing")

    let search = Freesound.searchRequest("rain on tin", page: 2, apiKey: "KEY")
    let query = URLComponents(url: search.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    equal(query.first { $0.name == "query" }?.value ?? "", "rain on tin", "the search text")
    equal(query.first { $0.name == "page" }?.value ?? "", "2", "the page")
    check(query.first { $0.name == "fields" }?.value?.contains("license") == true, "the licence is asked for")
    equal(search.value(forHTTPHeaderField: "Authorization") ?? "", "Token KEY", "the key in the header, not in the address")
    check(!(search.url?.absoluteString.contains("KEY") ?? true), "the key is not in the address")

    let token = Freesound.tokenRequest(clientID: "ID", apiKey: "SECRET", code: "a b")
    let body = String(data: token.httpBody ?? Data(), encoding: .utf8) ?? ""
    equal(body, "client_id=ID&client_secret=SECRET&code=a%20b&grant_type=authorization_code", "the code exchange")
    equal(token.httpMethod ?? "", "POST", "posted")
    let authorize = Freesound.authorizeURL(clientID: "ID", state: "S").absoluteString
    check(authorize.contains("client_id=ID") && authorize.contains("response_type=code") && authorize.contains("state=S"), "sign-in address")
    let back = URL(string: "http://freesound.org/home/app_permissions/permission_granted/?code=ABC&state=S")!
    equal(Freesound.code(fromCallback: back, state: "S") ?? "", "ABC", "the sign-in code is caught on its way back")
    check(Freesound.code(fromCallback: back, state: "OTHER") == nil, "not when the state differs")
    check(Freesound.code(fromCallback: URL(string: "https://freesound.org/home/login/")!, state: nil) == nil, "other pages pass")
    equal(OnlineLibrary.address("zapsplat.com")?.absoluteString ?? "", "https://zapsplat.com", "an address without https gets it")
    check(OnlineLibrary.address("not an address") == nil && OnlineLibrary.address("ftp://x.org") == nil, "only web addresses")
    equal(OnlineLibraries.folder(for: OnlineLibrary(name: "A/B", url: URL(string: "https://a.b")!)).lastPathComponent, "A-B", "a folder per site")
    equal(Freesound.downloadRequest(soundID: 7, accessToken: "T").value(forHTTPHeaderField: "Authorization") ?? "", "Bearer T", "download with the sign-in")

    let answer = """
    {"count": 1, "next": null, "results": [{"id": 12, "name": "Rain on tin.wav", "username": "fieldrec",
     "license": "https://creativecommons.org/licenses/by/4.0/", "duration": 12.5, "tags": ["rain", "tin"],
     "description": "Light rain", "type": "wav", "samplerate": 48000, "channels": 2, "filesize": 4800000,
     "previews": {"preview-hq-mp3": "https://cdn.freesound.org/previews/0/12_hq.mp3"}}]}
    """
    let page = try JSONDecoder().decode(FreesoundPage.self, from: Data(answer.utf8))
    equal(page.results.first?.licenseName ?? "", "CC BY 4.0", "an answer is read with its licence")
    equal(page.results.first?.previewURL?.lastPathComponent ?? "", "12_hq.mp3", "and its preview")
    equal(page.results.first?.sourceText ?? "", "Freesound · fieldrec · freesound.org/s/12", "the credit for the catalogue")

    let tokens = try JSONDecoder().decode(FreesoundTokens.self, from: Data(#"{"access_token": "A", "refresh_token": "R", "expires_in": 86399}"#.utf8))
    check(tokens.accessToken == "A" && tokens.expires > Date().addingTimeInterval(86_000), "tokens with their expiry")
    let again = try JSONDecoder().decode(FreesoundTokens.self, from: JSONEncoder().encode(tokens))
    check(abs(again.expires.timeIntervalSince(tokens.expires)) < 1, "kept and read back")

    let service = "SoundFinderTests-\(UUID().uuidString)"
    check(Keychain.set("secret", for: "key", service: service), "kept in the keychain")
    equal(Keychain.string("key", service: service) ?? "", "secret", "read back")
    Keychain.set(nil, for: "key", service: service)
    check(Keychain.string("key", service: service) == nil, "and removed")

    // Credits wait for their file, then go to the catalogue (without overwriting what the user wrote).
    let dir = try makeTempDirectory("freesound")
    defer { try? FileManager.default.removeItem(at: dir) }
    let db = try DatabaseManager(url: dir.appendingPathComponent("library.sqlite"), schemaURL: ctx.schema)
    let repo = SoundRepository(db: db)
    try db.run("INSERT INTO library_roots(path, added_at) VALUES('/R', 1)")
    try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at) VALUES(1, '/R/rain.wav', 'rain.wav', 'wav', 1, 1, 1)")
    try db.run("INSERT INTO sounds(root_id, path, file_name, format, file_size, file_mtime, added_at, licence) VALUES(1, '/R/mine.wav', 'mine.wav', 'wav', 1, 1, 1, 'My own')")
    let applied = try repo.applyCredits([
        "/R/rain.wav": ["Freesound · fieldrec", "CC BY 4.0"], "/R/mine.wav": ["Freesound · x", "CC0 1.0"], "/R/later.wav": ["a", "b"],
    ])
    equal(Set(applied), ["/R/rain.wav", "/R/mine.wav"], "the files in the library get their credits; the other waits")
    let sounds = try repo.search(SearchQuery())
    equal(sounds.first { $0.fileName == "rain.wav" }?.info.licence ?? "", "CC BY 4.0", "licence in the catalogue")
    equal(sounds.first { $0.fileName == "mine.wav" }?.info.licence ?? "", "My own", "what the user wrote stays")
}

/// The music services and stock libraries arrive under Online once, each in its rooms; one removed stays removed,
/// and a site the person added before is not doubled.
private func testOnlineServices(_ ctx: Context) async throws {
    let suite = "SoundFinderTests.online.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    OnlineLibraries.save([OnlineLibrary(name: "My SoundCloud", url: URL(string: "https://soundcloud.com/me")!)], defaults)
    var loaded = OnlineLibraries.load(defaults)
    equal(loaded.filter { $0.url.host == "soundcloud.com" }.count, 1, "a site already there is not added twice")
    check(loaded.contains { $0.name == "Spotify" } && loaded.contains { $0.name == "Splice" }, "the services are under Online")
    let spotify = loaded.first { $0.name == "Spotify" }
    check(spotify?.shows(in: .club) == true && spotify?.shows(in: .cinema) == false, "Spotify shows in Club, not in Cinema")
    check(spotify?.shows(in: .importing) == true, "Import lists every one")
    check(loaded.first { $0.name == "Envato" }?.shows(in: .studio) == true, "Envato in every room")
    check(loaded.first { $0.name == "My SoundCloud" }?.shows(in: .cinema) == true, "a site of the person's own shows everywhere")
    loaded.removeAll { $0.name == "Spotify" }
    OnlineLibraries.save(loaded, defaults)
    check(!OnlineLibraries.load(defaults).contains { $0.name == "Spotify" }, "removed stays removed")
    let old = try JSONEncoder().encode([["id": "x", "name": "Old", "url": "https://old.example"]])
    defaults.set(old, forKey: Prefs.onlineLibraries)
    check(OnlineLibraries.load(defaults).first { $0.name == "Old" }?.shows(in: .studio) == true, "a site saved before rooms existed shows everywhere")
}

let freesoundTests: [TestCase] = [
    ("online services by room", testOnlineServices),
    ("freesound", testFreesound),
]
