import CryptoKit
import Foundation

/// What makes a file the same file when its path changes: where it lives on disk (volume + inode)
/// and what is in it (size + a hash of its first and last bytes).
///
/// Neither part is enough alone. Inodes are reused on FAT/exFAT after a delete, so a matching inode
/// only breaks ties; the fingerprint is what decides. Reading it costs at most 128 KB per file.
nonisolated struct FileIdentity: Equatable, Sendable {
    /// Volume UUID; "" when the volume has none (some network shares).
    var volumeID = ""
    /// Inode number on that volume; 0 when unknown.
    var fileID: Int64 = 0
    /// "<size>:<SHA-256 hex of the first and last 64 KB>"; "" for an empty or unreadable file.
    var fingerprint = ""

    /// Bytes hashed from each end of the file. A file up to twice this size is hashed whole.
    static let sampleLength = 64 * 1024

    /// Some identity has been stored (an unreadable or empty file may only have volume and inode).
    var isKnown: Bool { !volumeID.isEmpty || fileID != 0 || !fingerprint.isEmpty }

    /// Same volume and same inode: very likely the very same file after a move or rename.
    func isSameFile(as other: FileIdentity) -> Bool {
        !volumeID.isEmpty && volumeID == other.volumeID && fileID != 0 && fileID == other.fileID
    }

    static func read(url: URL) -> FileIdentity {
        var identity = FileIdentity()
        identity.volumeID = (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString ?? ""
        var info = stat()
        if stat(url.path, &info) == 0 {
            identity.fileID = Int64(bitPattern: UInt64(info.st_ino))
        }
        identity.fingerprint = fingerprint(of: url)
        return identity
    }

    static func fingerprint(of url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            guard size > 0 else { return "" }
            let sample = UInt64(sampleLength)
            let headLength = min(sample, size)
            // The tail starts where the head ends, so a small file is hashed once, not twice.
            let tailStart = max(size > sample ? size - sample : 0, headLength)

            var hasher = SHA256()
            try handle.seek(toOffset: 0)
            guard let head = try handle.read(upToCount: Int(headLength)), head.count == Int(headLength) else {
                return ""
            }
            hasher.update(data: head)
            if tailStart < size {
                try handle.seek(toOffset: tailStart)
                let tailLength = Int(size - tailStart)
                guard let tail = try handle.read(upToCount: tailLength), tail.count == tailLength else {
                    return ""
                }
                hasher.update(data: tail)
            }
            let hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()
            return "\(size):\(hex)"
        } catch {
            return ""
        }
    }
}
