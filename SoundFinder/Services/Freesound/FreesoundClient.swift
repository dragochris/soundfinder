import Foundation

/// One sound on Freesound, as a search lists it.
nonisolated struct FreesoundSound: Identifiable, Hashable, Sendable, Decodable {
    let id: Int
    let name: String
    let username: String
    /// The licence's address ("http://creativecommons.org/licenses/by/4.0/").
    let license: String
    let duration: Double?
    let tags: [String]
    let description: String?
    let type: String?
    let samplerate: Double?
    let channels: Int?
    let filesize: Int?
    let previews: [String: String]?

    /// "CC0 1.0", "CC BY 4.0", "CC BY-NC 3.0", "Sampling+".
    var licenseName: String { Freesound.licenseName(license) }
    var pageURL: URL { URL(string: "https://freesound.org/people/\(username)/sounds/\(id)/")! }
    var previewURL: URL? { (previews?["preview-hq-mp3"] ?? previews?["preview-lq-mp3"]).flatMap(URL.init) }
    /// What goes in the catalogue's Source field: who made it, where.
    var sourceText: String { "Freesound · \(username) · freesound.org/s/\(id)" }
}

nonisolated struct FreesoundPage: Decodable, Sendable {
    let count: Int
    let next: String?
    let results: [FreesoundSound]
}

/// The sign-in (OAuth 2) tokens; the access token lasts a day, the refresh token gets a new one.
nonisolated struct FreesoundTokens: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expires: Date

    enum CodingKeys: String, CodingKey { case accessToken = "access_token", refreshToken = "refresh_token", expiresIn = "expires_in", expires }

    init(accessToken: String, refreshToken: String, expires: Date) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expires = expires
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accessToken = try container.decode(String.self, forKey: .accessToken)
        refreshToken = try container.decode(String.self, forKey: .refreshToken)
        if let expires = try container.decodeIfPresent(Date.self, forKey: .expires) {
            self.expires = expires
        } else {
            expires = Date().addingTimeInterval(try container.decodeIfPresent(Double.self, forKey: .expiresIn) ?? 86_400)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accessToken, forKey: .accessToken)
        try container.encode(refreshToken, forKey: .refreshToken)
        try container.encode(expires, forKey: .expires)
    }
}

nonisolated enum FreesoundError: LocalizedError {
    case noKey, notSignedIn, http(Int), badResponse

    var errorDescription: String? {
        switch self {
        case .noKey: return String(localized: "Add your Freesound API credentials in Settings ▸ Freesound.")
        case .notSignedIn: return String(localized: "Sign in to Freesound (Settings ▸ Freesound) to download original files.")
        case .http(let code): return code == 429 ? String(localized: "Freesound says too many requests: wait a little.") : String(localized: "Freesound answered with error \(code).")
        case .badResponse: return String(localized: "Freesound's answer could not be read.")
        }
    }
}

