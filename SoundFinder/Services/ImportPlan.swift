import AVFoundation
import Foundation

/// What to do with one part of a folder being imported.
nonisolated enum ImportChoice: Hashable, Sendable {
    /// Leave the type open: a proposal (if any) waits in Suggestions.
    case later
    /// No type, and no type proposals for these sounds.
    case none
    /// Set this type on all its sounds now.
    case kind(SoundKind)
}

/// One subfolder (or the loose files) of a folder about to be imported.
nonisolated struct ImportFolder: Identifiable, Hashable, Sendable {
    /// Path relative to the imported folder; "" for the files directly inside it.
    let path: String
    let fileCount: Int
    let proposal: SoundKind?
    let confidence: Double
    var choice: ImportChoice = .later

    var id: String { path }
    var name: String { path.isEmpty ? String(localized: "Files directly in the folder") : path }
}

/// Where imported files end up. The files themselves are never changed: they stay, are copied, or are moved
/// (on another disk: copied, then the original goes to the Trash, from where it can be put back).
nonisolated enum ImportDestination: Hashable, Sendable {
    /// Catalogued where they are.
    case inPlace
    /// Copied into this folder (keeping their subfolders).
    case copy(URL)
    /// Moved into this folder (keeping their subfolders).
    case move(URL)

    var folder: URL? {
        switch self {
        case .inPlace: return nil
        case .copy(let url), .move(let url): return url
        }
    }
}

/// A file that will probably not be wanted as it is.
nonisolated struct ImportProblem: Identifiable, Hashable, Sendable {
    let url: URL
    let reason: String
    var id: URL { url }
}

