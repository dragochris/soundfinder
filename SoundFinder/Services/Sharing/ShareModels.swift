import Foundation

// Sharing the library with friends: their SoundFinder sees the libraries you choose (with your tags, categories and
// the lists you choose), listens, and downloads where you allow it. They change nothing. The two Macs talk over
// Tailscale or the home network: SoundFinder only answers addresses of those (see `ShareNetwork`), never the open
// internet, and Tailscale encrypts the traffic.

/// What is shared from this catalogue, chosen in Settings ▸ Sharing.
nonisolated struct ShareSettings: Codable, Equatable, Sendable {
    /// The catalogue the choices belong to (library keys only mean something inside one).
    var catalogue = ""
    var isOn = false
    var port: UInt16 = ShareSettings.defaultPort
    /// Library keys ("<root id>|<name>") friends can see and listen to.
    var libraries: Set<String> = []
    /// Of those, the ones they can also download from.
    var downloadable: Set<String> = []
    /// Lists they can see (their sounds in shared libraries only).
    var lists: Set<Int64> = []
    /// What friends see as the library's name.
    var name = ""
    var invites: [ShareInvite] = []

    static let defaultPort: UInt16 = 47_800

    static func load(catalogue: String, _ defaults: UserDefaults = .standard) -> ShareSettings {
        guard let data = defaults.data(forKey: Prefs.sharing),
              let saved = try? JSONDecoder().decode(ShareSettings.self, from: data), saved.catalogue == catalogue else {
            return ShareSettings(catalogue: catalogue)
        }
        return saved
    }

    func save(_ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Prefs.sharing)
    }

    /// The friend this token belongs to; nil when it was never given or was revoked.
    func invite(token: String) -> ShareInvite? {
        let given = Array(token.utf8)
        return invites.first { invite in
            let known = Array(invite.token.utf8)
            // the same time whatever the token, so it cannot be guessed a character at a time
            guard known.count == given.count else { return false }
            return zip(known, given).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
        }
    }
}

/// One friend's way in: a name to know who it is, and the secret their SoundFinder sends with every request.
nonisolated struct ShareInvite: Codable, Hashable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var token: String
    var created = Date()

    init(name: String) {
        self.name = name
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        token = Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

/// The code a friend pastes into their SoundFinder: where to find the library and the invite's secret.
nonisolated struct ShareCode: Codable, Equatable, Sendable {
    var host: String
    var port: UInt16
    var token: String
    var name: String

    static let prefix = "soundfinder-share:"

    var text: String {
        let json = (try? JSONEncoder().encode(self)) ?? Data()
        return Self.prefix + json.base64EncodedString()
    }

    init(host: String, port: UInt16, token: String, name: String) {
        self.host = host
        self.port = port
        self.token = token
        self.name = name
    }

    /// Nil when the text is not a share code (spaces and line breaks around it are fine).
    init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(Self.prefix), let data = Data(base64Encoded: String(trimmed.dropFirst(Self.prefix.count))),
              let decoded = try? JSONDecoder().decode(ShareCode.self, from: data), !decoded.host.isEmpty, !decoded.token.isEmpty else {
            return nil
        }
        self = decoded
    }
}

// MARK: - Messages

/// What a friend's SoundFinder asks.
nonisolated struct ShareRequest: Codable, Sendable {
    enum Operation: String, Codable, Sendable { case info, search, audio }

    var token: String
    var operation: Operation
    /// search
    var text = ""
    var tagID: Int64?
    var categoryID: Int64?
    var listID: Int64?
    var kind: String?
    var offset = 0
    var limit = 200
    /// audio
    var soundID: Int64?
    var download = false
}

/// The answer's head; for audio the file's bytes follow it.
nonisolated struct ShareResponseHead: Codable, Sendable {
    var error: String?
    /// Bytes that follow (a JSON body, or the file).
    var length: Int
    /// The file's name, for audio.
    var fileName: String?
}

nonisolated struct ShareInfo: Codable, Equatable, Sendable {
    struct Library: Codable, Equatable, Sendable { var key: String; var name: String; var downloadable: Bool }
    struct Item: Codable, Equatable, Hashable, Sendable { var id: Int64; var name: String }

    var name: String
    var libraries: [Library]
    var lists: [Item]
    var tags: [Item]
    var categories: [Item]
}

/// A sound as friends see it: what it is, never where it lives on your disk.
nonisolated struct RemoteSound: Codable, Identifiable, Hashable, Sendable {
    var id: Int64
    var name: String
    var fileName: String
    var library: String
    var folders: String
    var duration: Double?
    var format: String
    var sampleFormat: String
    var channels: String
    var fileSize: Int64
    var kind: String
    var rating: Int
    var tempoAndKey: String
    var tags: [String]
    var categories: [String]
    var downloadable: Bool
}

nonisolated struct SharePage: Codable, Sendable {
    var sounds: [RemoteSound]
    var hasMore: Bool
}

nonisolated enum ShareError: LocalizedError, Sendable {
    case refused(String)
    case unreachable(String)
    case badAnswer

    var errorDescription: String? {
        switch self {
        case .refused(let reason): return reason
        case .unreachable(let detail): return String(localized: "The shared library cannot be reached (\(detail)). Is the other Mac on, with SoundFinder open, and are you both on Tailscale or the same network?")
        case .badAnswer: return String(localized: "The shared library gave an answer SoundFinder does not understand.")
        }
    }
}
