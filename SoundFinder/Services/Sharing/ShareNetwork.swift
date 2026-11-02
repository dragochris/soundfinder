import Foundation
import Network

/// The wire between two SoundFinders: each message is a 4-byte length (big-endian) and that many bytes of JSON; an
/// answer's head may be followed by raw bytes (a file). One request per connection.
nonisolated enum ShareNetwork {
    /// Who may connect: this Mac, the home network (private ranges, link-local) and Tailscale (100.64.0.0/10 and
    /// fd7a:115c:a1e0::/48). Anything else, the open internet included, is turned away.
    static func isAllowed(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        switch host {
        case .ipv4(let address): return isAllowed(ipv4: [UInt8](address.rawValue))
        case .ipv6(let address):
            let bytes = [UInt8](address.rawValue)
            if bytes.count == 16, bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
                return isAllowed(ipv4: Array(bytes[12..<16]))   // an IPv4 address written as IPv6
            }
            return isAllowed(ipv6: bytes)
        default: return false
        }
    }

    static func isAllowed(ipv4 bytes: [UInt8]) -> Bool {
        guard bytes.count == 4 else { return false }
        switch (bytes[0], bytes[1]) {
        case (127, _), (10, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        case (100, 64...127): return true   // Tailscale
        default: return false
        }
    }

    static func isAllowed(ipv6 bytes: [UInt8]) -> Bool {
        guard bytes.count == 16 else { return false }
        if bytes[0..<15].allSatisfy({ $0 == 0 }) && bytes[15] == 1 { return true }          // ::1
        if bytes[0] == 0xFE && bytes[1] & 0xC0 == 0x80 { return true }                       // fe80::/10
        if bytes[0..<6] == [0xFD, 0x7A, 0x11, 0x5C, 0xA1, 0xE0] { return true }              // Tailscale
        return false
    }

    /// This Mac's addresses a friend could use: Tailscale's first, then the home network's.
    static func localAddresses() -> (tailscale: [String], home: [String]) {
        var tailscale: [String] = [], home: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return ([], []) }
        defer { freeifaddrs(list) }
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let entry = cursor?.pointee {
            defer { cursor = entry.ifa_next }
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let value = String(cString: text)
            let bytes = value.split(separator: ".").compactMap { UInt8($0) }
            guard bytes.count == 4, bytes[0] != 127, isAllowed(ipv4: bytes) else { continue }
            if bytes[0] == 100 { tailscale.append(value) } else if bytes[0] != 169 { home.append(value) }
        }
        return (tailscale, home)
    }

    // MARK: - Messages

    static func frame(_ data: Data) -> Data {
        var length = UInt32(data.count).bigEndian
        return Data(bytes: &length, count: 4) + data
    }

    /// Exactly `count` bytes, or an error when the other side closed first.
    static func receive(_ count: Int, on connection: NWConnection) async throws -> Data {
        var collected = Data()
        while collected.count < count {
            let chunk: Data = try await withCheckedThrowingContinuation { continuation in
                connection.receive(minimumIncompleteLength: 1, maximumLength: min(count - collected.count, 1 << 20)) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else if isComplete {
                        continuation.resume(throwing: ShareError.badAnswer)
                    } else {
                        continuation.resume(returning: Data())
                    }
                }
            }
            collected.append(chunk)
        }
        return collected
    }

    static func receiveMessage(on connection: NWConnection, limit: Int = 1 << 20) async throws -> Data {
        let head = try await receive(4, on: connection)
        let length = Int(head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
        guard length <= limit else { throw ShareError.badAnswer }
        return try await receive(length, on: connection)
    }

    static func send(_ data: Data, on connection: NWConnection) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// Waits until the connection is ready (or fails, or `seconds` pass).
    static func ready(_ connection: NWConnection, queue: DispatchQueue, seconds: Double = 8) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume() }
                case .failed(let error): once.run { continuation.resume(throwing: ShareError.unreachable(error.localizedDescription)) }
                case .waiting(let error): once.run { continuation.resume(throwing: ShareError.unreachable(error.localizedDescription)) }
                case .cancelled: once.run { continuation.resume(throwing: ShareError.unreachable("cancelled")) }
                default: break
                }
            }
            connection.start(queue: queue)
            queue.asyncAfter(deadline: .now() + seconds) {
                once.run { continuation.resume(throwing: ShareError.unreachable(String(localized: "no answer"))) }
            }
        }
    }

    /// Runs its block the first time only.
    final class Once: @unchecked Sendable {
        private var done = false
        private let lock = NSLock()
        func run(_ body: () -> Void) {
            lock.lock()
            let first = !done
            done = true
            lock.unlock()
            if first { body() }
        }
    }
}
