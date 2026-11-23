import AVFoundation
import Foundation

/// Metadata read from one audio file on disk.
nonisolated struct ScannedSound: Sendable {
    let path: String
    let fileName: String
    let format: String
    let duration: Double?
    let sampleRate: Double?
    let channels: Int?
    let bitDepth: Int?
    let fileSize: Int64
    let modified: Double
    let library: String
    let folders: String
    let metadata: EmbeddedMetadata
    /// Volume + inode + content fingerprint: lets the file be recognised after a move.
    let identity: FileIdentity
    /// Only its name, size and date were read: its content is in the cloud (`CloudFiles`). It is read in full by
    /// the first scan that finds it on the Mac.
    var onlineOnly = false
}

/// What the database already knows about a file, used to skip unchanged files.
nonisolated struct KnownFile: Sendable {
    let modified: Double
    let fileSize: Int64
    /// MetadataReader.version the stored metadata came from.
    let metaVersion: Int
    /// An identity is stored. Rows from before schema v9 have none until a scan fills it in.
    let hasIdentity: Bool
    /// The row was marked missing; a file found at its path again must be read afresh.
    let missing: Bool
}

/// Identity of a file whose metadata is unchanged (rows that predate schema v9).
nonisolated struct IdentityUpdate: Sendable {
    let path: String
    let identity: FileIdentity
}

nonisolated struct ScanResult: Sendable {
    /// New or modified files only.
    let changed: [ScannedSound]
    /// Every audio path found, so files gone from disk can be told apart from files that moved.
    let seenPaths: Set<String>
    /// Identity for unchanged files that have none stored yet.
    var identityUpdates: [IdentityUpdate] = []
}

/// Walks a folder and reads audio metadata. Pure and synchronous: run it off the main actor.
nonisolated enum LibraryScanner {
    static let supportedExtensions: Set<String> = ["wav", "aif", "aiff", "mp3", "m4a", "flac"]

    private static let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]

    /// `progress` is told how many audio files were looked at so far, every 250 files.
    static func scan(root: URL, known: [String: KnownFile], progress: (@Sendable (Int) -> Void)? = nil) -> ScanResult {
        let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants])

        var changed: [ScannedSound] = []
        var identityUpdates: [IdentityUpdate] = []
        var seen = Set<String>()

        while let url = enumerator?.nextObject() as? URL {
            let ext = url.pathExtension.lowercased()
            guard supportedExtensions.contains(ext),
                  let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else { continue }

            let size = Int64(values.fileSize ?? 0)
            let modified = values.contentModificationDate?.timeIntervalSince1970 ?? 0
            seen.insert(url.path)
            if let progress, seen.count % 250 == 0 { progress(seen.count) }

            if let old = known[url.path], old.modified == modified, old.fileSize == size,
               old.metaVersion == MetadataReader.version, !old.missing {
                if !old.hasIdentity, !CloudFiles.isOnlineOnly(url.path) {
                    identityUpdates.append(IdentityUpdate(path: url.path, identity: FileIdentity.read(url: url)))
                }
                continue
            }
            changed.append(describe(url: url, root: root.path, ext: ext, size: size, modified: modified))
        }
        return ScanResult(changed: changed, seenPaths: seen, identityUpdates: identityUpdates)
    }

    /// Reads one file the way a scan would. Nil when it is not a supported audio file.
    /// Used to relocate a missing sound to a file the user picked.
    static func inspect(url: URL, root: String) -> ScannedSound? {
        let ext = url.pathExtension.lowercased()
        guard supportedExtensions.contains(ext),
              let values = try? url.resourceValues(forKeys: Set(keys)),
              values.isRegularFile == true else { return nil }
        return describe(
            url: url, root: root, ext: ext,
            size: Int64(values.fileSize ?? 0),
            modified: values.contentModificationDate?.timeIntervalSince1970 ?? 0)
    }

    private static func describe(
        url: URL, root: String, ext: String, size: Int64, modified: Double
    ) -> ScannedSound {
        let place = LibraryPath.parts(root: root, path: url.path)
        // a file whose audio is in the cloud: opening it would download it
        if CloudFiles.isOnlineOnly(url.path) {
            var identity = FileIdentity()
            var info = stat()
            if stat(url.path, &info) == 0 { identity.fileID = Int64(bitPattern: UInt64(info.st_ino)) }
            identity.volumeID = (try? url.resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString ?? ""
            return ScannedSound(
                path: url.path, fileName: url.lastPathComponent, format: ext, duration: nil, sampleRate: nil, channels: nil,
                bitDepth: nil, fileSize: size, modified: modified, library: place.library, folders: place.folders,
                metadata: EmbeddedMetadata(), identity: identity, onlineOnly: true)
        }
        var duration: Double?
        var sampleRate: Double?
        var channels: Int?
        var bitDepth: Int?
        if let file = try? AVAudioFile(forReading: url) {
            let format = file.fileFormat
            sampleRate = format.sampleRate
            channels = Int(format.channelCount)
            if format.sampleRate > 0 { duration = Double(file.length) / format.sampleRate }
            bitDepth = Self.bitDepth(of: format)
        }
        return ScannedSound(
            path: url.path, fileName: url.lastPathComponent, format: ext,
            duration: duration, sampleRate: sampleRate, channels: channels, bitDepth: bitDepth,
            fileSize: size, modified: modified, library: place.library, folders: place.folders,
            metadata: MetadataReader.read(url: url),
            identity: FileIdentity.read(url: url))
    }

    /// Bits per sample as stored in the file (16, 24, 32…), Apple Lossless and FLAC included (their flags say it). Nil
    /// for lossy formats and when unknown: an m4a with a bit depth is Apple Lossless, one without is AAC.
    private static func bitDepth(of format: AVAudioFormat) -> Int? {
        let description = format.streamDescription.pointee
        var bits = Int(description.mBitsPerChannel)
        if bits == 0, description.mFormatID == kAudioFormatAppleLossless || description.mFormatID == kAudioFormatFLAC {
            // kAppleLosslessFormatFlag_16/20/24/32BitSourceData, which FLAC uses too
            switch description.mFormatFlags {
            case 1: bits = 16
            case 2: bits = 20
            case 3: bits = 24
            case 4: bits = 32
            default: break
            }
        }
        if bits == 0, let value = format.settings[AVLinearPCMBitDepthKey] as? Int { bits = value }
        return bits > 0 ? bits : nil
    }
}
