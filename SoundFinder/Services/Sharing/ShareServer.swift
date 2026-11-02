import Foundation
import Network

/// Serves the shared libraries to friends while SoundFinder is open: their searches, the tags, categories and lists
/// chosen, and the audio (to listen to, and to download where allowed). It reads the catalogue on its own connection
/// and its own queue, never touches the files except to read them, and answers only Tailscale and the home network.
nonisolated final class ShareServer: @unchecked Sendable {
    /// What friends did that is worth the log: "Marco listened to “Door 01.wav”".
    var onEvent: (@Sendable (String) -> Void)?

    private let queue = DispatchQueue(label: "SoundFinder.sharing")
    private var listener: NWListener?
    private var repository: SoundRepository?
    private let lock = NSLock()
    private var current = ShareSettings()

    var settings: ShareSettings {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }

    /// Listens on the settings' port. Throws when the port cannot be opened (another app has it).
    func start(catalogue: URL, settings: ShareSettings) throws {
        stop()
        self.settings = settings
        let database = try DatabaseManager(url: catalogue)
        repository = SoundRepository(db: database)
        guard let port = NWEndpoint.Port(rawValue: settings.port) else { throw ShareError.refused(String(localized: "Not a valid port")) }
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters, on: port)
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
        self.listener = listener
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    var isRunning: Bool { listener != nil }

    private func accept(_ connection: NWConnection) {
        guard ShareNetwork.isAllowed(connection.endpoint) else {
            connection.cancel()   // not Tailscale, not the home network
            return
        }
        connection.start(queue: queue)
        Task {
            defer { connection.cancel() }
            do {
                let data = try await ShareNetwork.receiveMessage(on: connection, limit: 64 * 1024)
                let request = try JSONDecoder().decode(ShareRequest.self, from: data)
                try await answer(request, on: connection)
            } catch {
                try? await reply(error: String(localized: "The request could not be read."), on: connection)
            }
        }
    }

    // MARK: - Answers

    private func answer(_ request: ShareRequest, on connection: NWConnection) async throws {
        let settings = self.settings
        guard settings.isOn, let friend = settings.invite(token: request.token) else {
            try await reply(error: String(localized: "This invitation is not valid (any more). Ask for a new one."), on: connection)
            return
        }
        switch request.operation {
        case .info:
            try await reply(json: try onQueue { try self.info(settings) }, on: connection)
        case .search:
            try await reply(json: try onQueue { try self.search(request, settings) }, on: connection)
        case .audio:
            guard let id = request.soundID, let sound = try onQueue({ try self.sharedSound(id, settings) }) else {
                try await reply(error: String(localized: "This sound is not shared."), on: connection)
                return
            }
            let key = "\(sound.rootID)|\(sound.library)"
            if request.download, !settings.downloadable.contains(key) {
                try await reply(error: String(localized: "Downloads are not allowed from this library."), on: connection)
                return
            }
            try await sendFile(sound.url, on: connection)
            onEvent?(request.download
                ? String(localized: "\(friend.name) downloaded “\(sound.fileName)” from the shared library")
                : String(localized: "\(friend.name) listened to “\(sound.fileName)” from the shared library"))
        }
    }

    /// The catalogue is read on the server's queue only (one connection, used by one thread at a time).
    private func onQueue<T>(_ body: @escaping () throws -> T) throws -> T {
        try queue.sync { try body() }
    }

    private func sharedLibraries(_ settings: ShareSettings) throws -> [LibraryInfo] {
        try repository?.libraries().filter { settings.libraries.contains($0.key) } ?? []
    }

    private func info(_ settings: ShareSettings) throws -> ShareInfo {
        guard let repository else { throw ShareError.badAnswer }
        let libraries = try sharedLibraries(settings)
        return ShareInfo(
            name: settings.name,
            libraries: libraries.map { .init(key: $0.key, name: $0.name, downloadable: settings.downloadable.contains($0.key)) },
            lists: try repository.playlists().filter { settings.lists.contains($0.id) }.map { .init(id: $0.id, name: $0.name) },
            tags: try repository.tags().map { .init(id: $0.id, name: $0.name) },
            categories: try repository.categories().map { .init(id: $0.id, name: $0.label.isEmpty ? $0.code : "\($0.code) · \($0.label)") })
    }

    /// Filters that keep everything outside the shared libraries out.
    private func filters(_ settings: ShareSettings) throws -> SearchFilters {
        var filters = SearchFilters()
        let all = try repository?.libraries().map(\.key) ?? []
        filters.disabledLibraries = Set(all).subtracting(settings.libraries)
        return filters
    }

    private func search(_ request: ShareRequest, _ settings: ShareSettings) throws -> SharePage {
        guard let repository, !settings.libraries.isEmpty else { return SharePage(sounds: [], hasMore: false) }
        var filters = try filters(settings)
        filters.tagIDs = request.tagID.map { [$0] } ?? []
        filters.categoryIDs = request.categoryID.map { [$0] } ?? []
        if let list = request.listID, settings.lists.contains(list) { filters.playlistID = list }
        filters.kind = request.kind.flatMap(SoundKind.init(rawValue:))
        let limit = min(max(request.limit, 1), 500), offset = max(request.offset, 0)
        let libraryNames = try sharedLibraries(settings).map(\.name)
        let found = try repository.search(SearchQuery.parse(request.text, knownLibraries: libraryNames), filters: filters, limit: offset + limit + 1)
            .filter { !$0.missing }
        let page = Array(found.dropFirst(offset).prefix(limit))
        let tags = try names(of: page.map(\.id), table: "sound_tags", join: "tags t ON t.id = x.tag_id", column: "t.name")
        let categories = try names(of: page.map(\.id), table: "sound_categories", join: "categories t ON t.id = x.category_id", column: "t.code")
        return SharePage(
            sounds: page.map { remote($0, tags: tags[$0.id] ?? [], categories: categories[$0.id] ?? [], settings: settings) },
            hasMore: found.count > offset + limit)
    }

    /// The tag or category names of these sounds only (not the whole catalogue's).
    private func names(of ids: [Int64], table: String, join: String, column: String) throws -> [Int64: [String]] {
        guard let repository, !ids.isEmpty else { return [:] }
        let list = ids.map(String.init).joined(separator: ",")
        var result: [Int64: [String]] = [:]
        for (id, name) in try repository.db.query(
            "SELECT x.sound_id, \(column) FROM \(table) x JOIN \(join) WHERE x.sound_id IN (\(list)) ORDER BY \(column) COLLATE NOCASE",
            map: { ($0.int(0), $0.text(1)) }) {
            result[id, default: []].append(name)
        }
        return result
    }

    private func sharedSound(_ id: Int64, _ settings: ShareSettings) throws -> Sound? {
        guard let repository else { return nil }
        var filters = try filters(settings)
        filters.soundIDs = [id]
        return try repository.search(SearchQuery(), filters: filters, limit: 1).first { !$0.missing && settings.libraries.contains("\($0.rootID)|\($0.library)") }
    }

    private func remote(_ sound: Sound, tags: [String], categories: [String], settings: ShareSettings) -> RemoteSound {
        var tempoAndKey: [String] = []
        if let bpm = sound.music?.bpm { tempoAndKey.append(bpm == bpm.rounded() ? "\(Int(bpm)) BPM" : String(format: "%.1f BPM", bpm)) }
        if let key = sound.music?.key { tempoAndKey.append([key, sound.music?.camelot].compactMap { $0 }.joined(separator: " ")) }
        return RemoteSound(
            id: sound.id, name: sound.listName, fileName: sound.fileName, library: sound.library, folders: sound.folders,
            duration: sound.duration, format: sound.format, sampleFormat: sound.sampleFormatShort, channels: sound.channelLabel,
            fileSize: sound.fileSize, kind: sound.kind?.rawValue ?? "", rating: sound.rating,
            tempoAndKey: tempoAndKey.joined(separator: " · "), tags: tags, categories: categories,
            downloadable: settings.downloadable.contains("\(sound.rootID)|\(sound.library)"))
    }

    // MARK: - Sending

    private func reply(json value: some Encodable, on connection: NWConnection) async throws {
        let body = try JSONEncoder().encode(value)
        try await send(head: ShareResponseHead(length: body.count), on: connection)
        try await ShareNetwork.send(body, on: connection)
    }

    private func reply(error: String, on connection: NWConnection) async throws {
        try await send(head: ShareResponseHead(error: error, length: 0), on: connection)
    }

    private func send(head: ShareResponseHead, on connection: NWConnection) async throws {
        try await ShareNetwork.send(ShareNetwork.frame(try JSONEncoder().encode(head)), on: connection)
    }

    /// The file as it is, a megabyte at a time (never all in memory).
    private func sendFile(_ url: URL, on connection: NWConnection) async throws {
        guard let handle = try? FileHandle(forReadingFrom: url),
              let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int else {
            try await reply(error: String(localized: "The file cannot be read on the other Mac."), on: connection)
            return
        }
        defer { try? handle.close() }
        try await send(head: ShareResponseHead(length: size, fileName: url.lastPathComponent), on: connection)
        var sent = 0
        while sent < size {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            try await ShareNetwork.send(chunk, on: connection)
            sent += chunk.count
        }
    }
}
