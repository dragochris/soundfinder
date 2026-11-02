import AVFoundation
import SwiftUI

/// Freesound in place of the sound list (Online ▸ Freesound in the sidebar): search, listen to previews, download the preview or (signed in) the original file into
/// the download folder. The licence and the author of every sound are always shown; they go into the catalogue
/// (Licence and Source) once the file is in the library.
struct FreesoundView: View {
    @Environment(\.library) private var library
    @AppStorage(Prefs.freesoundEnabled) private var enabled = false
    @State private var query = ""
    @State private var results: [FreesoundSound] = []
    @State private var total = 0
    @State private var page = 1
    @State private var isSearching = false
    @State private var message: String?
    @State private var preview = AVPlayer()
    @State private var playingID: Int?
    @State private var downloading: Set<Int> = []

    var body: some View {
        VStack(spacing: 0) {
            if !enabled {
                ContentUnavailableView {
                    Label("Freesound is off", systemImage: "network.slash")
                } description: {
                    Text("SoundFinder works offline: nothing is sent to Freesound until you turn it on.")
                } actions: {
                    Button("Turn On Freesound") { enabled = true }
                    Button("Freesound Settings…") { library.isShowingFreesoundSettings = true }
                }
            } else {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search Freesound", text: $query)
                        .textFieldStyle(.plain)
                        .onSubmit { search(page: 1) }
                    if isSearching { ProgressView().controlSize(.small) }
                    if total > 0 { Text("\(ListText.count(total)) sounds").font(.caption).foregroundStyle(.secondary) }
                }
                .padding(10)
                Divider()
                if let message {
                    Text(message).font(.callout).foregroundStyle(.orange).padding(8)
                }
                List(results) { sound in
                    row(sound)
                }
                HStack {
                    Text("Downloads go to \(Self.folder.path)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Previous") { search(page: page - 1) }.disabled(page <= 1 || isSearching)
                    Button("Next") { search(page: page + 1) }.disabled(page * 30 >= total || isSearching)
                }
                .padding(8)
            }
        }
        .onDisappear { preview.pause() }
    }

    static var folder: URL {
        UserDefaults.standard.string(forKey: Prefs.freesoundFolder).map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].appendingPathComponent("Freesound")
    }

    private func row(_ sound: FreesoundSound) -> some View {
        HStack(spacing: 10) {
            Button {
                togglePreview(sound)
            } label: {
                Image(systemName: playingID == sound.id ? "stop.fill" : "play.fill").frame(width: 16)
            }
            .buttonStyle(.borderless)
            .disabled(sound.previewURL == nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(sound.name).lineLimit(1)
                HStack(spacing: 6) {
                    Text("by \(sound.username)")
                    Text(sound.tags.prefix(5).joined(separator: ", ")).lineLimit(1)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(sound.duration.map { ListText.duration($0) } ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            VStack(alignment: .trailing, spacing: 1) {
                Text(sound.licenseName).font(.caption.weight(.semibold))
                Text(Freesound.licenseNote(sound.licenseName)).font(.caption2).foregroundStyle(.secondary)
            }
            .frame(width: 150, alignment: .trailing)
            .help(Text(sound.license))
            Link(destination: sound.pageURL) { Image(systemName: "safari") }
                .help(Text("Open the sound's page on Freesound"))
            if downloading.contains(sound.id) {
                ProgressView().controlSize(.small)
            } else {
                Menu("Download") {
                    Button("Original File (\(sound.type?.uppercased() ?? "as uploaded"))") { download(sound, original: true) }
                    Button("High-Quality Preview (MP3)") { download(sound, original: false) }
                }
                .fixedSize()
            }
        }
    }

    private func search(page: Int) {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, page >= 1 else { return }
        isSearching = true
        message = nil
        Task {
            defer { isSearching = false }
            do {
                let found = try await Freesound.search(text, page: page)
                results = found.results
                total = found.count
                self.page = page
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func togglePreview(_ sound: FreesoundSound) {
        if playingID == sound.id {
            preview.pause()
            playingID = nil
            return
        }
        guard let url = sound.previewURL else { return }
        AudioPlayer.shared.stop()
        preview.replaceCurrentItem(with: AVPlayerItem(url: url))
        preview.play()
        playingID = sound.id
    }

    private func download(_ sound: FreesoundSound, original: Bool) {
        downloading.insert(sound.id)
        message = nil
        Task {
            defer { downloading.remove(sound.id) }
            do {
                let file = try await Freesound.download(sound, original: original, into: Self.folder)
                library.noteFreesoundDownload(file, sound: sound)
                library.record("freesound", "Downloaded “\(file.lastPathComponent)” from Freesound (\(sound.licenseName), by \(sound.username))")
                let inLibrary = await library.importFreesoundDownload(file)
                message = inLibrary ? nil : "Saved to \(file.deletingLastPathComponent().path). Import that folder to see it in the library."
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

/// Freesound's settings (in Settings, and from its row in the sidebar): off by default; the API credentials and the
/// sign-in stay in the keychain.
struct FreesoundSettings: View {
    @AppStorage(Prefs.freesoundEnabled) private var enabled = false
    @AppStorage(Prefs.freesoundFolder) private var folderPath = ""
    @State private var isSigningIn = false
    @State private var clientID = Freesound.clientID ?? ""
    @State private var apiKey = Freesound.apiKey ?? ""
    @State private var signedIn = Freesound.tokens != nil
    @State private var status: String?

    var body: some View {
        Form {
            Section {
                Toggle("Use Freesound", isOn: $enabled)
                Text("Off, SoundFinder sends nothing anywhere. On, searches and downloads go to freesound.org. Every sound's licence is shown and kept in the catalogue; check Freesound's terms, costs and limits before any commercial use.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("API credentials") {
                TextField("Client ID", text: $clientID)
                SecureField("Client secret (API key)", text: $apiKey)
                HStack {
                    Button("Save") {
                        Keychain.set(clientID.trimmingCharacters(in: .whitespaces), for: Freesound.clientIDAccount)
                        Keychain.set(apiKey.trimmingCharacters(in: .whitespaces), for: Freesound.apiKeyAccount)
                        status = "Saved in the keychain."
                    }
                    Link("Get credentials on freesound.org", destination: URL(string: "https://freesound.org/apiv2/apply")!)
                }
                Text("When you create them, set the callback address to \(Freesound.callbackURL)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Original files") {
                HStack {
                    Text(signedIn ? "Signed in to Freesound." : "Downloading original files needs your Freesound account.")
                    Spacer()
                    if signedIn {
                        Button("Sign Out") {
                            Freesound.tokens = nil
                            signedIn = false
                        }
                    } else {
                        Button("Sign In…") { isSigningIn = true }
                            .disabled(clientID.isEmpty || apiKey.isEmpty || !enabled)
                    }
                }
            }
            Section("Downloads") {
                HStack {
                    Text(FreesoundView.folder.path).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        panel.canChooseFiles = false
                        panel.canCreateDirectories = true
                        if panel.runModal() == .OK, let url = panel.url { folderPath = url.path }
                    }
                }
                Text("Inside one of your library folders, downloads come into the library by themselves; elsewhere SoundFinder offers to import the folder.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $isSigningIn) {
            FreesoundSignInSheet {
                signedIn = true
                status = String(localized: "Signed in.")
            }
        }
    }
}
