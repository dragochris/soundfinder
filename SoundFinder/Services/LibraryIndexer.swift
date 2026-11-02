import Foundation

/// Outcome of one folder scan.
nonisolated struct IndexSummary: Equatable, Sendable {
    /// Files seen for the first time.
    var added = 0
    /// Files at a known path whose content or metadata changed.
    var updated = 0
    /// Files that were found at a new path and kept their sound (move, rename, renamed folder).
    var moved = 0
    /// Files that were in the library, are no longer on disk, and are now marked missing.
    var missing = 0
    var unchanged = 0
}

enum IndexError: LocalizedError {
    case folderNotFound(String)
    case notAudioFile(String)
    case notInLibrary(String)

    var errorDescription: String? {
        switch self {
        case .folderNotFound(let path):
            return String(localized: "Folder not found or not a directory: \(path). Existing entries were kept.")
        case .notAudioFile(let name):
            return String(localized: "“\(name)” is not a supported audio file.")
        case .notInLibrary(let name):
            return String(localized: "“\(name)” is not inside one of your library folders. Import its folder first.")
        }
    }
}

/// Finds supported audio files in a folder and inserts or updates them in SQLite.
///
/// A sound is its row, not its path. Re-running on the same folder is safe: unchanged files
/// (same mtime and size) are skipped without reading them again; a file at a known path is
/// updated in place; a file at a new path inherits the row of a vanished file with the same content
/// (so moving or renaming files and folders keeps tags, stars, playlists…); a file that vanished
/// without a trace is marked missing, not deleted. A folder that cannot be reached (unmounted
/// drive) is not scanned at all, so its sounds are left exactly as they are.
final class LibraryIndexer {
    private let repository: SoundRepository

    init(repository: SoundRepository) {
        self.repository = repository
    }

    /// `progress` gets the number of files looked at so far and, on a rescan, how many the folder had last time.
    /// `requested`: the user asked for it (adding a folder); otherwise it is a check running by itself (at launch),
    /// at the lower priority the power setting gives background work.
    func index(folder: URL, requested: Bool = true, progress: (@Sendable (Int, Int?) -> Void)? = nil) async throws -> IndexSummary {
        // Resolve symlinks so the same folder reached by two routes yields identical paths.
        let root = folder.resolvingSymlinksInPath().standardizedFileURL

        // An unmounted drive must not look like "every file was deleted".
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory),
              isDirectory.boolValue else {
            throw IndexError.folderNotFound(root.path)
        }

        let rootID = try repository.rootID(for: root.path)
        let known = try repository.knownFiles(rootID: rootID)

        // File walking, hashing and metadata reading happen off the main actor.
        let expected = known.isEmpty ? nil : known.count
        let result = await Task.detached(priority: PowerPolicy.priority(requested: requested)) {
            LibraryScanner.scan(root: root, known: known, progress: progress.map { report in
                { @Sendable seen in report(seen, expected.flatMap { seen <= $0 ? $0 : nil }) }
            })
        }.value

        var summary = try repository.apply(result, rootID: rootID)
        summary.unchanged = result.seenPaths.count - result.changed.count
        return summary
    }

    /// Points a sound (normally a missing one) at a file the user picked. The file must be inside
    /// one of the scanned folders, otherwise the next scan would just mark it missing again.
    func relocate(soundID: Int64, to file: URL) async throws {
        // Same normalisation as `index(folder:)`: resolve the folder, keep the file name.
        let url = file.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
            .appendingPathComponent(file.lastPathComponent)
        guard let root = try repository.rootContaining(path: url.path) else {
            throw IndexError.notInLibrary(url.lastPathComponent)
        }
        let scanned = await Task.detached(priority: .userInitiated) {
            LibraryScanner.inspect(url: url, root: root.path)
        }.value
        guard let scanned else { throw IndexError.notAudioFile(url.lastPathComponent) }
        try repository.relocate(soundID: soundID, to: scanned, rootID: root.id)
    }
}
