import SwiftUI

/// In a room: its places (its sounds, recent, starred, its types), lists, the folder tree of the libraries,
/// categories, tags and presets. In Import: its pages, and the libraries. Every section folds away and stays as it
/// was left.
struct SidebarView: View {
    @Environment(\.library) private var library
    @Binding var isManagingCategories: Bool
    @AppStorage("sidebar.lists") private var showLists = true
    @AppStorage("sidebar.libraries") private var showLibraries = true
    @AppStorage("sidebar.categories") private var showCategories = true
    @AppStorage("sidebar.tags") private var showTags = true
    @AppStorage("sidebar.presets") private var showPresets = false
    @AppStorage(Prefs.sidebarIconSize) private var iconSize = 2
    @AppStorage("sidebar.online") private var showOnline = true

    var body: some View {
        List {
            if library.room == .importing {
                Section("Import") {
                    importPages
                }
            } else {
                Section {
                    places
                }

                Section("Lists", isExpanded: $showLists) {
                    lists
                }
            }

            Section(isExpanded: $showLibraries) {
                libraries
            } header: {
                HStack {
                    Text("Libraries")
                    Spacer()
                    if !library.libraries.isEmpty {
                        Button("All") { library.enableAllLibraries() }
                            .help(Text("Tick every library"))
                        Button("None") { library.setLibraries(library.libraries.map(\.key), enabled: false) }
                            .help(Text("Untick every library"))
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if library.room != .importing {
                Section("Categories", isExpanded: $showCategories) {
                    categories
                }

                Section("Tags", isExpanded: $showTags) {
                    tags
                }

                Section("Presets", isExpanded: $showPresets) {
                    presets
                }
            }
        }
        .listStyle(.sidebar)
        // folders or audio files dropped on the sidebar are imported (the sheet says how)
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await library.prepareImport(files) }
            return true
        }
        .environment(\.sidebarRowSize, iconSize == 1 ? .small : iconSize == 3 ? .large : .medium)
        .safeAreaInset(edge: .bottom) {
            if library.hasActiveFilters && library.room != .importing {
                Button("Clear filters") { library.clearFilters() }
                    .padding(8)
            }
        }
    }

    // MARK: - Places

    @ViewBuilder private var places: some View {
        FilterRow(isSelected: !library.showsAllRooms && !library.hasActiveFilters && library.query.isEmpty) {
            library.showAll(everyRoom: false)
        } label: {
            Image(systemName: library.room.symbol).foregroundStyle(Color.accentColor)
            Text(library.room.title)
            Spacer()
            CountText(library.roomCounts[library.room.rawValue] ?? 0)
        }
        .help(Text("Every sound of \(library.room.title)"))
        FilterRow(isSelected: library.showsAllRooms && !library.hasActiveFilters && library.query.isEmpty) {
            library.showAll(everyRoom: true)
        } label: {
            Image(systemName: "waveform").foregroundStyle(Color.accentColor)
            Text("All Sounds")
            Spacer()
            CountText(library.totalCount)
        }
        .help(Text("Every sound of the library, in every room"))
        FilterRow(isSelected: library.starredOnly) {
            library.toggleStarredOnly()
        } label: {
            Image(systemName: "star.fill").foregroundStyle(Color.yellow)
            Text("Starred")
            Spacer()
            CountText(library.starredCount)
        }
        // the types the room holds, when there are several (Cinema), or all four with All on
        ForEach(SoundKind.allCases.filter { library.showsAllRooms || (library.room == .cinema && $0 != .music) }) { kind in
            FilterRow(isSelected: library.kindFilter == kind) {
                library.toggleKind(kind)
            } label: {
                Image(systemName: kind.symbol).foregroundStyle(kind.color)
                Text(kind.title)
                Spacer()
                CountText(library.kindCounts[kind.rawValue] ?? 0)
            }
            .help(Text(kind.detail))
        }
    }

    // MARK: - Import

    /// Import's pages: what came in, what has no type yet, the proposals, the bench, the library's health.
    @ViewBuilder private var importPages: some View {
        importRow(.arrived, count: library.recentCount)
        importRow(.toClassify, count: library.kindCounts[""] ?? 0)
        if Prefs.currentLevel != .finderOnly || library.pendingSuggestionCount > 0 {
            importRow(.review, count: library.pendingSuggestionCount, tint: .purple)
        }
        importRow(.bench, count: library.benchCount)
        importRow(.health, count: library.healthIssueCount, tint: library.healthIssueCount == 0 ? .green : .orange)
        if library.missingCount > 0 || library.showMissing {
            importRow(.missing, count: library.missingCount, tint: .orange)
            .contextMenu {
                Button("Remove Missing Files…", role: .destructive) {
                    library.isConfirmingRemoveMissing = true
                }
            }
        }
        if library.hiddenCount > 0 || library.showHidden {
            FilterRow(isSelected: library.showHidden) {
                library.toggleShowHidden()
            } label: {
                Image(systemName: "eye.slash").foregroundStyle(.secondary)
                Text("Hidden Clips")
                Spacer()
                CountText(library.hiddenCount)
            }
        }
    }

    private func importRow(_ page: ImportPage, count: Int, tint: Color = .accentColor) -> some View {
        Button {
            library.openImportPage(page)
        } label: {
            HStack {
                Image(systemName: page.symbol).foregroundStyle(tint)
                Text(page.title)
                Spacer()
                if count > 0 { CountText(count) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(library.importPage == page ? .semibold : .regular)
        .help(Text(page.detail))
    }

    // MARK: - Lists

    @ViewBuilder private var lists: some View {
        if library.playlists.isEmpty {
            Text("No lists yet").foregroundStyle(.secondary)
        }
        ForEach(library.playlists) { list in
            FilterRow(isSelected: library.selectedPlaylistID == list.id) {
                library.togglePlaylist(list.id)
            } label: {
                Image(systemName: list.smart ? "gearshape.2" : "music.note.list")
                    .foregroundStyle(list.smart ? Color.accentColor : .secondary)
                Text(list.name).lineLimit(1)
                Spacer()
                CountText(list.count)
            }
            .help(Text(list.smart ? "Smart list: sounds added by hand, and \(RuleSummary.text(list.rules))" : "List"))
            .contextMenu {
                Toggle("Smart", isOn: Binding(get: { list.smart }, set: { library.setSmart($0, for: list) }))
                Button("Edit Rules…") { library.edit(list) }
                Divider()
                Button("Rename…") { library.prompt = .renamePlaylist(list) }
                Button("Export…") { library.requestExport(list) }
                    .disabled(list.count == 0)
                Menu("Export for DJ Software") {
                    ForEach(PlaylistFiles.Format.allCases) { format in
                        Button("\(format.title)…") { library.exportPlaylistFile(list, as: format) }
                    }
                }
                .disabled(list.count == 0)
                Divider()
                Button("Delete List", role: .destructive) { library.deletePlaylist(list) }
            }
        }
        HStack {
            Button("New List…") { library.prompt = .newPlaylist(addingSoundIDs: []) }
            Button("New Smart List…") { library.newList(smart: true) }
        }
        .buttonStyle(.link)
        if AppleIntelligence.isAvailable {
            HStack(spacing: 4) {
                Button("New Smart List from a Sentence…") { library.prompt = .smartListFromSentence }
                    .buttonStyle(.link)
                    .help(Text("Apple Intelligence makes the rules from what you write, on this Mac"))
                if library.isThinking { ProgressView().controlSize(.mini) }
            }
        }
    }

    // MARK: - Libraries

    @ViewBuilder private var libraries: some View {
        if library.libraries.isEmpty {
            Text("No libraries yet").foregroundStyle(.secondary)
        }
        // Each imported folder with the libraries (first-level folders) and the folders inside them, as in
        // Finder's list view. Clicking a folder shows its sounds; the checkboxes switch libraries on and off.
        ForEach(library.folderTrees) { root in
            DisclosureGroup {
                OutlineGroup(root.children ?? [], children: \.children) { node in
                    FolderRow(node: node)
                }
            } label: {
                FolderRow(node: root)
            }
        }
        // What is on the internet, in a folder of its own: Freesound, the websites added, and adding another.
        DisclosureGroup(isExpanded: $showOnline) {
            OnlineRow(online: .freesound)
            ForEach(library.onlineLibraries.filter { library.showsAllRooms || $0.shows(in: library.room) }) { online in
                OnlineRow(online: online)
            }
            Button {
                library.editingOnlineLibrary = OnlineLibrary(name: "", url: URL(string: "about:blank")!)
            } label: {
                Label("Add Online Library…", systemImage: "plus")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            Button {
                library.isConnectingSharedLibrary = true
            } label: {
                Label("Connect to a Shared Library…", systemImage: "person.2")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "globe").foregroundStyle(Color.accentColor)
                Text("Online")
            }
            .contextMenu {
                Button("Add Online Library…") {
                    library.editingOnlineLibrary = OnlineLibrary(name: "", url: URL(string: "about:blank")!)
                }
                Button("Connect to a Shared Library…") { library.isConnectingSharedLibrary = true }
            }
        }
    }

    // MARK: - Categories, tags, presets

    @ViewBuilder private var categories: some View {
        if library.categories.isEmpty {
            Text("No categories yet").foregroundStyle(.secondary)
        }
        ForEach(library.categories) { category in
            FilterRow(isSelected: library.selectedCategoryIDs.contains(category.id)) {
                library.toggleCategoryFilter(category.id)
            } label: {
                Text(category.code).font(.body.monospaced())
                Text(category.label).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                CountText(category.count)
            }
        }
        Button("Manage Categories…") { isManagingCategories = true }
            .buttonStyle(.link)
    }

    @ViewBuilder private var tags: some View {
        if library.tags.isEmpty {
            Text("No tags yet").foregroundStyle(.secondary)
        }
        // "Ambience/Rain" sits inside "Ambience"; choosing a parent includes everything inside it.
        OutlineGroup(library.tagTree, children: \.children) { node in
            FilterRow(isSelected: library.selectedTagIDs.contains(node.tag.id)) {
                library.toggleTagFilter(node.tag.id)
            } label: {
                TagDot(name: node.tag.name)
                Text(node.title).lineLimit(1)
                Spacer()
                CountText(node.tag.count)
            }
            .help(Text(node.tag.name))
            .contextMenu {
                Button("Rename…") { library.prompt = .renameTag(node.tag) }
                Button("Delete Tag", role: .destructive) { library.deleteTag(node.tag) }
            }
        }
    }

    @ViewBuilder private var presets: some View {
        if library.presets.isEmpty {
            Text("No presets yet").foregroundStyle(.secondary)
        }
        ForEach(library.presets) { preset in
            FilterRow(isSelected: library.activePresetID == preset.id) {
                library.applyPreset(preset)
            } label: {
                Text(preset.name).lineLimit(1)
            }
            .contextMenu {
                Button("Delete Preset", role: .destructive) { library.deletePreset(preset) }
            }
        }
        Button("Save Current Filters…") { library.prompt = .savePreset }
            .buttonStyle(.link)
    }
}

/// One folder of the libraries' tree. An imported folder shows where it lives (this Mac, an external disk,
/// the network); a library has a checkbox; the folders inside are smaller and quieter, with name and count only.
private struct FolderRow: View {
    let node: FolderNode
    @Environment(\.library) private var library

    /// Icons a folder can be given instead of its own.
    private static let icons = [
        "internaldrive", "externaldrive", "server.rack", "folder", "archivebox",
        "music.note.house", "film", "mic", "waveform", "star",
    ]

    private var isRoot: Bool { node.path.isEmpty }
    private var isSelected: Bool { library.folderFilter == node.filter }
    private var entry: FolderEntry? { library.folderEntry(node) }

    private var symbol: String {
        if let icon = entry?.icon, !icon.isEmpty { return icon }
        if isRoot { return (library.volumes[node.rootID] ?? .local).symbol }
        return "folder"
    }

    var body: some View {
        HStack(spacing: 6) {
            if isRoot || node.isLibrary {
                Toggle("", isOn: Binding(
                    get: { library.isEnabled(node) },
                    set: { library.setLibraries(library.libraryKeys(node), enabled: $0) }))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .controlSize(isRoot ? .regular : .small)
            }
            Button {
                library.onlineLibrary = nil
                library.showSoundList()
                if isSelected { library.clearFolder() } else { library.browse(node.filter) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: symbol)
                        .foregroundStyle(isRoot || node.isLibrary ? Color.accentColor : .secondary)
                    Text(library.displayName(node)).lineLimit(1)
                    if isRoot, library.volumes[node.rootID] == .unavailable {
                        Text("Not connected").font(.caption).foregroundStyle(.orange)
                    }
                    if let kind = entry?.kind {
                        Image(systemName: kind.symbol).foregroundStyle(kind.color).font(.caption)
                            .help(Text("Type \(kind.title): the sounds inside take it unless you set another"))
                    }
                    Spacer()
                    CountText(node.count)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fontWeight(isSelected ? .semibold : .regular)
        }
        .font(isRoot || node.isLibrary ? .body : .callout)
        .opacity(library.volumes[node.rootID] == .unavailable ? 0.6 : 1)
        .foregroundStyle(isRoot || node.isLibrary ? .primary : .secondary)
        .help(Text(isRoot ? (library.volumes[node.rootID] ?? .local).title + " · " + (library.rootPaths[node.rootID] ?? "") : node.path))
        .contextMenu {
            Menu("Type") {
                ForEach(SoundKind.allCases) { kind in
                    Button {
                        library.setKind(kind, forFolder: node)
                    } label: {
                        if entry?.kind == kind { Image(systemName: "checkmark") }
                        Text(kind.title)
                    }
                }
                Divider()
                Button("None") { library.setKind(nil, forFolder: node) }
            }
            Button("Rename…") { library.prompt = .renameFolder(node, current: library.displayName(node)) }
            Menu("Icon") {
                ForEach(Self.icons, id: \.self) { icon in
                    Button {
                        library.setIcon(icon, forFolder: node)
                    } label: {
                        Label(icon, systemImage: icon).labelStyle(.iconOnly)
                    }
                }
                Divider()
                Button("Default") { library.setIcon("", forFolder: node) }
            }
            if node.isLibrary, let info = library.libraries.first(where: { $0.rootID == node.rootID && $0.name == node.path }) {
                Divider()
                Button("Show Only This Library") { library.showOnly(info) }
            }
            Divider()
            Button("Show in Finder") {
                if let root = library.rootPaths[node.rootID] {
                    NSWorkspace.shared.open(URL(fileURLWithPath: root).appending(path: node.path))
                }
            }
        }
    }
}

/// Freesound or a website under Online. Right-click for everything it can do, its settings included.
private struct OnlineRow: View {
    let online: OnlineLibrary
    @Environment(\.library) private var library
    @AppStorage(Prefs.freesoundEnabled) private var freesoundEnabled = false

    private var isSelected: Bool { library.onlineLibrary?.id == online.id }

    var body: some View {
        Button {
            library.showSoundList()
            library.onlineLibrary = online
        } label: {
            HStack(spacing: 6) {
                Image(systemName: online.isFreesound ? "waveform.badge.magnifyingglass" : online.share != nil ? "person.2" : "safari")
                    .foregroundStyle(online.isFreesound && !freesoundEnabled ? Color.secondary : Color.accentColor)
                Text(online.name).lineLimit(1)
                Spacer()
                if online.isFreesound, !freesoundEnabled {
                    Text("Off").font(.caption).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(isSelected ? .semibold : .regular)
        .help(online.isFreesound ? Text("Search Freesound and download sounds, with their licence")
              : online.share != nil ? Text("A friend's shared library: listen, and download where they allow it")
              : Text(verbatim: online.url.absoluteString))
        .contextMenu {
            if online.isFreesound { freesoundMenu } else { websiteMenu }
        }
    }

    @ViewBuilder private var freesoundMenu: some View {
        Button("Search Freesound") { library.onlineLibrary = online }
        Toggle("Use Freesound", isOn: $freesoundEnabled)
        Divider()
        if Freesound.tokens != nil {
            Button("Sign Out") { Freesound.tokens = nil }
        }
        Button("Freesound Settings…") { library.isShowingFreesoundSettings = true }
        Button("Get API Credentials on freesound.org") {
            NSWorkspace.shared.open(URL(string: "https://freesound.org/apiv2/apply")!)
        }
        Divider()
        Button("Show Downloads in Finder") {
            try? FileManager.default.createDirectory(at: FreesoundView.folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(FreesoundView.folder)
        }
        Button("Open freesound.org") { NSWorkspace.shared.open(online.url) }
    }

    @ViewBuilder private var websiteMenu: some View {
        Button("Open") { library.onlineLibrary = online }
        if online.share == nil {
            Button("Open in the Browser") { NSWorkspace.shared.open(online.url) }
            Divider()
            Button("Name and Address…") { library.editingOnlineLibrary = online }
        } else {
            Divider()
        }
        Button("Show Downloads in Finder") {
            let folder = OnlineLibraries.folder(for: online)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(folder)
        }
        Divider()
        Button("Remove from SoundFinder", role: .destructive) { library.removeOnlineLibrary(online) }
    }
}

private struct CountText: View {
    let value: Int
    init(_ value: Int) { self.value = value }

    var body: some View {
        Text(ListText.count(value)).foregroundStyle(.secondary).monospacedDigit()
    }
}

private struct FilterRow<Label: View>: View {
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let label: Label
    @Environment(\.library) private var library

    var body: some View {
        Button {
            library.onlineLibrary = nil   // back to the sounds
            library.showSoundList()
            action()
        } label: {
            HStack {
                label
                if isSelected {
                    Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fontWeight(isSelected ? .semibold : .regular)
    }
}
