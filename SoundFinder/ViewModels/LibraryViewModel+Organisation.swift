import AppKit
import Foundation
import UniformTypeIdentifiers

/// A list being edited: its name and, when smart, its rules. A new one has no id.
struct ListDraft: Identifiable {
    var id: Int64?
    var name: String
    var smart: Bool
    var rules: CollectionRules

    var identity: String { id.map(String.init) ?? "new" }
}

/// Sounds the user is exporting, and from where (a playlist's name becomes the folder's name).
struct ExportRequest: Identifiable {
    let id = UUID()
    let sounds: [Sound]
    let title: String
}

// Ratings, labels, lists, folders and export.
extension LibraryViewModel {
    // MARK: - Rating and label

    func setRating(_ rating: Int, for sounds: [Sound]) {
        guard let repository, !sounds.isEmpty else { return }
        let rating = min(max(rating, 0), 5)
        perform {
            let undo = try repository.setRating(rating, for: sounds.map(\.id))
            record("rating", rating == 0 ? "Rating removed from \(Self.describe(sounds))"
                   : "Rated \(Self.describe(sounds)) \(String(repeating: "★", count: rating))", undo: undo)
        }
        patchSounds(Set(sounds.map(\.id))) { $0.rating = rating }
        markCatalogChanged()
    }

    func setLabel(_ label: ColorLabel?, for sounds: [Sound]) {
        guard let repository, !sounds.isEmpty else { return }
        perform {
            let undo = try repository.setLabel(label, for: sounds.map(\.id))
            record("label", label.map { "\($0.title) label on \(Self.describe(sounds))" }
                   ?? "Label removed from \(Self.describe(sounds))", undo: undo)
        }
        patchSounds(Set(sounds.map(\.id))) { $0.label = label }
        markCatalogChanged()
    }

    // MARK: - Tag tree

    var tagTree: [TagNode] { TagNode.tree(tags) }

    // MARK: - Lists

    /// A new list: an empty playlist, or a smart one with a first rule to change.
    func newList(smart: Bool) {
        let rules = smart ? CollectionRules(rules: [CollectionRule(field: .duration, op: .greaterThan, value: "10")]) : CollectionRules()
        editingList = ListDraft(id: nil, name: "", smart: smart, rules: rules)
    }

    func edit(_ list: PlaylistInfo) {
        editingList = ListDraft(id: list.id, name: list.name, smart: true,
                                rules: list.rules.rules.isEmpty ? CollectionRules(rules: [CollectionRule(field: .name)]) : list.rules)
    }

    /// Smart on keeps the rules it had (or opens the editor when it has none); off keeps them for next time.
    func setSmart(_ smart: Bool, for list: PlaylistInfo) {
        if smart && list.rules.rules.isEmpty {
            edit(list)
            return
        }
        mutate { try $0.setPlaylistRules(list.id, smart: smart, rules: list.rules) }
        record("list", "List “\(list.name)” \(smart ? "is smart" : "is no longer smart")")
    }

    /// Live count for the editor, so the user sees what the rules catch while writing them.
    func count(matching rules: CollectionRules) -> Int {
        (try? repository?.count(matching: rules)) ?? 0
    }

    func save(_ draft: ListDraft) {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let repository, !name.isEmpty else { return }
        editingList = nil
        var newID: Int64?
        perform {
            if let id = draft.id {
                if let current = playlists.first(where: { $0.id == id }), current.name != name {
                    try repository.renamePlaylist(id, to: name)
                }
                try repository.setPlaylistRules(id, smart: draft.smart, rules: draft.rules)
                record("list", "List “\(name)” changed")
            } else {
                guard let id = try repository.createPlaylist(named: name) else { return }
                try repository.setPlaylistRules(id, smart: draft.smart, rules: draft.rules)
                record("list", "List “\(name)” created")
                newID = id
            }
        }
        markCatalogChanged()
        refresh()
        if let newID, selectedPlaylistID != newID { togglePlaylist(newID) }
    }

    // MARK: - Folders and libraries

    func folderEntry(_ node: FolderNode) -> FolderEntry? {
        folderEntries.first { $0.rootID == node.rootID && $0.path == node.path }
    }

    /// The name the user gave the folder, or its own.
    func displayName(_ node: FolderNode) -> String {
        let given = folderEntry(node)?.displayName ?? ""
        return given.isEmpty ? node.name : given
    }

    func setKind(_ kind: SoundKind?, forFolder node: FolderNode) {
        guard let repository else { return }
        perform {
            let undo = try repository.setFolderKind(kind, rootID: node.rootID, path: node.path)
            record("kind", "Type \(kind?.title ?? "none") for the folder \(displayName(node))", undo: undo)
        }
        proposeRoles()
        markCatalogChanged()
        refresh()
    }

