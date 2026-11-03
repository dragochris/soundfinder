import Foundation

/// Finds what macOS wrote the last time SoundFinder crashed, so it can be shown and, if the person wants, sent.
/// Nothing leaves the Mac by itself.
nonisolated enum CrashReports {
    /// Where the reports go, in the Mail message; empty until there is one, and then the person fills it in.
    static let address = ""

    static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports", isDirectory: true)
    }

    /// The newest report of this application made after `date`, nil when there is none.
    static func newest(in folder: URL = folder, after date: Date) -> URL? {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return files
            .filter { $0.lastPathComponent.hasPrefix("SoundFinder") && ["ips", "crash"].contains($0.pathExtension) }
            .compactMap { file -> (URL, Date)? in
                guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      modified > date else { return nil }
                return (file, modified)
            }
            .max { $0.1 < $1.1 }?.0
    }

    /// The report found at this launch that was not shown yet; it is then remembered as seen.
    static func unseen(_ defaults: UserDefaults = .standard, in folder: URL = folder) -> URL? {
        // the first launch only starts counting: older reports are not this version's business
        guard let seen = defaults.object(forKey: Prefs.lastCrashSeen) as? Date else {
            defaults.set(Date(), forKey: Prefs.lastCrashSeen)
            return nil
        }
        guard let report = newest(in: folder, after: seen) else { return nil }
        defaults.set(Date(), forKey: Prefs.lastCrashSeen)
        return report
    }
}
