import Foundation

/// Cards and sticks: when a recorder's card or a USB stick is connected, the audio files on it that the library does
/// not have yet (by name and size, which a copy keeps), so Import can offer them. Disks that hold a library folder
/// are not cards, and only the first files of a big disk are looked at.
nonisolated enum RemovableAudio {
    /// A connected card or stick and its new audio files.
    struct Found: Identifiable, Equatable, Sendable {
        let volume: URL
        let name: String
        let files: [URL]
        var id: String { volume.path }
    }

    /// How the catalogue and a file on a card are compared.
    static func key(name: String, size: Int64) -> String { "\(name.lowercased())|\(size)" }

    /// A local volume that can be removed or ejected (cards, sticks, external disks), not a network share.
    static func isRemovable(_ volume: URL) -> Bool {
        guard let values = try? volume.resourceValues(forKeys: [.volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsLocalKey]),
              values.volumeIsLocal != false else { return false }
        return values.volumeIsRemovable == true || values.volumeIsEjectable == true
    }

    /// Whether a library folder is on this volume (or is it).
    static func holdsLibrary(_ volume: URL, roots: [String]) -> Bool {
        let base = LibraryPath.normalized(volume.standardizedFileURL.path)
        return roots.contains { root in
            let path = LibraryPath.normalized(root)
            return path == base || path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        }
    }

    /// The audio files in `folder` (subfolders included, hidden ones left out) that are not in `known`. Stops after
    /// `limit` files and folders looked at.
    static func newAudio(in folder: URL, known: Set<String>, limit: Int = 20_000) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [URL] = [], looked = 0
        while let url = enumerator.nextObject() as? URL, looked < limit {
            looked += 1
            guard LibraryScanner.supportedExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), values.isRegularFile == true
            else { continue }
            if !known.contains(key(name: url.lastPathComponent, size: Int64(values.fileSize ?? 0))) { found.append(url) }
        }
        return found
    }
}
