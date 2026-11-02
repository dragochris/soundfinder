import AVFoundation
import SwiftUI

/// A friend's shared library, under Online: search it, filter by their lists, tags, categories and types, listen,
/// and download where they allow it (into a folder of its own, catalogued with them as the source). Nothing on
/// their Mac can be changed from here.
struct RemoteLibraryView: View {
    let online: OnlineLibrary
    let code: ShareCode
    @Environment(\.library) private var library
    @State private var info: ShareInfo?
    @State private var query = ""
    @State private var listID: Int64?
    @State private var tagID: Int64?
    @State private var categoryID: Int64?
    @State private var kind: String?
    @State private var sounds: [RemoteSound] = []
    @State private var hasMore = false
    @State private var isLoading = false
    @State private var message: String?
    @State private var selection: RemoteSound.ID?
    @State private var preview = AVPlayer()
    @State private var playingID: Int64?
    @State private var busy: Set<Int64> = []

    private struct SearchKey: Hashable { var query: String; var list: Int64?; var tag: Int64?; var category: Int64?; var kind: String? }

    /// Sounds fetched to listen to: kept a day, then cleared.
    static var cache: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("SoundFinder/Shared", isDirectory: true)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search \(online.name)", text: $query).textFieldStyle(.plain)
                if isLoading { ProgressView().controlSize(.small) }
                filterMenu("List", items: info?.lists ?? [], selection: $listID)
                filterMenu("Tag", items: info?.tags ?? [], selection: $tagID)
                filterMenu("Category", items: info?.categories ?? [], selection: $categoryID)
                Picker("Type", selection: $kind) {
                    Text("All Types").tag(String?.none)
                    ForEach(SoundKind.allCases) { Text($0.title).tag(Optional($0.rawValue)) }
                }
                .fixedSize()
            }
            .padding(10)
            Divider()
            if let message {
                Text(message).font(.callout).foregroundStyle(.orange).padding(8).frame(maxWidth: .infinity, alignment: .leading)
            }
            Table(sounds, selection: $selection) {
                TableColumn("") { sound in
                    Button { togglePreview(sound) } label: {
                        Image(systemName: busy.contains(sound.id) ? "hourglass" : playingID == sound.id ? "stop.fill" : "play.fill")
                    }
                    .buttonStyle(.borderless)
                }
                .width(24)
                TableColumn("Name") { sound in Text(sound.name).lineLimit(1).help(Text(verbatim: sound.fileName)) }
                    .width(min: 160, ideal: 260)
                TableColumn("Library") { sound in Text(sound.library).foregroundStyle(.secondary).lineLimit(1) }
                    .width(min: 70, ideal: 110)
                TableColumn("Duration") { sound in Text(sound.duration.map { ListText.duration($0) } ?? "").monospacedDigit() }
                    .width(64)
                TableColumn("Format") { sound in Text("\(sound.format.uppercased()) \(sound.sampleFormat)").monospacedDigit().lineLimit(1) }
                    .width(min: 80, ideal: 110)
                TableColumn("Channels") { sound in Text(sound.channels) }
                    .width(64)
                TableColumn("BPM · Key") { sound in Text(sound.tempoAndKey).monospacedDigit().lineLimit(1) }
                    .width(min: 60, ideal: 110)
                TableColumn("Tags") { sound in Text((sound.categories + sound.tags).joined(separator: ", ")).foregroundStyle(.secondary).lineLimit(1) }
                    .width(min: 80, ideal: 200)
                TableColumn("") { sound in
                    if sound.downloadable {
                        Button { download(sound) } label: { Image(systemName: "arrow.down.circle") }
                            .buttonStyle(.borderless)
                            .disabled(busy.contains(sound.id))
                            .help(Text("Download into your library"))
                    }
                }
                .width(24)
            }
            HStack {
                Text(info.map { String(localized: "\($0.name) · \(sounds.count) sounds shown") } ?? "").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("Downloads go to \(OnlineLibraries.folder(for: online).path)").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                Button("Load More") { Task { await load(more: true) } }
                    .disabled(!hasMore || isLoading)
            }
            .padding(8)
        }
        .task { await connect() }
        .task(id: SearchKey(query: query, list: listID, tag: tagID, category: categoryID, kind: kind)) {
            try? await Task.sleep(for: .milliseconds(250))   // a pause in typing
            guard !Task.isCancelled, info != nil else { return }
            await load(more: false)
        }
        .onDisappear { preview.pause() }
    }

    private func filterMenu(_ title: LocalizedStringKey, items: [ShareInfo.Item], selection: Binding<Int64?>) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag(Int64?.none)
            ForEach(items, id: \.id) { Text($0.name).tag(Optional($0.id)) }
        }
        .fixedSize()
        .disabled(items.isEmpty)
    }

    private func connect() async {
        clearOldCache()
        isLoading = true
        defer { isLoading = false }
        do {
            info = try await ShareClient.info(code)
            message = nil
            await load(more: false)
        } catch {
            message = error.localizedDescription
        }
    }

    private func load(more: Bool) async {
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await ShareClient.search(
                code, text: query, tagID: tagID, categoryID: categoryID, listID: listID, kind: kind, offset: more ? sounds.count : 0)
            sounds = more ? sounds + page.sounds : page.sounds
            hasMore = page.hasMore
            message = nil
        } catch is CancellationError {
        } catch {
            message = error.localizedDescription
        }
    }

    private func togglePreview(_ sound: RemoteSound) {
        if playingID == sound.id {
            preview.pause()
            playingID = nil
            return
        }
        busy.insert(sound.id)
        Task {
            defer { busy.remove(sound.id) }
            do {
                let folder = Self.cache.appendingPathComponent(code.token.prefix(12) + "-\(sound.id)", isDirectory: true)
                let existing = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?.first { $0.pathExtension != "part" }
                var file: URL
                if let existing { file = existing } else { file = try await ShareClient.audio(code, soundID: sound.id, download: false, into: folder) }
                AudioPlayer.shared.stop()
                preview.replaceCurrentItem(with: AVPlayerItem(url: file))
                preview.play()
                playingID = sound.id
            } catch {
                message = error.localizedDescription
            }
        }
    }

    private func download(_ sound: RemoteSound) {
        busy.insert(sound.id)
        Task {
            defer { busy.remove(sound.id) }
            do {
                let file = try await ShareClient.audio(code, soundID: sound.id, download: true, into: OnlineLibraries.folder(for: online))
                await library.importOnlineDownload(file, from: online)
                message = nil
            } catch {
                message = error.localizedDescription
            }
        }
    }

    /// What was fetched only to listen to goes after a day.
    private func clearOldCache() {
        let limit = Date().addingTimeInterval(-86_400)
        let folders = (try? FileManager.default.contentsOfDirectory(at: Self.cache, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for folder in folders where ((try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) < limit {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// Pasting a friend's invitation code to add their shared library under Online.
struct ConnectSharedLibrarySheet: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Connect to a Shared Library").font(.headline)
            Text("Paste the invitation code your friend sent you. Their Mac must be on with SoundFinder open, and you both on Tailscale (or the same network).")
                .font(.caption).foregroundStyle(.secondary)
            TextEditor(text: $text)
                .font(.caption.monospaced())
                .frame(height: 80)
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.3)))
            if let problem { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Connect") {
                    if library.connectSharedLibrary(code: text) {
                        dismiss()
                    } else {
                        problem = String(localized: "This is not an invitation code of SoundFinder.")
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding()
        .frame(width: 460)
    }
}
