import SwiftUI

@main
struct SoundFinderApp: App {
    private let library = LibraryViewModel.shared
    private let player = AudioPlayer.shared

    init() {
        // The interface follows the Mac's language (English or Italian). Earlier versions forced English by writing
        // AppleLanguages into the app's preferences: that value is removed (it takes effect from the next launch).
        if UserDefaults.standard.stringArray(forKey: "AppleLanguages") == ["en"],
           UserDefaults.standard.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["AppleLanguages"] != nil {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        }
        // Ableton Link is built into the app (not into the tests): offer it as a tempo source.
        DAWSync.shared.makeLinkSource = { LinkClock() }
        if DAWSync.shared.source == .link { DAWSync.shared.reconnect() }
        // in the background SoundFinder keeps only what it uses
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            PowerPolicy.releaseUnusedMemory()
        }
    }

    var body: some Scene {
        WindowGroup("SoundFinder") {
            ContentView()
                .environment(\.library, library)
                .environment(\.player, player)
        }

        .commands {
            RevealCommands()
            CommandGroup(after: .newItem) {
                Divider()
                Button("New Catalogue…") { library.newCatalogue() }
                Button("Open Catalogue…") { library.chooseCatalogue() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Menu("Open Recent Catalogue") {
                    Button("Library (default)") { library.openDefaultCatalogue() }
                    ForEach(library.recentCatalogues, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { library.openCatalogue(url) }
                    }
                }
            }
            CommandGroup(after: .undoRedo) {
                Button(library.undoableSummary.map { String(localized: "Undo “\($0)”") } ?? String(localized: "Undo Library Change")) { library.undoLast() }
                    .keyboardShortcut("z", modifiers: [.command, .option])
                    .disabled(library.undoableSummary == nil)
            }
            CommandGroup(after: .windowArrangement) {
                LogWindowButton()
            }
            CommandGroup(after: .sidebar) {
                Button(MiniPlayer.shared.isOpen ? "Close Mini Player" : "Mini Player") { MiniPlayer.shared.toggle() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
            }
            // Presets can be applied from the keyboard: ⌥⌘1 … ⌥⌘9.
            CommandMenu("Presets") {
                if library.presets.isEmpty {
                    Text("No presets yet")
                }
                ForEach(Array(library.presets.prefix(9).enumerated()), id: \.element.id) { index, preset in
                    Button(preset.name) { library.applyPreset(preset) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .option])
                }
            }
        }

        Window("Loudness", id: "loudness") {
            LoudnessWindow()
                .environment(\.library, library)
        }

        Window("Log", id: "log") {
            LogView()
                .environment(\.library, library)
        }

        Settings {
            SettingsView()
        }
    }
}

/// Window ▸ Log (⌥⌘L).
private struct LogWindowButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Log") { openWindow(id: "log") }
            .keyboardShortcut("l", modifiers: [.command, .option])
    }
}

/// File ▸ Show in Finder (⌘R): reveals the selected sounds' files.
private struct RevealCommands: Commands {
    @FocusedValue(\.revealSelection) private var reveal

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Show in Finder") { reveal?() }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(reveal == nil)
        }
    }
}
