import CryptoKit
import Foundation

/// Genre, year, album and cover for Club tracks that lack them, asked of Apple's iTunes Search (free, no account) and,
/// with the user's own token, of Discogs. One question per album (or per track that has no album), spaced to stay
/// inside both services' limits; only the artist and the album or title are sent. What is found becomes proposals
/// that wait in Review, and the audio files are never changed. When both services answer, the genre is Discogs' first
/// style (Deep House rather than Apple's Dance) and the year is Discogs' (the original release rather than a
/// reissue); the album and the cover come from Apple first.
nonisolated enum TrackInfo {
    /// Goes up when the matching changes (kept with each proposal).
    static let version = 1
    /// iTunes Search allows about 20 questions a minute.
    static let spacing: TimeInterval = 3.1
    static let userAgent = "SoundFinder/1.0"
    static let discogsTokenAccount = "discogs-token"

    /// What is asked about: an album, or one track when it has no album.
    struct Query: Hashable, Sendable {
        var artist: String
        var album: String
        var title: String
        /// Seconds; helps tell a track from its remixes.
        var duration: Double?
        var isAlbum: Bool { !album.isEmpty }
    }

    /// What one service found, and how sure the match is (0...1).
    struct Found: Equatable, Sendable {
        var album = ""
        var genre = ""
        var year: Int?
        var cover: URL?
        var confidence: Double
        var source: String
    }

    /// One field to propose. For the cover, the address of the picture until it is downloaded.
    struct Proposal: Equatable, Sendable {
        var field: SuggestionField
        var value: String
        var confidence: Double
        var source: String
    }

    enum Failure: Error, Equatable {
        /// Too many questions: wait and ask again later.
        case rateLimited
        /// Discogs did not accept the token.
        case unauthorized
        case server(Int)
    }

    // MARK: - Matching

    /// Without the parts in brackets and what follows " - ": "Yesterday - Remastered 2009" and "Help! (Remastered)"
    /// become "Yesterday" and "Help!". Text that would be left empty stays as it is.
    static func core(_ text: String) -> String {
        var shorter = text.replacingOccurrences(of: #"\s*[\(\[][^\)\]]*[\)\]]"#, with: "", options: .regularExpression)
        if let dash = shorter.range(of: " - ") { shorter = String(shorter[..<dash.lowerBound]) }
        shorter = shorter.trimmingCharacters(in: .whitespaces)
        return shorter.isEmpty ? text.trimmingCharacters(in: .whitespaces) : shorter
    }

    /// For comparing: the core, in lower case, without accents or punctuation ("Beyoncé & Jay-Z" → "beyonce and jay z").
    static func key(_ text: String) -> String {
        let folded = core(text).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased().replacingOccurrences(of: "&", with: " and ")
        let letters = String(folded.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) ? Character($0) : " " })
        return letters.split(separator: " ").joined(separator: " ")
    }

    /// The first of several artists: "Nino Rota; Dan Caslar" → "Nino Rota", "Bob Moses feat. X" → "Bob Moses".
    static func mainArtist(_ text: String) -> String {
        var artist = text
        for separator in [";", "/", ",", " feat.", " feat ", " ft.", " featuring "] {
            if let range = artist.range(of: separator, options: .caseInsensitive) { artist = String(artist[..<range.lowerBound]) }
        }
        artist = artist.trimmingCharacters(in: .whitespaces)
        return artist.isEmpty ? text.trimmingCharacters(in: .whitespaces) : artist
    }

    /// 1 when the two say the same, 0.8 when one holds the other as whole words, else 0.
    static func similarity(_ one: String, _ other: String) -> Double {
        let a = key(one), b = key(other)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        let (short, long) = a.count < b.count ? (a, b) : (b, a)
        return short.count >= 3 && " \(long) ".contains(" \(short) ") ? 0.8 : 0
    }

    // MARK: - Apple

    static func appleURL(for query: Query, country: String = "US") -> URL {
        let term = [mainArtist(query.artist), core(query.isAlbum ? query.album : query.title)].joined(separator: " ")
        return url("https://itunes.apple.com/search", [
            ("term", term), ("media", "music"), ("entity", query.isAlbum ? "album" : "song"), ("limit", "10"),
            ("country", country),
        ])
    }

    /// The best of Apple's answers whose artist and album (or title) match, if any.
    static func apple(_ data: Data, for query: Query) -> Found? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [[String: Any]] else { return nil }
        var best: Found?
        for result in results {
            let name = (query.isAlbum ? result["collectionName"] : result["trackName"]) as? String ?? ""
            var score = similarity(mainArtist(query.artist), result["artistName"] as? String ?? "")
                * similarity(query.isAlbum ? query.album : query.title, name)
            if let duration = query.duration, let millis = result["trackTimeMillis"] as? Double, abs(millis / 1000 - duration) > 5 {
                score *= 0.8   // another version, perhaps
            }
            let confidence = score * 0.95
            guard score >= 0.6, confidence > best?.confidence ?? 0 else { continue }
            best = Found(
                album: result["collectionName"] as? String ?? "", genre: result["primaryGenreName"] as? String ?? "",
                year: year(result["releaseDate"]), cover: (result["artworkUrl100"] as? String).flatMap(largeArtwork),
                confidence: confidence, source: "Apple Music")
        }
        return best
    }

    /// Apple's 100-pixel artwork address, asked for at 600 pixels.
    static func largeArtwork(_ address: String) -> URL? {
        URL(string: address.replacingOccurrences(of: "100x100bb", with: "600x600bb"))
    }

    // MARK: - Discogs

    /// Albums: the master release (the original's year); tracks: releases with that track on them.
    static func discogsURL(for query: Query) -> URL {
        url("https://api.discogs.com/database/search", query.isAlbum
            ? [("type", "master"), ("artist", mainArtist(query.artist)), ("release_title", core(query.album)), ("per_page", "10")]
            : [("type", "release"), ("artist", mainArtist(query.artist)), ("track", core(query.title)), ("per_page", "10")])
    }

    static func discogsRequest(for query: Query, token: String) -> URLRequest {
        var request = URLRequest(url: discogsURL(for: query))
        request.setValue("Discogs token=\(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    /// The best of Discogs' answers ("Artist - Title") whose artist (and album, for an album) match, if any.
    static func discogs(_ data: Data, for query: Query) -> Found? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = object["results"] as? [[String: Any]] else { return nil }
        var best: Found?
        for result in results {
            let title = result["title"] as? String ?? ""
            guard let dash = title.range(of: " - ") else { continue }
            let artist = String(title[..<dash.lowerBound]), release = String(title[dash.upperBound...])
            // a track Discogs found on a release: its title is not checked again
            let score = similarity(mainArtist(query.artist), artist) * (query.isAlbum ? similarity(query.album, release) : 0.9)
            let confidence = score * 0.9
            guard score >= 0.6, confidence > best?.confidence ?? 0 else { continue }
            let styles = result["style"] as? [String] ?? [], genres = result["genre"] as? [String] ?? []
            let cover = (result["cover_image"] as? String).flatMap { $0.contains("spacer.gif") ? nil : URL(string: $0) }
            best = Found(album: query.isAlbum ? "" : release, genre: styles.first ?? genres.first ?? "", year: year(result["year"]),
                         cover: cover, confidence: confidence, source: "Discogs")
        }
        return best
    }

    // MARK: - Proposals

    /// What to propose for the fields in `wanted`: the genre and the year from Discogs first, the album and the cover
    /// from Apple first.
    static func proposals(apple: Found?, discogs: Found?, wanted: Set<SuggestionField>) -> [Proposal] {
        var proposals: [Proposal] = []
        func add(_ field: SuggestionField, from order: [Found?], _ value: (Found) -> String) {
            guard wanted.contains(field),
                  let found = order.compactMap({ $0 }).first(where: { !value($0).isEmpty }) else { return }
            proposals.append(Proposal(field: field, value: value(found), confidence: found.confidence, source: found.source))
        }
        add(.genre, from: [discogs, apple]) { $0.genre }
        add(.year, from: [discogs, apple]) { $0.year.map(String.init) ?? "" }
        add(.album, from: [apple, discogs]) { $0.album }
        add(.cover, from: [apple, discogs]) { $0.cover?.absoluteString ?? "" }
        return proposals
    }

    // MARK: - Asking

    /// Asks Apple, and Discogs when there is a token. Throws when the network or a service fails, so the tracks are
    /// asked about again later.
    static func lookUp(_ query: Query, discogsToken: String?) async throws -> (apple: Found?, discogs: Found?) {
        let apple = try await fetch(URLRequest(url: appleURL(for: query))).flatMap { Self.apple($0, for: query) }
        var discogs: Found?
        if let discogsToken, !discogsToken.isEmpty {
            discogs = try await fetch(discogsRequest(for: query, token: discogsToken)).flatMap { Self.discogs($0, for: query) }
        }
        return (apple, discogs)
    }

    /// Nil when there is nothing there (404).
    static func fetch(_ request: URLRequest) async throws -> Data? {
        var request = request
        request.timeoutInterval = 20
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200: return data
        case 404: return nil
        case 401: throw Failure.unauthorized
        case 403, 429: throw Failure.rateLimited
        case let status: throw Failure.server(status)
        }
    }

    // MARK: - Covers

    /// The Covers folder beside a catalogue.
    static func coversFolder(besides catalogue: URL) -> URL {
        catalogue.deletingLastPathComponent().appendingPathComponent("Covers", isDirectory: true)
    }

    /// Downloads a picture into `folder`. Returns its file name, or nil when it is not a JPEG or PNG picture.
    static func downloadCover(_ url: URL, into folder: URL) async throws -> String? {
        guard let data = try await fetch(URLRequest(url: url)) else { return nil }
        return try storeCover(data, in: folder)
    }

    /// Keeps a JPEG or PNG picture in `folder`, named after its content so the same picture is kept once.
    static func storeCover(_ data: Data, in folder: URL) throws -> String? {
        let type: String
        if data.starts(with: [0xFF, 0xD8, 0xFF]) { type = "jpg" } else if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) { type = "png" } else { return nil }
        let name = SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined() + "." + type
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent(name)
        if !FileManager.default.fileExists(atPath: file.path) { try data.write(to: file, options: .atomic) }
        return name
    }

    // MARK: - Helpers

    /// "2001-03-12T08:00:00Z", "1996" or 1996 → 1996 (nil when it is not a plausible year).
    static func year(_ value: Any?) -> Int? {
        let number: Int?
        if let text = value as? String { number = Int(text.prefix(4)) } else { number = (value as? NSNumber)?.intValue }
        return number.flatMap { (1900...2100).contains($0) ? $0 : nil }
    }

    /// Every character but ASCII letters, digits and -._~ encoded, "&", "+" and accents included.
    private static func url(_ base: String, _ items: [(String, String)]) -> URL {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let query = items.map { "\($0.0)=\($0.1.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&")
        return URL(string: base + "?" + query)!
    }
}