/// Freesound's API (v2): search and previews with the API key, original files with the user's sign-in (OAuth 2).
/// Nothing goes out unless Freesound is switched on in Settings.
nonisolated enum Freesound {
    static let base = URL(string: "https://freesound.org/apiv2/")!
    /// Where the sign-in comes back to: Freesound's own page for apps without a web address (set it as the callback
    /// address of your API credentials). SoundFinder catches the code on its way there.
    static let callbackURL = "http://freesound.org/home/app_permissions/permission_granted/"
    static let fields = "id,name,username,license,duration,tags,description,type,samplerate,channels,filesize,previews"

    // Keychain accounts
    static let clientIDAccount = "freesound.clientID"
    static let apiKeyAccount = "freesound.apiKey"
    static let tokensAccount = "freesound.tokens"

    static func licenseName(_ url: String) -> String {
        let lower = url.lowercased()
        if lower.contains("publicdomain/zero") { return "CC0 1.0" }
        if lower.contains("sampling+") { return "Sampling+" }
        if let range = lower.range(of: #"licenses/([a-z\-]+)/([0-9.]+)"#, options: .regularExpression) {
            let parts = lower[range].split(separator: "/")
            if parts.count >= 3 { return "CC \(parts[1].uppercased()) \(parts[2])" }
        }
        return url
    }

    /// Whether the licence asks for attribution, or forbids commercial use (shown next to every sound).
    static func licenseNote(_ name: String) -> String {
        if name.hasPrefix("CC0") { return String(localized: "No conditions") }
        var notes: [String] = []
        if name.contains("BY") { notes.append(String(localized: "credit the author")) }
        if name.contains("NC") { notes.append(String(localized: "not for commercial use")) }
        if name == "Sampling+" { notes.append(String(localized: "sampling only, credit the author")) }
        return notes.isEmpty ? "" : notes.joined(separator: ", ").prefix(1).uppercased() + notes.joined(separator: ", ").dropFirst()
    }

    static func searchRequest(_ text: String, page: Int = 1, apiKey: String) -> URLRequest {
        var components = URLComponents(url: base.appendingPathComponent("search/text/"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "query", value: text), URLQueryItem(name: "fields", value: fields),
            URLQueryItem(name: "page", value: String(page)), URLQueryItem(name: "page_size", value: "30"),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("Token \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    static func authorizeURL(clientID: String, state: String) -> URL {
        var components = URLComponents(url: base.appendingPathComponent("oauth2/authorize/"), resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID), URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "state", value: state),
        ]
        return components.url!
    }

    /// Exchanges the sign-in code (or a refresh token) for tokens.
    static func tokenRequest(clientID: String, apiKey: String, code: String? = nil, refreshToken: String? = nil) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("oauth2/access_token/"))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = ["client_id": clientID, "client_secret": apiKey]
        if let code {
            form["grant_type"] = "authorization_code"
            form["code"] = code
        } else if let refreshToken {
            form["grant_type"] = "refresh_token"
            form["refresh_token"] = refreshToken
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        request.httpBody = form.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .joined(separator: "&").data(using: .utf8)
        return request
    }

    static func downloadRequest(soundID: Int, accessToken: String) -> URLRequest {
        var request = URLRequest(url: base.appendingPathComponent("sounds/\(soundID)/download/"))
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return request
    }

    // MARK: - Calls

    static var apiKey: String? { Keychain.string(apiKeyAccount) }
    static var clientID: String? { Keychain.string(clientIDAccount) }

    static var tokens: FreesoundTokens? {
        get { Keychain.string(tokensAccount).flatMap { try? JSONDecoder().decode(FreesoundTokens.self, from: Data($0.utf8)) } }
        set { Keychain.set(newValue.flatMap { try? String(data: JSONEncoder().encode($0), encoding: .utf8) }, for: tokensAccount) }
    }

    static func search(_ text: String, page: Int = 1) async throws -> FreesoundPage {
        guard let apiKey, !apiKey.isEmpty else { throw FreesoundError.noKey }
        let (data, response) = try await URLSession.shared.data(for: searchRequest(text, page: page, apiKey: apiKey))
        try check(response)
        do { return try JSONDecoder().decode(FreesoundPage.self, from: data) } catch { throw FreesoundError.badResponse }
    }

    /// The sign-in code in an address Freesound sends back to (nil when it is another page, or the state differs).
    static func code(fromCallback url: URL, state: String?) -> String? {
        guard url.host?.hasSuffix("freesound.org") == true, url.path.contains("permission_granted"),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty else { return nil }
        if let state, let returned = items.first(where: { $0.name == "state" })?.value, returned != state { return nil }
        return code
    }

    static func exchange(code: String) async throws {
        guard let apiKey, let clientID else { throw FreesoundError.noKey }
        let (data, response) = try await URLSession.shared.data(for: tokenRequest(clientID: clientID, apiKey: apiKey, code: code))
        try check(response)
        tokens = try JSONDecoder().decode(FreesoundTokens.self, from: data)
    }

    /// A valid access token, refreshed when it has expired.
    static func accessToken() async throws -> String {
        guard let current = tokens else { throw FreesoundError.notSignedIn }
        if current.expires > Date().addingTimeInterval(60) { return current.accessToken }
        guard let apiKey, let clientID else { throw FreesoundError.noKey }
        let (data, response) = try await URLSession.shared.data(
            for: tokenRequest(clientID: clientID, apiKey: apiKey, refreshToken: current.refreshToken))
        try check(response)
        let fresh = try JSONDecoder().decode(FreesoundTokens.self, from: data)
        tokens = fresh
        return fresh.accessToken
    }

    /// Saves the original file (as uploaded) or the high-quality preview into `folder`, never over an existing file.
    static func download(_ sound: FreesoundSound, original: Bool, into folder: URL) async throws -> URL {
        let request: URLRequest
        var name = sound.name
        if original {
            request = downloadRequest(soundID: sound.id, accessToken: try await accessToken())
            if let type = sound.type, !type.isEmpty, (name as NSString).pathExtension.lowercased() != type.lowercased() {
                name += "." + type
            }
        } else {
            guard let preview = sound.previewURL else { throw FreesoundError.badResponse }
            request = URLRequest(url: preview)
            name = (name as NSString).deletingPathExtension + " (preview).mp3"
        }
        let (temporary, response) = try await URLSession.shared.download(for: request)
        try check(response)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var used = Set<String>()
        let destination = Exporter.uniqueURL(in: folder, name: RenamePattern.sanitized(name), used: &used)
        try FileManager.default.moveItem(at: temporary, to: destination)
        return destination
    }

    private static func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw FreesoundError.badResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw http.statusCode == 401 ? FreesoundError.notSignedIn : FreesoundError.http(http.statusCode)
        }
    }
}
