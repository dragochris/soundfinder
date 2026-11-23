import AppKit
import SwiftUI

/// Results as a list: sortable columns that can be hidden or reordered from the header menu. The table is
/// AppKit (`SoundList`); this view hands it what to show and which sounds are the current ones.
struct SoundTableView: View {
    @Binding var selectedIDs: Set<Int64>
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @AppStorage(Prefs.listTextSize) private var textSize = 13.0
    @AppStorage(Prefs.listLargeIcons) private var largeIcons = false

    /// Blue rows: the sound playing, and the one shown in the player (the only selected one).
    private var currentIDs: Set<Int64> {
        var ids: Set<Int64> = selectedIDs.count == 1 ? selectedIDs : []
        if player.isPlaying, let playing = player.currentID { ids.insert(playing) }
        return ids
    }

    var body: some View {
        SoundList(
            selectedIDs: $selectedIDs, library: library, player: player,
            revision: library.listRevision, patchRevision: library.patchRevision,
            currentIDs: currentIDs, showsMatch: !library.similarityScores.isEmpty,
            appearance: ListAppearance(textSize: textSize, largeIcons: largeIcons),
            layout: library.columnLayout)
    }
}

/// Play/pause and star, first column of every row.
struct SoundControls: View {
    let sound: Sound
    @Environment(\.library) private var library
    @Environment(\.player) private var player

    var body: some View {
        HStack(spacing: 8) {
            Button {
                player.toggle(sound)
            } label: {
                Image(systemName: player.isPlaying(sound) ? "pause.fill" : "play.fill")
                    .frame(width: 16)
            }
            .help(player.isPlaying(sound) ? Text("Pause") : Text("Play"))
            .disabled(sound.missing)

            Button {
                library.toggleStar(sound)
            } label: {
                Image(systemName: sound.starred ? "star.fill" : "star")
                    .foregroundStyle(sound.starred ? Color.yellow : Color.secondary)
            }
            .help(sound.starred ? Text("Remove Star") : Text("Star"))
        }
        .buttonStyle(.borderless)
    }
}

/// Tags/categories editor and "Show in Finder", last column of every row.
struct SoundActions: View {
    let sound: Sound
    @Environment(\.library) private var library
    @State private var isEditing = false

