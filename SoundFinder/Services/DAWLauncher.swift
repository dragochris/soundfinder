import AppKit
import Foundation

/// An audio application the user can send files to.
struct DAWApp: Identifiable, Hashable {
    let name: String
    let url: URL
    var id: String { url.path }
}

/// Finds installed audio/video editors and opens files in them.
///
/// "Sending" means asking macOS to open the file with that application (like Finder's Open With).
/// What the application does with it is up to the application: most DAWs import the audio into
/// a new project or onto a track. There is no integration with a running project.
enum DAWLauncher {
    /// Matched against app names, case-insensitively.
    private static let knownNames = [
        "reaper", "logic pro", "ableton live", "pro tools", "cubase", "nuendo", "audition",
        "davinci resolve", "garageband", "studio one", "bitwig", "audacity", "ardour", "fl studio",
        "reason", "wavelab", "final cut", "premiere", "ocenaudio", "izotope rx", "sound forge",
        "adobe audition", "hindenburg", "tracktion", "waveform", "samplitude",
    ]

    /// Applications found in /Applications and ~/Applications (one folder level deep).
    static func installed() -> [DAWApp] {
        let fileManager = FileManager.default
        let roots = [URL(fileURLWithPath: "/Applications"), fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        var found: [DAWApp] = []
        for root in roots {
            guard let items = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for item in items {
                if item.pathExtension == "app" {
                    found.append(contentsOf: matches(item))
                } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                          let inner = try? fileManager.contentsOfDirectory(at: item, includingPropertiesForKeys: nil) {
                    // Folders such as "DaVinci Resolve" or "Adobe Audition 2024" hold the app.
                    for app in inner where app.pathExtension == "app" { found.append(contentsOf: matches(app)) }
                }
            }
        }
        var seen = Set<String>()
        return found
            .filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func matches(_ app: URL) -> [DAWApp] {
        let name = app.deletingPathExtension().lastPathComponent
        let lower = name.lowercased()
        guard knownNames.contains(where: { lower.contains($0) }) else { return [] }
        return [DAWApp(name: name, url: app)]
    }

    /// Opens the files with the application. Returns an error message on failure.
    @MainActor
    static func open(_ files: [URL], with app: DAWApp) async -> String? {
        do {
            _ = try await NSWorkspace.shared.open(
                files, withApplicationAt: app.url, configuration: NSWorkspace.OpenConfiguration())
            return nil
        } catch {
            return "Could not open the file with \(app.name): \(error.localizedDescription)"
        }
    }
}
