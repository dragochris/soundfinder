import AVFoundation
import SwiftUI

/// A sound's stems (vocals, drums, bass, other), separated by Demucs into SoundFinder's cache: listen to each,
/// show them in Finder or export them. The sound itself is not changed.
struct StemsSheet: View {
    let sound: Sound
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var stems: [URL]?
    @State private var demucs = Stems.findDemucs()
    @State private var progress: Double?
    @State private var task: Task<Void, Never>?
    @State private var message: String?
    @State private var player: AVAudioPlayer?
    @State private var playing: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Stems · \(sound.displayName)").font(.headline).lineLimit(1)
            if let stems {
                ForEach(stems, id: \.self) { stem in
                    HStack {
                        Button {
                            toggle(stem)
                        } label: {
                            Image(systemName: playing == stem ? "stop.fill" : "play.fill").frame(width: 16)
                        }
                        .buttonStyle(.borderless)
                        Text(stem.deletingPathExtension().lastPathComponent.capitalized)
                        Spacer()
                    }
                }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(stems) }
                    Button("Export…") { export(stems) }
                    Spacer()
                    Button("Separate Again") { separate() }
                        .disabled(demucs == nil)
                }
            } else if let demucs {
                Text("Demucs separates vocals, drums, bass and the rest. It runs on this Mac and takes a while (minutes for a song).")
                    .font(.callout).foregroundStyle(.secondary)
                Text("Using \(demucs.path)").font(.caption).foregroundStyle(.secondary)
                if let progress {
                    ProgressView(value: progress) { Text("Separating…") }
                }
            } else {
                Text("Stems need Demucs, installed on its own (open source, it runs on this Mac):")
                    .font(.callout)
                Text("pipx install demucs").font(.body.monospaced()).textSelection(.enabled)
                Text("or: python3 -m pip install --user demucs. Then come back here; if SoundFinder does not find it, choose the demucs command.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Choose the demucs Command…") { chooseDemucs() }
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Spacer()
                if progress != nil {
                    Button("Stop") {
                        task?.cancel()
                        progress = nil
                    }
                }
                Button("Close") {
                    player?.stop()
                    task?.cancel()
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                if stems == nil, demucs != nil, progress == nil {
                    Button("Separate") { separate() }
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding()
        .frame(width: 520)
        .onAppear { stems = Stems.existing(for: sound) }
    }

    private func separate() {
        guard let demucs else { return }
        stems = nil
        progress = 0
        message = nil
        let source = sound.url, folder = Stems.folder(for: sound), name = sound.fileName
        task = Task {
            do {
                let made = try await Stems.separate(source, into: folder, demucs: demucs) { value in
                    Task { @MainActor in if progress != nil { progress = value } }
                }
                stems = made
                library.record("stems", "Separated the stems of “\(name)”")
            } catch is CancellationError {
                message = "Stopped."
            } catch {
                message = error.localizedDescription
            }
            progress = nil
        }
    }

    private func toggle(_ stem: URL) {
        if playing == stem {
            player?.stop()
            playing = nil
            return
        }
        AudioPlayer.shared.stop()
        player = try? AVAudioPlayer(contentsOf: stem)
        player?.play()
        playing = player == nil ? nil : stem
    }

    private func chooseDemucs() {
        let panel = NSOpenPanel()
        panel.title = "Choose the demucs Command"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url, FileManager.default.isExecutableFile(atPath: url.path) else { return }
        UserDefaults.standard.set(url.path, forKey: Prefs.demucsPath)
        demucs = url
    }

    private func export(_ stems: [URL]) {
        let panel = NSOpenPanel()
        panel.title = "Export Stems"
        panel.prompt = "Export Here"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        var used = Set<String>()
        let folder = Exporter.uniqueURL(in: parent, name: sound.listName + " (stems)", used: &used)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for stem in stems {
                try FileManager.default.copyItem(at: stem, to: folder.appendingPathComponent(sound.listName + " - " + stem.lastPathComponent))
            }
            library.record("export", "Exported the stems of “\(sound.fileName)” to “\(folder.lastPathComponent)”")
            NSWorkspace.shared.activateFileViewerSelecting([folder])
        } catch {
            message = error.localizedDescription
        }
    }
}