    var body: some View {
        HStack(spacing: 8) {
            Button {
                isEditing = true
            } label: {
                Image(systemName: "tag")
            }
            .help(Text("Edit tags and category"))
            .popover(isPresented: $isEditing) { SoundDetailPopover(sound: sound) }

            Button {
                library.reveal(sound)
            } label: {
                Image(systemName: "folder")
            }
            .help(Text("Show in Finder"))
            .disabled(sound.missing)

            Menu {
                SoundActionMenuItems(sounds: [sound])
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .buttonStyle(.borderless)
    }
}

/// Add to playlist, show in Finder, remove/restore: shared by the row menu and the context menu.
struct SoundActionMenuItems: View {
    let sounds: [Sound]
    @Environment(\.library) private var library
    @AppStorage(Prefs.analyzeAudio) private var analysisEnabled = true

    var body: some View {
        if sounds.count == 1, let sound = sounds.first, sound.missing {
            Button("Relocate…") { library.relocate(sound) }
        }
        if sounds.contains(where: \.missing) {
            Button("Remove Missing Files…") { library.isConfirmingRemoveMissing = true }
            Divider()
        }
        if sounds.count == 1, let sound = sounds.first {
            Button("Find Similar") { Task { await library.findSimilar(to: sound) } }
                .disabled(!analysisEnabled)
            if sound.kind == .music {
                Button("Compatible Tracks") { library.showCompatible(with: sound) }
                    .disabled(sound.music?.camelot == nil && sound.music?.bpm == nil)
                    .help(Text("Tracks in a key next to it on the Camelot wheel and at almost the same tempo (up to 6 per cent apart)"))
            }
        }
        Menu("Add to List") {
            ForEach(library.playlists) { playlist in
                Button(playlist.name) { library.addToPlaylist(sounds, playlist) }
            }
            if !library.playlists.isEmpty { Divider() }
            Button("New List…") {
                library.prompt = .newPlaylist(addingSoundIDs: sounds.map(\.id))
            }
        }
        if library.selectedPlaylistID != nil {
            Button("Remove from List") { library.removeFromCurrentPlaylist(sounds) }
        }
        if sounds.count == 1, let sound = sounds.first {
            Button("Edit Metadata…") { library.editingMetadata = sound }
        }
        Button(sounds.count == 1 ? "Rename…" : "Rename \(sounds.count) Sounds…") { library.renamingSounds = sounds }
        if sounds.count == 1, let sound = sounds.first, !sound.missing {
            Button("Edit…") { library.editingSound = sound }
            Button("Mixdown and Binaural…") { library.spatialSound = sound }
            Button(Stems.existing(for: sound) == nil ? "Separate Stems…" : "Stems…") { library.stemsSound = sound }
        }
        Button("Export…") {
            library.requestExport(sounds, title: sounds.count == 1 ? sounds[0].displayName : library.contextTitle)
        }
        .disabled(sounds.allSatisfy(\.missing))
        Button("Analyze Now") { Task { await library.analyze(sounds) } }
            .disabled(sounds.allSatisfy(\.missing))
        Menu("Type") {
            ForEach(SoundKind.allCases) { kind in
                Button {
                    library.setKind(kind, for: sounds)
                } label: {
                    if sounds.allSatisfy({ $0.kind == kind }) { Image(systemName: "checkmark") }
                    Text(kind.title)
                }
            }
            Divider()
            Button("Follow the Folder") { library.setKind(nil, for: sounds) }
                .help(Text("Takes the type of the folder the sound is in, or none"))
        }
        if sounds.allSatisfy({ $0.kind == .music }) {
            Menu("Track or Sample") {
                ForEach(MusicRole.allCases) { role in
                    Button(role == .track ? "Track (Club)" : "Sample (Studio)") { library.setMusicRole(role, for: sounds) }
                }
                Divider()
                Button("As Proposed") { library.setMusicRole(nil, for: sounds) }
                    .help(Text("Takes the decision back: SoundFinder's proposal places the sound again"))
            }
            Menu("Instrument") {
                ForEach(Instrument.allCases) { instrument in
                    Button {
                        library.setInstrument(instrument, for: sounds)
                    } label: {
                        if sounds.allSatisfy({ $0.instrument == instrument && $0.instrumentDecided }) { Image(systemName: "checkmark") }
                        Text(instrument.title)
                    }
                }
                Divider()
                Button("As Proposed") { library.setInstrument(nil, for: sounds) }
                    .help(Text("Takes the decision back: SoundFinder's proposal is used again"))
            }
        }
        let available = library.availableURLs(sounds)
        if !library.dawApps.isEmpty, !available.isEmpty {
            Menu("Open in") {
                ForEach(library.dawApps) { app in
                    Button(app.name) { Task { await library.send(available, to: app, soundIDs: sounds.filter { !$0.missing }.map(\.id)) } }
                }
            }
        }
        Button("Put on the Bench") { library.sendToBench(sounds.map(\.id)) }
            .help(Text("Look at them one by one before keeping them: keep, discard, cut into takes"))
        Button("Show in Finder") { library.reveal(sounds) }
            .disabled(available.isEmpty)
        Divider()
        if library.showHidden {
            Button("Restore to Library") { library.restore(sounds) }
        } else {
            Button("Remove from Library") { library.hide(sounds) }
                .shortcut(.remove)   // shown in the menu; the list handles the key
        }
    }
}

/// Small "Missing" marker next to the name of a sound whose file is gone.
struct MissingBadge: View {
    var body: some View {
        Text("Missing")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.orange)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
            .help(Text("The file is not where it was. Relocate it, or remove the missing files."))
    }
}

extension View {
    /// Missing sounds are drawn faded so they stand apart from playable ones.
    func dimmed(_ sound: Sound) -> some View {
        opacity(sound.missing ? 0.45 : 1)
    }
}
