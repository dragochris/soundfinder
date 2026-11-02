import CoreServices
import Foundation

/// Watches folders with FSEvents and reports which of them changed, at most every few seconds.
/// Used for the folders whose "Watch the folder for new files" automation is on.
final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private var watched: [String] = []
    private let onChange: ([String]) -> Void

    /// - Parameter onChange: called on the main queue with the watched folders that had changes.
    init(onChange: @escaping ([String]) -> Void) {
        self.onChange = onChange
    }

    deinit { stop() }

    /// Starts watching exactly these folders (an empty list stops watching).
    func watch(_ folders: [String]) {
        let normalized = folders.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }.sorted()
        guard normalized != watched else { return }
        stop()
        watched = normalized
        guard !normalized.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let changed = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            watcher.report(Array(changed.prefix(count)))
        }
        stream = FSEventStreamCreate(
            nil, callback, &context, normalized as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 3.0,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents))
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    private func report(_ paths: [String]) {
        let roots = watched.filter { root in paths.contains { $0 == root || $0.hasPrefix(root + "/") } }
        guard !roots.isEmpty else { return }
        DispatchQueue.main.async { self.onChange(roots) }
    }
}
