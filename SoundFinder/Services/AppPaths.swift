import Foundation

/// Where SoundFinder keeps its files, and the one-time carry-over from the names the app had
/// before it was called SoundFinder (the library folder was "SFXLibrary", the bundle "Untitled Project").
enum AppPaths {
    nonisolated static let folderName = "SoundFinder"
    private nonisolated static let legacyFolderName = "SFXLibrary"
    private static let legacyDefaultsDomain = "devplaceholder.VQXMX0ST.Untitled-Project"

    /// `~/Library/Application Support/SoundFinder/library.sqlite`. An existing library in the old
    /// `SFXLibrary` folder is moved over (database and its -wal/-shm files together) the first time;
    /// if that move fails the old location keeps being used, so nothing is ever left behind.
    /// The catalogue to open: the one the user opened last (if it is still there), else the default one.
    static func catalogueURL() throws -> URL {
        if let override = ProcessInfo.processInfo.environment["SOUNDFINDER_DATA_DIR"], !override.isEmpty {
            return try databaseURL()
        }
        if let path = UserDefaults.standard.string(forKey: Prefs.currentCatalogue),
           FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return try databaseURL()
    }

    /// Remembers `url` as the open catalogue and puts it first in the recent list.
    static func rememberCatalogue(_ url: URL) {
        let defaults = UserDefaults.standard
        let isDefault = (try? databaseURL())?.standardizedFileURL == url.standardizedFileURL
        if isDefault {
            defaults.removeObject(forKey: Prefs.currentCatalogue)
        } else {
            defaults.set(url.path, forKey: Prefs.currentCatalogue)
        }
        var recent = defaults.stringArray(forKey: Prefs.recentCatalogues) ?? []
        recent.removeAll { $0 == url.path }
        recent.insert(url.path, at: 0)
        defaults.set(Array(recent.prefix(8)), forKey: Prefs.recentCatalogues)
    }

    static var recentCatalogues: [URL] {
        (UserDefaults.standard.stringArray(forKey: Prefs.recentCatalogues) ?? [])
            .filter { FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// The default catalogue (the one that lives in Application Support).
    nonisolated static func databaseURL() throws -> URL {
        // Development and tests: SOUNDFINDER_DATA_DIR points the app at a throw-away library.
        if let override = ProcessInfo.processInfo.environment["SOUNDFINDER_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true).appendingPathComponent("library.sqlite")
        }
        let manager = FileManager.default
        let support = try manager.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent(folderName, isDirectory: true)
        let legacy = support.appendingPathComponent(legacyFolderName, isDirectory: true)
        if !manager.fileExists(atPath: folder.path), manager.fileExists(atPath: legacy.path) {
            do {
                try manager.moveItem(at: legacy, to: folder)
            } catch {
                return legacy.appendingPathComponent("library.sqlite")
            }
        }
        return folder.appendingPathComponent("library.sqlite")
    }

    /// Copies the user's preferences from the old bundle identifier once, without overwriting
    /// anything already set under the new one.
    static func migrateLegacyDefaults() {
        let defaults = UserDefaults.standard
        let flag = "didMigrateLegacyDefaults"
        guard !defaults.bool(forKey: flag) else { return }
        defaults.set(true, forKey: flag)
        guard let old = defaults.persistentDomain(forName: legacyDefaultsDomain) else { return }
        for key in Prefs.migratedKeys where defaults.object(forKey: key) == nil {
            if let value = old[key] { defaults.set(value, forKey: key) }
        }
    }
}
