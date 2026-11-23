import Foundation

/// A library on the internet, under Online in the sidebar. Freesound is searched through its API; the others are
/// websites opened inside SoundFinder, whose downloads go to a folder of their own and come into the catalogue.
nonisolated struct OnlineLibrary: Codable, Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var url: URL
    /// A friend's shared SoundFinder library: their invite code (`ShareCode`); nil for websites and Freesound.
    var share: String?
    /// The rooms it shows in (`Room.rawValue`); nil for every room.
    var rooms: [String]?

    static let freesoundID = "freesound"
    static let freesound = OnlineLibrary(id: freesoundID, name: "Freesound", url: URL(string: "https://freesound.org")!)

    var isFreesound: Bool { id == Self.freesoundID }
    var shareCode: ShareCode? { share.flatMap(ShareCode.init(text:)) }

    init(id: String = UUID().uuidString, name: String, url: URL, rooms: [Room]? = nil) {
        self.id = id
        self.name = name
        self.url = url
        self.rooms = rooms?.map(\.rawValue)
    }

    /// Whether it is listed in `room` (Import, and All, list every one).
    func shows(in room: Room) -> Bool {
        room == .importing || rooms.map { $0.contains(room.rawValue) } ?? true
    }

    /// Music services for Club and stock libraries, put under Online once (their APIs are closed or paid, so they
    /// open as websites with your own account). Removing one keeps it removed.
    static let services: [OnlineLibrary] = [
        ("Spotify", "https://open.spotify.com/", [Room.club]),
        ("SoundCloud", "https://soundcloud.com/", [.club]),
        ("YouTube Music", "https://music.youtube.com/", [.club]),
        ("Apple Music", "https://music.apple.com/", [.club]),
        ("BandLab", "https://www.bandlab.com/", [.club, .studio]),
        ("Splice", "https://splice.com/sounds", [.studio]),
        ("Artlist", "https://artlist.io/", [.cinema, .club]),
        ("Adobe Stock Audio", "https://stock.adobe.com/audio", [.cinema, .club]),
        ("Envato", "https://elements.envato.com/", nil),
    ].map { OnlineLibrary(id: $0.1, name: $0.0, url: URL(string: $0.1)!, rooms: $0.2) }

    /// Libraries offered when adding one (any other address can be typed in).
    static let suggestions: [OnlineLibrary] = services + [
        ("Free Sound Effects", "https://www.freesoundeffects.com/"),
        ("BigSoundBank", "https://bigsoundbank.com/"),
        ("Strata Sample 01", "https://www.audiokinetic.com/en/strata-library/sound-effects-collections/collection/strata-sample-01/"),
        ("Krotos Free Drones", "https://www.krotosaudio.com/free-drone-sound-effects/"),
        ("Epidemic Sound", "https://www.epidemicsound.com/pricing/"),
        ("Voicy", "https://www.voicy.network/"),
        ("ZapSplat", "https://www.zapsplat.com/"),
        ("BBC Sound Effects", "https://sound-effects.bbcrewind.co.uk/search"),
        ("Musical Artifacts", "https://musical-artifacts.com/artifacts?formats=wav"),
        ("SoundGator", "https://www.soundgator.com/"),
        ("Orange Free Sounds", "https://orangefreesounds.com/?s="),
    ].map { OnlineLibrary(id: $0.1, name: $0.0, url: URL(string: $0.1)!) }

    /// "https://example.com" from "example.com"; nil when it cannot be a web address.
    static func address(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let full = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: full), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, host.contains(".") else { return nil }
        return url
    }
}

/// The websites added by the user (Freesound is always there), kept in the preferences.
nonisolated enum OnlineLibraries {
    static func load(_ defaults: UserDefaults = .standard) -> [OnlineLibrary] {
        var saved = (defaults.data(forKey: Prefs.onlineLibraries)).flatMap { try? JSONDecoder().decode([OnlineLibrary].self, from: $0) } ?? []
        saved.removeAll { $0.isFreesound }
        // the music services and stock libraries arrive once; after that the list is the person's
        if !defaults.bool(forKey: Prefs.onlineServicesAdded) {
            saved += OnlineLibrary.services.filter { service in !saved.contains { $0.url.host == service.url.host } }
            save(saved, defaults)
            defaults.set(true, forKey: Prefs.onlineServicesAdded)
        }
        return saved
    }

    static func save(_ libraries: [OnlineLibrary], _ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(libraries.filter { !$0.isFreesound }), forKey: Prefs.onlineLibraries)
    }

    /// Where a website's downloads go: a folder named after it inside the online downloads folder.
    static func folder(for library: OnlineLibrary, _ defaults: UserDefaults = .standard) -> URL {
        let base = defaults.string(forKey: Prefs.onlineFolder).map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("SoundFinder Online")
        let name = library.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return base.appendingPathComponent(name.isEmpty ? "Online" : name, isDirectory: true)
    }
}