/// The import sheet's content: what is being imported (a folder, or files), what it holds, and what to do with it.
nonisolated struct ImportPlan: Identifiable, Sendable {
    /// The folder imported; for loose files, the folder they are in (or the one they share).
    let url: URL
    /// Loose files instead of the whole folder.
    var files: [URL]?
    /// Every audio file found.
    var audio: [URL] = []
    var folders: [ImportFolder]
    var analyze: Bool
    var watch: Bool

    // What was found (names and file headers only; audio is not analysed here)
    var totalSize: Int64 = 0
    var totalDuration: Double = 0
    var formats: [String: Int] = [:]
    /// Audio still in the cloud: listed, but not read.
    var onlineOnly = 0
    /// Files whose content is already in the library.
    var duplicates: [URL] = []
    var problems: [ImportProblem] = []
    /// The library folder the folder is already inside (it is then checked again, not added a second time).
    var insideRoot: String?

    // What to do
    var destination: ImportDestination = .inPlace
    var skipDuplicates = true
    /// Put what was imported on the bench, to look at before keeping it.
    var review = false
    /// Given to every imported sound: tags (comma separated), and where it comes from and how it was recorded
    /// (only where the file does not say already).
    var tags = ""
    var source = ""
    var microphone = ""
    var location = ""
    var licence = ""

    var id: String { url.path + (files.map { "|\($0.count)" } ?? "") }
    var totalFiles: Int { folders.reduce(0) { $0 + $1.fileCount } }
    var title: String { files.map { $0.count == 1 ? $0[0].lastPathComponent : String(localized: "\($0.count) files") } ?? url.lastPathComponent }
    /// Loose files cannot be catalogued where they are, unless they already are inside a library folder.
    var canStayInPlace: Bool { files == nil || insideRoot != nil }

    /// Walks the folder or the files (names and file headers only) and groups the audio by first-level subfolder,
    /// each with a type proposal made from the names; counts formats, size and duration, finds files already in the
    /// library (`knownFingerprints`) and files that will probably not be wanted.
    @concurrent
    static func make(url: URL, files: [URL]? = nil, analyze: Bool, watch: Bool, knownFingerprints: Set<String> = [],
                     roots: [String] = []) async -> ImportPlan {
        let root = url.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = LibraryPath.normalized(root.path)
        let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
        var audio: [URL] = []
        if let files {
            audio = files.filter { LibraryScanner.supportedExtensions.contains($0.pathExtension.lowercased()) }
        } else {
            let enumerator = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let item = enumerator?.nextObject() as? URL {
                if Task.isCancelled { break }
                if LibraryScanner.supportedExtensions.contains(item.pathExtension.lowercased()) { audio.append(item) }
            }
        }

        var counts: [String: Int] = [:]
        var names: [String: [String]] = [:]
        for item in audio {
            let itemPath = LibraryPath.normalized(item.path)
            let relative = itemPath.hasPrefix(prefix) ? String(itemPath.dropFirst(prefix.count)) : item.lastPathComponent
            let parts = relative.split(separator: "/").map(String.init)
            let group = parts.count > 1 ? parts[0] : ""
            counts[group, default: 0] += 1
            // A sample of names is enough to judge a folder.
            if names[group, default: []].count < 200 { names[group, default: []].append(relative) }
        }
        var folders: [ImportFolder] = []
        for (group, count) in counts {
            var votes: [SoundKind: Double] = [:]
            for relative in names[group] ?? [] {
                let folder = (relative as NSString).deletingLastPathComponent
                let item = SuggestionEngine.Item(
                    soundID: 0, fileName: (relative as NSString).lastPathComponent, folders: folder, duration: nil)
                if let guess = SuggestionEngine.kind(for: item) { votes[guess.kind, default: 0] += guess.confidence }
            }
            let sampled = Double(max(names[group]?.count ?? 1, 1))
            let best = votes.max { $0.value < $1.value }
            let confidence = best.map { min($0.value / sampled, 0.95) } ?? 0
            folders.append(ImportFolder(
                path: group, fileCount: count, proposal: confidence >= 0.3 ? best?.key : nil, confidence: confidence))
        }
        folders.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }

        var plan = ImportPlan(url: root, files: files, folders: folders, analyze: analyze, watch: watch)
        plan.insideRoot = roots.first { LibraryPath.isInside(root.path, root: $0) || LibraryPath.normalized($0) == rootPath }
        plan.audio = audio
        plan.inspect(audio, knownFingerprints: knownFingerprints)
        return plan
    }

    /// Size, duration and format of each file from its header, its content fingerprint against the library's, and
    /// what looks wrong. Online-only files are counted, never read.
    private mutating func inspect(_ audio: [URL], knownFingerprints: Set<String>) {
        struct Look { var size: Int64 = 0; var duration: Double?; var format = ""; var online = false; var duplicate = false; var problem: String? }
        var looks = [Look](repeating: Look(), count: audio.count)
        let lock = NSLock()
        PowerPolicy.forEach(audio.count, workers: PowerPolicy.workers(requested: true)) { index in
            let url = audio[index]
            var look = Look()
            look.format = url.pathExtension.lowercased()
            look.size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
            if CloudFiles.isOnlineOnly(url.path) {
                look.online = true
            } else if look.size == 0 {
                look.problem = String(localized: "Empty file")
            } else if let file = try? AVAudioFile(forReading: url), file.fileFormat.sampleRate > 0 {
                let seconds = Double(file.length) / file.fileFormat.sampleRate
                look.duration = seconds
                if seconds < 0.05 { look.problem = String(localized: "Almost empty (under 50 ms)") }
                let fingerprint = FileIdentity.fingerprint(of: url)
                look.duplicate = !fingerprint.isEmpty && knownFingerprints.contains(fingerprint)
            } else {
                look.problem = String(localized: "Cannot be read as audio")
            }
            lock.lock(); looks[index] = look; lock.unlock()
        }
        for (index, look) in looks.enumerated() {
            totalSize += look.size
            totalDuration += look.duration ?? 0
            formats[look.format, default: 0] += 1
            if look.online { onlineOnly += 1 }
            if look.duplicate { duplicates.append(audio[index]) }
            if let problem = look.problem { problems.append(ImportProblem(url: audio[index], reason: problem)) }
        }
    }

    /// Where a file of the plan ends up: the same place, or under the destination keeping the imported folder's
    /// name and its subfolders (loose files go straight in).
    func target(of file: URL) -> URL {
        guard let folder = destination.folder else { return file }
        if files != nil { return folder.appendingPathComponent(file.lastPathComponent) }
        let path = LibraryPath.normalized(file.path), base = LibraryPath.normalized(url.path)
        let relative = path.hasPrefix(base + "/") ? String(path.dropFirst(base.count + 1)) : file.lastPathComponent
        return folder.appendingPathComponent(url.lastPathComponent).appendingPathComponent(relative)
    }

    /// The folder that holds the imported sounds once imported.
    var importedFolder: URL {
        guard let folder = destination.folder else { return url }
        return files != nil ? folder : folder.appendingPathComponent(url.lastPathComponent)
    }

    /// Copies or moves the files to where the plan puts them, never over a file already there. A move to another
    /// disk is a copy, then the original goes to the Trash (it can be put back from there).
    func place(_ files: [URL], moving: Bool) -> (placed: [URL], failed: [String]) {
        let manager = FileManager.default
        var placed: [URL] = [], failed: [String] = []
        for file in files {
            var target = target(of: file)
            do {
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                var used = Set<String>()
                target = Exporter.uniqueURL(in: target.deletingLastPathComponent(), name: target.lastPathComponent, used: &used)
                if moving {
                    do {
                        try manager.moveItem(at: file, to: target)
                    } catch {
                        try manager.copyItem(at: file, to: target)
                        try manager.trashItem(at: file, resultingItemURL: nil)
                    }
                } else {
                    try manager.copyItem(at: file, to: target)
                }
                placed.append(target)
            } catch {
                failed.append(file.lastPathComponent)
            }
        }
        return (placed, failed)
    }

    /// `path` relative to `root` ("" when it is the root).
    static func relative(_ path: String, to root: String) -> String {
        let path = LibraryPath.normalized(path), root = LibraryPath.normalized(root)
        guard path != root, path.hasPrefix(root.hasSuffix("/") ? root : root + "/") else { return "" }
        return String(path.dropFirst(root.count + (root.hasSuffix("/") ? 0 : 1)))
    }
}
