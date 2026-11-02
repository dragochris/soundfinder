import Foundation

/// Folders kept in sync by iCloud Drive, Google Drive, OneDrive, Dropbox or Box. Their files can be "online only"
/// (dataless): the name, size and date are on the Mac, the audio is not. Reading such a file makes macOS download
/// it, so SoundFinder lists and searches them from what is on the Mac and leaves their audio alone until it is there.
nonisolated enum CloudFiles {
    /// The service a folder belongs to, from where macOS puts it; nil for an ordinary folder.
    static func provider(of path: String) -> String? {
        let home = NSHomeDirectory()
        if path.hasPrefix(home + "/Library/Mobile Documents/") { return "iCloud Drive" }
        let storage = home + "/Library/CloudStorage/"
        if path.hasPrefix(storage) {
            let folder = path.dropFirst(storage.count).split(separator: "/").first.map(String.init) ?? ""
            for (prefix, name) in [("GoogleDrive", "Google Drive"), ("OneDrive", "OneDrive"), ("Dropbox", "Dropbox"), ("Box", "Box"), ("iCloud", "iCloud Drive")]
            where folder.hasPrefix(prefix) {
                return name
            }
            return folder.split(separator: "-").first.map(String.init) ?? "Cloud"
        }
        if path == home + "/Dropbox" || path.hasPrefix(home + "/Dropbox/") { return "Dropbox" }
        return nil
    }

    /// The file is on the Mac by name only: its content is in the cloud (reading it would download it).
    static func isOnlineOnly(_ path: String) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        return info.st_flags & dataless != 0
    }

    /// SF_DATALESS from <sys/stat.h>.
    private static let dataless: UInt32 = 0x4000_0000
}
