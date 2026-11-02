import Foundation

/// Looks through a folder and everything inside it for the files of missing sounds. A file is the one a sound
/// lost when it has the same name and size (and the same content, when both are known), or, renamed, the same
/// content: size and the fingerprint of its first and last bytes. Each sound and each file is used once.
nonisolated enum MissingFinder {
    struct Wanted: Sendable {
        let soundID: Int64
        let fileName: String
        let fileSize: Int64
        /// "" when it was never read.
        let fingerprint: String
    }

    struct Match: Sendable, Hashable {
        let soundID: Int64
        let url: URL
        /// Found by its content under another name.
        let renamed: Bool
    }

    /// `progress` gets the number of files looked at so far.
    static func find(_ wanted: [Wanted], in folder: URL, progress: (@Sendable (Int) -> Void)? = nil) -> [Match] {
        guard !wanted.isEmpty else { return [] }
        let byNameAndSize = Dictionary(grouping: wanted) { "\($0.fileName.lowercased())|\($0.fileSize)" }
        let bySize = Dictionary(grouping: wanted.filter { !$0.fingerprint.isEmpty }, by: \.fileSize)
        var matched = Set<Int64>()
        var matches: [Match] = []
        var looked = 0

        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        for case let url as URL in walker {
            if Task.isCancelled { break }
            guard LibraryScanner.supportedExtensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  let size = values.fileSize.map(Int64.init) else { continue }
            looked += 1
            if looked % 200 == 0 { progress?(looked) }
            var fingerprint: String?
            func content() -> String {
                if let fingerprint { return fingerprint }
                let read = FileIdentity.fingerprint(of: url)
                fingerprint = read
                return read
            }
            let sameName = (byNameAndSize["\(url.lastPathComponent.lowercased())|\(size)"] ?? []).filter {
                !matched.contains($0.soundID) && ($0.fingerprint.isEmpty || $0.fingerprint == content())
            }
            if let sound = sameName.first {
                matched.insert(sound.soundID)
                matches.append(Match(soundID: sound.soundID, url: url, renamed: false))
                continue
            }
            let sameContent = (bySize[size] ?? []).filter { !matched.contains($0.soundID) }
            if !sameContent.isEmpty, let sound = sameContent.first(where: { $0.fingerprint == content() }) {
                matched.insert(sound.soundID)
                matches.append(Match(soundID: sound.soundID, url: url, renamed: true))
            }
            if matched.count == wanted.count { break }
        }
        progress?(looked)
        return matches
    }
}