    func renameFolder(_ node: FolderNode, to name: String) {
        mutate { try $0.setFolderDisplayName(name, rootID: node.rootID, path: node.path) }
    }

    func setIcon(_ symbol: String, forFolder node: FolderNode) {
        mutate { try $0.setFolderIcon(symbol, rootID: node.rootID, path: node.path) }
    }

    /// The libraries a folder of the tree switches on and off (see `LibraryInfo.key`): all of them for a scanned
    /// folder (its loose files included), one for a first-level folder, none deeper down.
    func libraryKeys(_ node: FolderNode) -> [String] {
        if node.path.isEmpty { return libraries.filter { $0.rootID == node.rootID }.map(\.key) }
        return node.isLibrary ? ["\(node.rootID)|\(node.path)"] : []
    }

    func isEnabled(_ node: FolderNode) -> Bool {
        libraryKeys(node).contains { !disabledLibraries.contains($0) }
    }

    // MARK: - Renaming

    /// The renaming of these sounds with this pattern, as the sheet previews it.
    func renamePlan(_ sounds: [Sound], pattern: RenamePattern, onDisk: Bool) -> [RenameItem] {
        RenamePlan.make(
            sounds, pattern: pattern, onDisk: onDisk,
            categories: categoriesBySound.mapValues { $0.map(\.code) }, tags: tagsBySound.mapValues { $0.map(\.name) })
    }

    /// Renames what can be renamed, in one undoable step: the name SoundFinder shows, or the files on disk.
    func rename(_ items: [RenameItem], onDisk: Bool) {
        guard let repository else { return }
        let ready = items.filter(\.changes)
        guard !ready.isEmpty else { return }
        renamingSounds = nil
        if onDisk {
            var before: [Int64: String] = [:]
            var failed: [String] = []
            for item in ready {
                do {
                    before[item.sound.id] = try repository.renameFile(of: item.sound.id, to: item.newFileName)
                } catch {
                    failed.append("“\(item.sound.fileName)”: \(error.localizedDescription)")
                }
            }
            if !before.isEmpty {
                record("rename", "Renamed \(before.count) files on disk", undo: .renameFiles(before))
            }
            for line in failed { record("error", "Could not rename \(line)") }
            if !failed.isEmpty {
                errorMessage = String(localized: "\(failed.count) of \(ready.count) files could not be renamed. See the log for which ones.")
            }
        } else {
            perform {
                let undo = try repository.setTitles(Dictionary(uniqueKeysWithValues: ready.map { ($0.sound.id, $0.newName) }))
                record("rename", "Renamed \(ready.count) sounds in SoundFinder (the files keep their names)", undo: undo)
            }
        }
        markCatalogChanged()
        refresh()
    }

    // MARK: - Tempo, key and edits

    /// Tempo and key by hand (nil: back to what the analysis or the name says); undoable.
    func setTempoAndKey(bpm: Double?, key: String?, for sound: Sound) {
        guard let repository else { return }
        perform {
            let undo = try repository.setTempoAndKey(bpm: bpm, key: key, for: sound.id)
            let what = [bpm.map { String(format: "%g BPM", $0) }, key].compactMap { $0 }.joined(separator: ", ")
            record("music", what.isEmpty ? "Tempo and key of “\(sound.fileName)” back to the analysis" : "\(what) for “\(sound.fileName)”", undo: undo)
        }
        markCatalogChanged()
        refresh()
    }

    func editHistory(of sound: Sound) -> [EditVersion] {
        (try? repository?.editHistory(of: sound.id)) ?? []
    }

    /// Keeps the sound's edit (nil: back to the original); what it replaces goes into its history. Undoable.
    func setEdit(_ recipe: EditRecipe?, for sound: Sound) {
        guard let repository else { return }
        let edit = recipe.flatMap { $0.isEmpty ? nil : $0 }
        perform {
            let undo = try repository.setEdit(edit, for: sound.id)
            record("edit", edit.map { "Edit of “\(sound.fileName)”: \($0.summary.lowercased())" } ?? "“\(sound.fileName)” back to the original", undo: undo)
        }
        AudioPlayer.shared.setEdit(edit, for: sound.id)
        editRevision &+= 1
    }

    // MARK: - Mixdown

    /// Keeps a sound's own mixdown (nil: back to the standard fold-down); the player uses it from now on.
    func setMixdown(_ mixdown: Mixdown?, for sound: Sound) {
        perform { try repository?.setMixdown(mixdown, for: sound.id) }
        let player = AudioPlayer.shared
        player.mixdowns[sound.id] = mixdown
        if player.currentID == sound.id { player.stop() }   // the next play uses the new mixdown
        record("mixdown", mixdown == nil ? "Standard mixdown for “\(sound.fileName)”" : "Own mixdown for “\(sound.fileName)”")
    }

