import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Settings window (⌘,): general behaviour, automations (for the whole app and folder by folder), performance, history.
struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings()
                .tabItem { Label("General", systemImage: "gearshape") }
            AutomationSettings()
                .tabItem { Label("Automation", systemImage: "wand.and.stars") }
            PerformanceSettings()
                .tabItem { Label("Performance", systemImage: "gauge.with.dots.needle.67percent") }
            SharingSettings()
                .tabItem { Label("Sharing", systemImage: "person.2.wave.2") }
            ShortcutSettings()
                .tabItem { Label("Shortcuts", systemImage: "keyboard") }
            HistorySettings()
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
            FreesoundSettings()
                .tabItem { Label("Freesound", systemImage: "network") }
        }
        .frame(width: 620)
    }
}

/// CLAP: its models are downloaded only when asked (about 158 MB), then it listens to every sound where audio analysis
/// is on, and finds sounds from a description (the sparkles button) and in Find Similar.
private struct ClapSettings: View {
    @Environment(\.library) private var library
    @AppStorage(Prefs.clapEnabled) private var enabled = false
    @State private var installed = Clap.isInstalled()
    @State private var heard = 0

    var body: some View {
        Group {
            if let progress = library.clapDownloadProgress {
                HStack {
                    ProgressView(value: progress) {
                        Text("Downloading CLAP… \(Int(progress * 100)) %")
                    }
                    Button("Cancel") { library.cancelClapDownload() }
                }
            } else if installed {
                Toggle("Listen with CLAP", isOn: $enabled)
                LabeledContent("Sounds heard", value: ListText.count(heard))
                HStack {
                    Spacer()
                    Button("Remove the Model") {
                        library.removeClap()
                        installed = false
                    }
                }
            } else {
                HStack {
                    Text("Not downloaded.")
                    Spacer()
                    Button("Download and Turn On (\(ByteCountFormatter.string(fromByteCount: Clap.totalSize, countStyle: .file)))") {
                        library.downloadClap()
                    }
                }
            }
            Text("CLAP hears each sound once, where audio analysis is on, and then finds sounds from a description (sparkles button, in English or through Apple Intelligence) and in Find Similar. The model comes from Hugging Face only when you ask; after that everything runs on this Mac. LAION CLAP (Apache 2.0), Core ML conversion by FinDIT-Studio (CC BY 4.0).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { heard = library.clapHeardCount() }
        .onChange(of: library.clapDownloadProgress == nil) {
            installed = Clap.isInstalled()
            heard = library.clapHeardCount()
        }
        .onChange(of: enabled) {
            if enabled { Task { await library.analyzePending() } }
        }
    }
}

/// Genre, year, album and cover for Club tracks that lack them, from Apple and (with the user's token) Discogs.
/// Off at first, since it sends names to those services.
private struct TrackInfoSettings: View {
    @Environment(\.library) private var library
    @AppStorage(Prefs.trackInfoEnabled) private var enabled = false
    @State private var token = Keychain.string(TrackInfo.discogsTokenAccount) ?? ""
    /// The token shown is the one in the keychain.
    @State private var saved = true
    @State private var lookedUp = 0

    var body: some View {
        Group {
            Toggle("Look up missing genre, year, album and cover", isOn: $enabled)
            HStack {
                SecureField("Discogs token", text: $token, prompt: Text("Optional"))
                Button("Save") {
                    Keychain.set(token.trimmingCharacters(in: .whitespaces), for: TrackInfo.discogsTokenAccount)
                    saved = true
                }
                .disabled(saved)
                Link("Get a Token", destination: URL(string: "https://www.discogs.com/settings/developers")!)
            }
            .onChange(of: token) { saved = false }
            HStack {
                Text(lookedUp == 1 ? "1 track looked up" : "\(ListText.count(lookedUp)) tracks looked up")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Look Again for Every Track") {
                    library.forgetTrackLookups()
                    lookedUp = library.trackLookupCount()
                }
                .disabled(!enabled || lookedUp == 0)
                .help(Text("Asks again about every track, for example after adding a Discogs token. Proposals you already decided are not made again."))
            }
            Text("For Club tracks with an artist, one question per album: Apple's iTunes Search (free, no account) and, with your personal token, Discogs. Only the artist and the album or track name are sent. When both answer, the genre is Discogs' style (Deep House rather than Dance) and the year the original release's. What is found waits in Review; the audio files are never changed.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .onAppear { lookedUp = library.trackLookupCount() }
        .onChange(of: enabled) {
            if enabled { library.lookUpTrackInfo() }
        }
    }
}

/// How much of the Mac the heavy work may use, chosen by hand or following the Mac's state.
private struct PerformanceSettings: View {
    @AppStorage(Prefs.powerMode) private var mode = PowerMode.automatic.rawValue

    var body: some View {
        Form {
            Picker("Power", selection: $mode) {
                ForEach(PowerMode.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.radioGroup)
            Text(PowerMode(rawValue: mode)?.detail ?? "").font(.caption).foregroundStyle(.secondary)
            // the battery is not announced: look again now and then
            TimelineView(.periodic(from: .now, by: 5)) { _ in
                let current = PowerPolicy.current
                LabeledContent("Now") {
                    Text(mode == PowerMode.automatic.rawValue ? "\(current.title) (\(PowerPolicy.reason))" : current.title)
                }
                LabeledContent("Files at a time") {
                    Text("\(PowerPolicy.workers(mode: current)) by itself, \(PowerPolicy.workers(requested: true, mode: current)) when you ask")
                }
            }
            Text("Applies to analysis, listening for music, music analysis and folder checks. Playback, the list and search are never held back. This Mac has \(PowerPolicy.performanceCores) performance and \(PowerPolicy.efficiencyCores) efficiency cores.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    @AppStorage(Prefs.useThesaurus) private var useThesaurus = true
    @AppStorage(Prefs.autoPlay) private var autoPlay = false
    @AppStorage(Prefs.playerAutoHide) private var autoHidePlayer = false
    @AppStorage(Prefs.listTextSize) private var textSize = 13.0
    @AppStorage(Prefs.listLargeIcons) private var largeIcons = false
    @AppStorage(Prefs.sidebarIconSize) private var sidebarIconSize = 2
    @Environment(\.player) private var player
    @State private var previewSize: Int64?

    var body: some View {
        Form {
            Section("List and sidebar") {
                Picker("Text size", selection: $textSize) {
                    ForEach(ListAppearance.textSizes, id: \.self) { Text("\(Int($0))").tag(Double($0)) }
                }
                Picker("Icon size", selection: $largeIcons) {
                    Text("Small").tag(false)
                    Text("Large").tag(true)
                }
                .pickerStyle(.radioGroup)
                .horizontalRadioGroupLayout()
                Picker("Sidebar icon size", selection: $sidebarIconSize) {
                    Text("Small").tag(1)
                    Text("Medium").tag(2)
                    Text("Large").tag(3)
                }
                Text("As Finder's View Options: the rows of the list grow with the text and icons.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Search") {
                Toggle("Use thesaurus", isOn: $useThesaurus)
                Text("Also finds sounds named with similar words.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Playback") {
                Toggle("Auto Play on selection", isOn: $autoPlay)
                Toggle("Hide the player automatically", isOn: $autoHidePlayer)
                    .help(Text("Like the Dock: the player closes 30 seconds after you last used it, and comes back when you select or play a sound. Also on the status bar."))
                Toggle("Loop", isOn: Binding(get: { player.isLooping }, set: { player.isLooping = $0 }))
                LabeledContent("Match Loudness level") {
                    HStack {
                        ResettableSlider(value: Binding(get: { player.loudnessTarget }, set: { player.loudnessTarget = $0.rounded() }),
                                         in: -36...(-9), step: 1, reset: -20)
                            .frame(width: 180)
                        Text("\(Int(player.loudnessTarget)) LUFS").monospacedDigit().frame(width: 70, alignment: .trailing)
                    }
                }
                Text("With Match on, every sound plays at this loudness, its true peaks kept under −1 dBTP. Rendered exports use it too.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Waveform previews") {
                HStack {
                    Text(previewSize.map { String(localized: "\(ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)) on disk") } ?? String(localized: "Measuring…"))
                    Spacer()
                    Button("Delete Previews") {
                        PreviewCache.clear()
                        previewSize = 0
                    }
                }
                Text("Small overviews kept while analysing and playing, so waveforms appear at once. They are rebuilt when needed.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Privacy") {
                Text("Everything happens on this Mac: no audio, name or tag leaves it, except what you switch on yourself: Freesound, and the artists and album or track names sent to look up track info (Settings ▸ Automation).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .task { previewSize = await Task.detached(priority: .utility) { PreviewCache.size() }.value }
    }
}

/// Every automation is optional: a switch for the whole app, and each scanned folder can follow it,
/// or turn the automation on or off just for itself.
private struct AutomationSettings: View {
    @Environment(\.library) private var library
    @State private var roots: [LibraryRoot] = []
    @State private var revision = 0
    @State private var ucsCount = UCSCategories.entries.count

    var body: some View {
        Form {
            Section("Level") {
                Picker("For the whole app", selection: Binding(
                    get: { _ = revision; return Prefs.currentLevel },
                    set: { level in
                        guard let level else { return }
                        Prefs.apply(level)
                        revision += 1
                        Task { await library.analyzePending() }
                    })) {
                    ForEach(AutomationLevel.allCases) { Text($0.title).tag(AutomationLevel?.some($0)) }
                    if Prefs.currentLevel == nil { Text("Your own mix").tag(AutomationLevel?.none) }
                }
                Text((Prefs.currentLevel ?? .basic).detail + " Nothing is applied without you: proposals wait in Review.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("For the whole app, one by one") {
                ForEach(Automation.allCases) { automation in
                    Toggle(automation.title, isOn: Binding(
                        get: { _ = revision; return Prefs.isEnabled(automation) },
                        set: {
                            UserDefaults.standard.set($0, forKey: Prefs.key(for: automation))
                            revision += 1
                        }))
                }
                Text("Proposals wait in Review until you accept or reject them.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Folder by folder") {
                if roots.isEmpty {
                    Text("No folders yet.").foregroundStyle(.secondary)
                }
                ForEach(roots) { root in
                    DisclosureGroup {
                        Picker("Level", selection: levelBinding(root)) {
                            Text("As the app").tag(AutomationLevel?.none)
                            ForEach(AutomationLevel.allCases) { Text($0.title).tag(AutomationLevel?.some($0)) }
                        }
                        ForEach(Automation.allCases) { automation in
                            Picker(automation.title, selection: binding(root, automation)) {
                                Text("As above (\(Prefs.isEnabled(automation) ? "on" : "off"))").tag(Int?.none)
                                Text("On").tag(Int?.some(1))
                                Text("Off").tag(Int?.some(0))
                            }
                        }
                    } label: {
                        Label(root.name, systemImage: "folder")
                            .help(Text(root.path))
                    }
                }
            }
            Section("Search by sound (CLAP)") {
                ClapSettings()
            }
            Section("Track info from the internet") {
                TrackInfoSettings()
            }
            Section("UCS categories") {
                HStack {
                    Text(ucsCount == 0 ? "No UCS list imported." : "\(ucsCount) UCS categories.")
                    Spacer()
                    Button("Import UCS List…", action: importUCS)
                }
                Text("Import the official UCS spreadsheet saved as CSV. With it, file names that start with a CatID get a category proposal.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { roots = library.libraryRoots() }
    }

    private func binding(_ root: LibraryRoot, _ automation: Automation) -> Binding<Int?> {
        Binding(
            get: {
                _ = revision
                return roots.first { $0.id == root.id }?.settings.overrides[automation].map { $0 ? 1 : 0 }
            },
            set: { value in
                guard let index = roots.firstIndex(where: { $0.id == root.id }) else { return }
                roots[index].settings.overrides[automation] = value.map { $0 == 1 }
                library.setFolderSettings(roots[index].settings, for: roots[index])
                revision += 1
            })
    }

    /// A folder's level: the overrides a level sets, or none ("As the app").
    private func levelBinding(_ root: LibraryRoot) -> Binding<AutomationLevel?> {
        Binding(
            get: {
                _ = revision
                guard let settings = roots.first(where: { $0.id == root.id })?.settings, !settings.overrides.isEmpty else { return nil }
                return AutomationLevel.matching { settings.overrides[$0] ?? Prefs.isEnabled($0) }
            },
            set: { level in
                guard let index = roots.firstIndex(where: { $0.id == root.id }) else { return }
                for automation in Automation.allCases where AutomationLevel.basic.setting(for: automation) != nil
                    || AutomationLevel.finderOnly.setting(for: automation) != nil {
                    roots[index].settings.overrides[automation] = level?.setting(for: automation)
                }
                library.setFolderSettings(roots[index].settings, for: roots[index])
                revision += 1
                Task { await library.analyzePending() }
            })
    }

    private func importUCS() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        guard !UCSCategories.parse(text).isEmpty else {
            library.errorMessage = "No CatID column was found in “\(url.lastPathComponent)”."
            return
        }
        try? FileManager.default.createDirectory(at: UCSCategories.fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? text.write(to: UCSCategories.fileURL, atomically: true, encoding: .utf8)
        UCSCategories.reload()
        ucsCount = UCSCategories.entries.count
    }
}

private struct HistorySettings: View {
    @AppStorage(Prefs.keepHistory) private var keepHistory = true
    @Environment(\.library) private var library
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Form {
            Section("Operations log") {
                Toggle("Keep a log of what SoundFinder does", isOn: $keepHistory)
                Text("Scans, tags, types, suggestions and errors, with Undo where possible. Turned off, nothing is recorded and changes cannot be undone from the log.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                HStack {
                    Button("Open Log") { openWindow(id: "log") }
                    Button("Clear Log", role: .destructive) { library.clearLog() }
                }
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
    }
}
