import Foundation

// Cloud drives: which service a folder belongs to; an ordinary file is never taken for an online-only one.

private func testCloudFolders(_ ctx: Context) async throws {
    let home = NSHomeDirectory()
    equal(CloudFiles.provider(of: home + "/Library/Mobile Documents/com~apple~CloudDocs/Field"), "iCloud Drive", "iCloud Drive")
    equal(CloudFiles.provider(of: home + "/Library/CloudStorage/GoogleDrive-me@example.com/My Drive/SFX"), "Google Drive", "Google Drive")
    equal(CloudFiles.provider(of: home + "/Library/CloudStorage/OneDrive-Personal/Sounds"), "OneDrive", "OneDrive")
    equal(CloudFiles.provider(of: home + "/Library/CloudStorage/Dropbox/Rec"), "Dropbox", "Dropbox")
    equal(CloudFiles.provider(of: home + "/Dropbox/Rec"), "Dropbox", "Dropbox in its old place")
    check(CloudFiles.provider(of: home + "/Music/SFX") == nil && CloudFiles.provider(of: "/Volumes/Disk/SFX") == nil, "other folders are not cloud")

    let dir = try makeTempDirectory("cloud")
    defer { try? FileManager.default.removeItem(at: dir) }
    let file = dir.appendingPathComponent("door.wav")
    try writeSine(file, segments: [(0.2, -12)])
    check(!CloudFiles.isOnlineOnly(file.path), "a file on the Mac is not online only")
    check(!CloudFiles.isOnlineOnly(dir.appendingPathComponent("gone.wav").path), "nor is a file that is not there")
    let scanned = LibraryScanner.scan(root: dir, known: [:]).changed
    check(scanned.count == 1 && !scanned[0].onlineOnly && scanned[0].duration != nil, "a file on the Mac is read in full")
}

let cloudTests: [TestCase] = [
    ("cloud folders", testCloudFolders),
]