    /// Renders `make` and saves the result where the user chooses (a WAV, 32-bit float).
    func exportRendered(_ title: String, suggestedName: String, make: @escaping () async throws -> URL) {
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = suggestedName
        panel.allowedContentTypes = [.wav]
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        Task {
            do {
                let rendered = try await make()
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.copyItem(at: rendered, to: destination)
                record("export", "\(title): “\(destination.lastPathComponent)”")
                NSWorkspace.shared.activateFileViewerSelecting([destination])
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: - Export

    func requestExport(_ sounds: [Sound], title: String) {
        let available = sounds.filter { !$0.missing }
        guard !available.isEmpty else { return }
        exportRequest = ExportRequest(sounds: available, title: title)
    }

    func requestExport(_ playlist: PlaylistInfo) {
        guard let repository else { return }
        var filters = SearchFilters()
        filters.playlistID = playlist.id
        let sounds = (try? repository.search(SearchQuery(), filters: filters, limit: 1_000_000)) ?? []
        requestExport(sounds, title: playlist.name)
    }

    /// Writes the list as an M3U playlist or a Rekordbox XML pointing at the original files (a smart list with what
    /// its rules find too); missing files are left out.
    func exportPlaylistFile(_ playlist: PlaylistInfo, as format: PlaylistFiles.Format) {
        guard let repository else { return }
        var filters = SearchFilters()
        filters.playlistID = playlist.id
        if playlist.smart { filters.rules = playlist.rules }
        let tracks = ((try? repository.search(SearchQuery(), filters: filters, limit: 1_000_000)) ?? []).filter { !$0.missing }
        guard !tracks.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export “\(playlist.name)” as \(format.title)")
        panel.nameFieldStringValue = playlist.name + "." + format.fileExtension
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PlaylistFiles.text(format, name: playlist.name, tracks: tracks).write(to: url, atomically: true, encoding: .utf8)
            record("export", "Exported “\(playlist.name)” (\(tracks.count) tracks) as \(format.title) to \(url.path)")
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Asks for a folder, then exports into a new subfolder named after the list.
    func export(_ request: ExportRequest, mode: ExportMode, mono: Bool, masterGainDB: Double = 0, format: ExportFormat = .wav) async {
        exportRequest = nil
        let panel = NSOpenPanel()
        panel.title = "Export \(request.sounds.count) Sounds"
        panel.prompt = "Export Here"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        var used = Set<String>()
        let folder = Exporter.uniqueURL(in: parent, name: request.title.isEmpty ? "Export" : request.title, used: &used)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        // a render goes out with the sound's edit (copies are the original files, as they are)
        let edits = AudioPlayer.shared.edits
        var items: [Exporter.Item] = []
        for sound in request.sounds {
            if mode != .originals, let recipe = edits[sound.id],
               let edited = try? await SpatialRenderer.renderEdit(source: sound.url, recipe: recipe) {
                items.append(Exporter.Item(url: edited, name: sound.url.deletingPathExtension().lastPathComponent,
                                           loudness: nil, truePeak: nil, samplePeak: nil))
            } else {
                items.append(Exporter.Item(url: sound.url, loudness: sound.analysis?.loudness,
                                           truePeak: sound.analysis?.truePeak, samplePeak: sound.analysis?.samplePeak))
            }
        }
        let activity = beginActivity(.export, title: String(localized: "Exporting"), detail: folder.lastPathComponent, unit: String(localized: "sounds"), total: items.count)
        let summary = await Exporter.export(
            items, to: folder, mode: mode, targetLoudness: Prefs.matchLoudnessTarget, mono: mono, extraGainDB: masterGainDB,
            format: format
        ) { [weak self] done in
            Task { @MainActor [weak self] in self?.advanceActivity(activity, done: done) }
        }
        finishActivity(activity, summary: String(localized: "Exported \(ListText.count(summary.written)) of \(ListText.count(items.count)) sounds to “\(folder.lastPathComponent)”"))
        record("export", "Exported \(summary.written) of \(items.count) sounds to “\(folder.lastPathComponent)” (\(mode.title.lowercased()))")
        for name in summary.failed { record("error", "Could not export “\(name)”") }
        let failed = Set(summary.failed)
        noteUse(request.sounds.indices.filter { !failed.contains(items[$0].url.lastPathComponent) }.map { request.sounds[$0].id })
        if !summary.failed.isEmpty {
            errorMessage = String(localized: "\(summary.failed.count) of \(items.count) sounds could not be exported. See the log for which ones.")
        }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
}
