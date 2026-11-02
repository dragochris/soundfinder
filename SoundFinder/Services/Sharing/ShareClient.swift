import Foundation
import Network

/// Asks a friend's shared library: what it shares, a page of a search, a sound's file.
nonisolated enum ShareClient {
    private static let queue = DispatchQueue(label: "SoundFinder.sharing.client")

    static func info(_ code: ShareCode) async throws -> ShareInfo {
        try await ask(ShareRequest(token: code.token, operation: .info), code: code)
    }

    static func search(_ code: ShareCode, text: String, tagID: Int64? = nil, categoryID: Int64? = nil, listID: Int64? = nil,
                       kind: String? = nil, offset: Int = 0, limit: Int = 200) async throws -> SharePage {
        var request = ShareRequest(token: code.token, operation: .search)
        request.text = text
        request.tagID = tagID
        request.categoryID = categoryID
        request.listID = listID
        request.kind = kind
        request.offset = offset
        request.limit = limit
        return try await ask(request, code: code)
    }

    /// Saves the sound's file into `folder` (named as on the other Mac, never over a file already there) and returns
    /// where. `download` is false to listen (allowed for every shared sound), true to keep it (only where allowed).
    static func audio(_ code: ShareCode, soundID: Int64, download: Bool, into folder: URL) async throws -> URL {
        var request = ShareRequest(token: code.token, operation: .audio)
        request.soundID = soundID
        request.download = download
        let connection = try await open(code)
        defer { connection.cancel() }
        try await ShareNetwork.send(ShareNetwork.frame(try JSONEncoder().encode(request)), on: connection)
        let head = try await head(on: connection)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let given = (head.fileName.map { ($0 as NSString).lastPathComponent } ?? "")
        var used = Set<String>()
        let destination = Exporter.uniqueURL(in: folder, name: given.isEmpty ? "\(soundID).wav" : given, used: &used)
        let partial = destination.appendingPathExtension("part")
        FileManager.default.createFile(atPath: partial.path, contents: nil)
        let handle = try FileHandle(forWritingTo: partial)
        do {
            var received = 0
            while received < head.length {
                let chunk = try await ShareNetwork.receive(min(head.length - received, 1 << 20), on: connection)
                try handle.write(contentsOf: chunk)
                received += chunk.count
            }
            try handle.close()
            try FileManager.default.moveItem(at: partial, to: destination)
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: partial)
            throw error
        }
        return destination
    }

    // MARK: - Wire

    private static func ask<T: Decodable>(_ request: ShareRequest, code: ShareCode) async throws -> T {
        let connection = try await open(code)
        defer { connection.cancel() }
        try await ShareNetwork.send(ShareNetwork.frame(try JSONEncoder().encode(request)), on: connection)
        let head = try await head(on: connection)
        let body = try await ShareNetwork.receive(head.length, on: connection)
        do { return try JSONDecoder().decode(T.self, from: body) } catch { throw ShareError.badAnswer }
    }

    private static func open(_ code: ShareCode) async throws -> NWConnection {
        guard let port = NWEndpoint.Port(rawValue: code.port) else { throw ShareError.badAnswer }
        let connection = NWConnection(host: NWEndpoint.Host(code.host), port: port, using: .tcp)
        do {
            try await ShareNetwork.ready(connection, queue: queue)
        } catch {
            connection.cancel()
            throw error
        }
        return connection
    }

    private static func head(on connection: NWConnection) async throws -> ShareResponseHead {
        let data = try await ShareNetwork.receiveMessage(on: connection, limit: 64 * 1024)
        guard let head = try? JSONDecoder().decode(ShareResponseHead.self, from: data) else { throw ShareError.badAnswer }
        if let error = head.error { throw ShareError.refused(error) }
        return head
    }
}
