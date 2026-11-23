import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @State private var miniPlayer = MiniPlayer.shared
    @State private var isChoosingFolder = false
    @State private var isManagingCategories = false
    @State private var isShowingSearchOptions = false
    @State private var selectedIDs: Set<Int64> = []
    @State private var promptText = ""
    /// Import is its own place: no sidebar there (it can still be shown with the sidebar button).
    @State private var columns = NavigationSplitViewVisibility.all

    @AppStorage(Prefs.autoPlay) private var autoPlay = false
    @AppStorage(Prefs.useThesaurus) private var useThesaurus = true
    @AppStorage(Prefs.analyzeAudio) private var analyzeAudio = true
    @AppStorage(Prefs.naturalLanguage) private var naturalLanguage = false
    @AppStorage(Prefs.showFilterBar) private var showFilterBar = false
    @AppStorage(Prefs.showClubBrowser) private var showClubBrowser = true

    /// The sound the toolbar, waveform and Space key act on: only when exactly one is selected.
    private var selectedSound: Sound? {
        guard selectedIDs.count == 1, let id = selectedIDs.first else { return nil }
        return library.sound(withID: id)
    }

    private var selectedSounds: [Sound] {
        library.sounds(withIDs: selectedIDs)
    }

    var body: some View {
        VStack(spacing: 0) {
            normalLayout
                .onChange(of: library.room, initial: true) {
                    columns = library.room == .importing ? .detailOnly : .all
                }
            Divider()
            RoomBar()
        }
        .task(id: library.query) {
            // Wait for a pause in typing, so a large library is not searched on every key.
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            library.refresh()
            // natural language: once typing has paused, Apple Intelligence turns the description into search words
            guard naturalLanguage else { return }
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await library.interpretQuery()
        }
        .onChange(of: useThesaurus) { library.refresh() }
        .onChange(of: naturalLanguage) {
            library.refresh()
            if naturalLanguage { Task { await library.embedPending() } }
        }
        .onChange(of: analyzeAudio) {
            if analyzeAudio { Task { await library.analyzePending() } }
        }
        .onChange(of: library.prompt?.id) {
            promptText = library.prompt?.initialText ?? ""
        }
        .onChange(of: library.listRevision) {
            // Keep the selection to sounds that are still listed.
            let listed = selectedIDs.filter { library.contains($0) }
            if listed.count != selectedIDs.count { selectedIDs = listed }
        }
        .onChange(of: selectedIDs) {
            library.focusedSoundID = selectedSound?.id
            // Auto Play: selecting a sound auditions it right away.
            if autoPlay, let sound = selectedSound { player.play(sound) }
        }
        .onPlayPauseKey {
            guard let sound = selectedSound else { return .ignored }
            player.toggle(sound)
            return .handled
        }
        // a folder, or audio files (several at once)
        .fileImporter(isPresented: $isChoosingFolder, allowedContentTypes: [.folder, .audio], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty {
                Task { await library.prepareImport(urls) }
            }
        }
        .sheet(isPresented: $isManagingCategories) { CategoryManagerView() }
        .sheet(isPresented: Binding(get: { library.isCheckingPlayers }, set: { library.isCheckingPlayers = $0 })) {
            PlayersCheckSheet()
        }
        .sheet(item: Binding(
            get: { library.editingInfo },
            set: { library.editingInfo = $0 })
        ) { target in
            SoundInfoView(sounds: target.sounds)
        }
        .modifier(OrganisationSheets())
        .modifier(RevealFocus(action: selectedIDs.isEmpty ? nil : { library.reveal(selectedSounds) },
                              info: selectedIDs.isEmpty ? nil : { library.editingInfo = InfoTarget(sounds: selectedSounds) }))
        .alert(
            "Remove Missing Files?",
            isPresented: Binding(
                get: { library.isConfirmingRemoveMissing },
                set: { library.isConfirmingRemoveMissing = $0 })
        ) {
            Button("Remove", role: .destructive) { library.removeMissingFiles() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(library.missingCount) sounds whose files cannot be found will be removed from the library, together with their tags, categories, stars, playlist entries and edited metadata. Files on disk are not touched.")
        }
        .alert(
            "Error",
            isPresented: Binding(
                get: { library.errorMessage != nil },
                set: { if !$0 { library.errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(library.errorMessage ?? "")
        }
        .task {
            try? await Task.sleep(for: .milliseconds(200))   // once the window is up
            LegacyDockFrame.restore()
            library.crashReport = CrashReports.unseen()
            await library.rescanAll(requested: false)
        }
        .frame(minWidth: 1000, minHeight: 640)
    }

    private var normalLayout: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView(isManagingCategories: $isManagingCategories)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240)
                .alert(
                    library.prompt?.title ?? "",
                    isPresented: Binding(
                        get: { library.prompt != nil },
                        set: { if !$0 { library.prompt = nil } }),
                    presenting: library.prompt
                ) { prompt in
                    TextField("Name", text: $promptText)
                    Button(prompt.confirmTitle) { library.submitPrompt(promptText) }
                    Button("Cancel", role: .cancel) {}
                } message: { prompt in
                    if let message = prompt.message { Text(message) }
                }
        } detail: {
            VStack(spacing: 0) {
                if library.room == .importing, let plan = library.importPlan {
                    ImportPreview(plan: plan).id(plan.id)
                } else if library.isShowingBench {
                    BenchView()
                } else if library.isShowingReview {
                    ReviewView(embedded: true)
                } else if library.isShowingHealth {
                    ScrollView { HealthView(embedded: true) }
                } else if let online = library.onlineLibrary {
                    OnlineLibraryView(online: online)
                } else if library.showsImportDesk {
                    ImportDesk()
                } else {
                    soundsDetail
                }
                Divider()
                StatusBar()
            }
            .navigationTitle(isOnDesk ? Room.importing.title
                : library.importPage.flatMap { [.bench, .review, .health].contains($0) ? $0.title : nil }
                ?? library.onlineLibrary?.name ?? library.contextTitle)
            .navigationSubtitle(library.onlineLibrary != nil ? Text("Online")
                : isOnDesk || [.bench, .review, .health].contains(library.importPage) ? Text(library.catalogueName == "Library" ? "" : library.catalogueName)
                : Text(library.catalogueName == "Library"
                    ? "\(library.sounds.count) sounds" : "\(library.sounds.count) sounds · \(library.catalogueName)"))
            .toolbar { toolbar }
            // Drop an audio file from Finder to find library sounds that sound like it.
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                Task { await library.findSimilar(toFile: url) }
                return true
            }
            .sheet(item: Binding(get: { library.editingOnlineLibrary }, set: { library.editingOnlineLibrary = $0 })) { online in
                OnlineLibrarySheet(online: online)
            }
            .sheet(isPresented: Binding(get: { library.isConnectingSharedLibrary }, set: { library.isConnectingSharedLibrary = $0 })) {
                ConnectSharedLibrarySheet()
            }
            .sheet(isPresented: Binding(get: { library.isPrintingBench }, set: { library.isPrintingBench = $0 })) {
                BenchPrintSheet()
            }
            .sheet(isPresented: Binding(get: { library.crashReport != nil }, set: { if !$0 { library.crashReport = nil } })) {
                if let report = library.crashReport { CrashReportSheet(report: report) }
            }
            .sheet(isPresented: Binding(get: { library.isShowingFreesoundSettings }, set: { library.isShowingFreesoundSettings = $0 })) {
                VStack(spacing: 0) {
                    FreesoundSettings()
                    HStack {
                        Spacer()
                        Button("Done") { library.isShowingFreesoundSettings = false }
                            .keyboardShortcut(.defaultAction)
                    }
                    .padding()
                }
                .frame(width: 520)
            }
        }
    }

    /// The search field, the list with the player under it, and the path of the selected sound.
    @ViewBuilder private var soundsDetail: some View {
                searchField
                if naturalLanguage, let words = library.interpretedWords, !library.query.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "apple.intelligence").foregroundStyle(.secondary)
                        Text("Searching for: \(words.joined(separator: ", "))").lineLimit(1)
                        Spacer()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 6)
                    .help(Text("Apple Intelligence turned your description into these words, on this Mac"))
                }
                Divider()
                if showFilterBar {
                    FilterBar()
                    Divider()
                }
                if showClubBrowser && !library.browserFacets.isEmpty && !library.showsAllRooms {
                    RoomBrowser()
                    Divider()
                }
                PlayerSplit(sound: selectedSound) {
                    VStack(spacing: 0) {
                        if let source = library.similarSource { similarBanner(source) }
                        if let source = library.compatibleSource { compatibleBanner(source) }
                        if library.showMissing { missingBanner }
                        if let title = library.folderFilterTitle { folderBanner(title) }
                        if library.changeFilter != nil { changesBanner }
                        if let key = library.suggestionFilter { suggestionBanner(key) }
                        if let list = library.playlists.first(where: { $0.id == library.selectedPlaylistID && $0.smart }) {
                            smartListBanner(list)
                        }
                        detail
                    }
                }
                PathBar(sound: selectedSound)
    }

    // MARK: - Search field

    /// Always-visible search field: history menu, search text, options button.
    private var searchField: some View {
        @Bindable var library = library
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)

            TextField(
                naturalLanguage ? "Describe the sound…" : "Search sounds",
                text: $library.query
            )
                .textFieldStyle(.plain)
                .font(.title3)
                .onSubmit { library.commitSearch() }

            if !library.query.isEmpty {
                Button {
                    library.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help(Text("Clear search"))
            }

            if library.room == .studio {
                ProjectKeyMenu()
            }

            if library.room == .club && !library.showsAllRooms {
                PlayersButton()
            }

            if !library.browserFacets.isEmpty {
                Toggle(isOn: $showClubBrowser) {
                    Image(systemName: "rectangle.split.3x1")
                }
                .toggleStyle(.button)
                .buttonStyle(.borderless)
                .help(library.room == .club ? Text("Browser: genres, artists and albums") : Text("Browser: instruments, loops and one-shots, packs"))
            }

            if library.room != .importing {
                Toggle(isOn: Binding(get: { library.showsAllRooms }, set: { library.setShowsAllRooms($0) })) {
                    Text("All")
                }
                .toggleStyle(.button)
                .help(Text("Every room's sounds, not only \(library.room.title)'s"))
            }

            Toggle(isOn: $naturalLanguage) {
                Image(systemName: "sparkles")
            }
            .toggleStyle(.button)
            .buttonStyle(.borderless)
            .help(Text("Natural language: describe the sound in your own words"))

            Menu {
                if library.recentSearches.isEmpty {
                    Text("No recent searches")
                }
                ForEach(library.recentSearches, id: \.self) { text in
                    Button(text) { library.useSearch(text) }
                }
                if !library.recentSearches.isEmpty {
                    Divider()
                    Button("Clear History") { library.clearSearchHistory() }
                }
            } label: {
                Image(systemName: "clock.arrow.circlepath")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(Text("Recent Searches"))

            Button {
                isShowingSearchOptions = true
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help(Text("Search Options"))
            .popover(isPresented: $isShowingSearchOptions) { SearchOptionsPopover() }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    // MARK: - Detail

    @ViewBuilder private var detail: some View {
        if library.totalCount == 0 && library.isRefreshing {
            // Still reading the catalogue (a big one takes a moment): not "empty" yet.
            ProgressView("Loading the library…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if library.totalCount == 0 && !library.isScanning {
            ContentUnavailableView {
                Label("No sounds yet", systemImage: "waveform")
            } description: {
                Text("Import a folder to index your sound effects.")
            } actions: {
                Button("Import…") { isChoosingFolder = true }
            }
        } else {
            SoundTableView(selectedIDs: $selectedIDs)
                .overlay {
                    if library.sounds.isEmpty && !library.isScanning { noResults }
                }
        }
    }

    /// Zero-results page that says why: a folder on a disk that is not connected, filters that leave nothing, or a
    /// search that finds nothing (with a spelling suggestion when one exists).
    private var noResults: some View {
        ContentUnavailableView {
            Label(emptyReason.title, systemImage: emptyReason.symbol)
        } description: {
            Text(emptyReason.detail)
        } actions: {
            if let suggestion = library.suggestion {
                Button("Did you mean “\(suggestion)”?") { library.useSearch(suggestion) }
            }
            if library.hasActiveFilters {
                Button("Clear filters") { library.clearFilters() }
            }
        }
    }

    private var emptyReason: (title: String, symbol: String, detail: String) {
        if let folder = library.folderFilter, library.volumes[folder.rootID] == .unavailable {
            return ("Not connected", "externaldrive.badge.xmark",
                    "This folder is on a disk that is not connected. Its sounds are kept; connect the disk to see them.")
        }
        if !library.query.isEmpty {
            return ("No results for “\(library.query)”", "magnifyingglass",
                    library.hasActiveFilters ? "Nothing matches with these filters on: try without them, or other words."
                        : "Check the spelling, or try more general words.")
        }
        if library.importPage == .arrived && library.query.isEmpty {
            return ("Nothing new", ImportPage.arrived.symbol, "No sounds were added in the last seven days. Import brings in a folder or files.")
        }
        if library.importPage == .toClassify && library.query.isEmpty {
            return ("Everything has a type", ImportPage.toClassify.symbol, "Every sound is in its room.")
        }
        if library.room != .importing, !library.showsAllRooms, !library.hasActiveFilters {
            return ("Nothing in \(library.room.title) yet", library.room.symbol,
                    "\(library.room.detail). Sounds come here by their type: give them one in Import ▸ To Classify, or switch on All to see every room.")
        }
        if library.hasActiveFilters {
            return ("Nothing here with these filters", "line.3.horizontal.decrease.circle",
                    "No sound matches everything chosen in the sidebar and the filter bar. Clear some of them.")
        }
        return ("No Results", "magnifyingglass", "Check the spelling, try more general words, or remove filters.")
    }

    // MARK: - Find Similar banner

    private func similarBanner(_ source: SimilarSource) -> some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "waveform.badge.magnifyingglass").foregroundStyle(Color.accentColor)
                Text("Similar to “\(source.title)”").lineLimit(1)
                if library.isAnalyzing {
                    Text("(analysis in progress, more matches will appear)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { library.clearSimilar() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.12))
            Divider()
        }
    }

    // MARK: - Compatible tracks banner

    private func compatibleBanner(_ source: CompatibleSource) -> some View {
        let about = [source.music.camelot, source.music.bpm.map { "\(Int($0.rounded())) BPM" }].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 0) {
            HStack {
                Image(systemName: "dial.medium").foregroundStyle(Color.accentColor)
                Text("Compatible with “\(source.title)” (\(about)): its key or a step around the Camelot wheel, at almost the same tempo")
                    .lineLimit(1)
                Spacer()
                Button("Done") { library.clearCompatible() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.12))
            Divider()
        }
    }

    // MARK: - Suggestion banner

    private func suggestionBanner(_ key: SuggestionKey) -> some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "sparkles").foregroundStyle(Color.purple)
                Text("Sounds that would get \(key.field.title.lowercased()) “\(key.value)”").lineLimit(1)
                Spacer()
                Button("Review…") { library.isShowingReview = true }
                Button("Done") { library.clearSuggestionFilter() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.purple.opacity(0.12))
            Divider()
        }
    }

    // MARK: - Smart list banner

    private func smartListBanner(_ list: PlaylistInfo) -> some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "gearshape.2").foregroundStyle(Color.accentColor)
                Text("Smart list “\(list.name)”: sounds added by hand, and \(RuleSummary.text(list.rules))").lineLimit(1)
                Spacer()
                Button("Edit Rules…") { library.edit(list) }
                Button("Done") { library.togglePlaylist(list.id) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.12))
            Divider()
        }
    }

    // MARK: - Folder banner

    private func folderBanner(_ title: String) -> some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "folder.fill").foregroundStyle(Color.accentColor)
                Text(title).lineLimit(1)
                Spacer()
                Button("Done") { library.clearFolder() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.12))
            Divider()
        }
    }

    // MARK: - Library Health changes banner

    private var changesBanner: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "arrow.triangle.2.circlepath").foregroundStyle(Color.accentColor)
                Text(library.changeFilter?.added != nil ? "Sounds new since you last looked" : "Sounds a scan found changed or moved since you last looked")
                    .lineLimit(1)
                Spacer()
                Button("Mark as Seen") { library.markChangesSeen() }
                Button("Done") { library.clearChangeFilter() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.12))
            Divider()
        }
    }

    // MARK: - Missing files banner

    private var missingBanner: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                Text("These sounds are not where they were last seen. Relocate them, or remove them from the library.")
                    .lineLimit(1)
                Spacer()
                Button("Search a Folder…") { library.searchForMissing() }
                Button("Remove Missing Files…") { library.isConfirmingRemoveMissing = true }
                Button("Done") { library.toggleShowMissing() }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.orange.opacity(0.12))
            Divider()
        }
    }

    /// Import's desk, or the preview of an import that takes its place.
    private var isOnDesk: Bool {
        library.room == .importing && (library.showsImportDesk || library.importPlan != nil)
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if library.room == .importing && !isOnDesk {
                Button { library.showImportDesk() } label: {
                    Label("Desk", systemImage: "chevron.backward")
                }
                .help(Text("Back to Import's desk"))
            }
        }
        ToolbarItemGroup {
            Toggle(isOn: $autoPlay) {
                Label("Auto Play", systemImage: "play.circle")
            }
            .help(Text("Auto Play: play a sound as soon as it is selected"))
        }
        ToolbarItemGroup {
            Toggle(isOn: $showFilterBar) {
                Label("Filters", systemImage: "line.3.horizontal.decrease.circle")
            }
            .help(Text("Filter bar: narrow the list by format, sample rate, bit depth, channels, type, label and rating"))
        }
        ToolbarItemGroup {
            Button {
                miniPlayer.toggle()
            } label: {
                Label("Mini Player", systemImage: "rectangle.inset.bottomright.filled")
            }
            .help(Text("Mini Player: a small player window that floats above the others (⇧⌘D)"))

            Button {
                isChoosingFolder = true
            } label: {
                Label("Import", systemImage: "square.and.arrow.down")
            }
            .help(Text("Import a folder or audio files into the library (or drop them on the sidebar)"))

            Button {
                Task { await library.rescanAll() }
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
            }
            .help(Text("Rescan: look again at your folders for new, changed and missing files"))
            .disabled(library.isScanning)
        }
    }
}

/// Sheet identities for values that are not Identifiable themselves.
private struct IdentifiedDraft: Identifiable {
    let draft: ListDraft
    var id: String { draft.identity }
}

private struct TaggingList: Identifiable {
    let sounds: [Sound]
    var id: Int64 { sounds.first?.id ?? 0 }
}

/// The sheets of the list editor, export and quick tagging.
private struct OrganisationSheets: ViewModifier {
    @Environment(\.library) private var library
    /// The automation level has not been chosen yet: asked once, at first launch.
    @State private var isChoosingLevel = Prefs.chosenLevel == nil
    /// Then the rooms (also asked once of those who had the app before the rooms).
    @State private var isChoosingRooms = Prefs.chosenLevel != nil && !UserDefaults.standard.bool(forKey: Prefs.roomsChosen)

    func body(content: Content) -> some View {
        content
            .sheet(item: Binding(
                get: { library.editingList.map(IdentifiedDraft.init) },
                set: { library.editingList = $0?.draft })
            ) { item in
                ListEditor(draft: item.draft)
            }
            .sheet(item: Binding(get: { library.exportRequest }, set: { library.exportRequest = $0 })) { request in
                ExportSheet(request: request)
            }
            .sheet(item: Binding(
                get: { library.taggingSounds.map(TaggingList.init) },
                set: { library.taggingSounds = $0?.sounds })
            ) { list in
                QuickTagSheet(sounds: list.sounds)
            }
            .sheet(isPresented: $isChoosingLevel, onDismiss: {
                if !UserDefaults.standard.bool(forKey: Prefs.roomsChosen) { isChoosingRooms = true }
            }) { AutomationLevelSheet() }
            .sheet(isPresented: $isChoosingRooms) { RoomsSheet() }
            .sheet(item: Binding(get: { library.missingSearch }, set: { library.missingSearch = $0 })) { search in
                MissingSearchSheet(search: search)
            }
            .sheet(item: Binding(
                get: { library.renamingSounds.map(TaggingList.init) },
                set: { library.renamingSounds = $0?.sounds })
            ) { list in
                RenameSheet(sounds: list.sounds)
            }
            .sheet(item: Binding(get: { library.spatialSound }, set: { library.spatialSound = $0 })) { sound in
                SpatialSheet(sound: sound)
            }
            .sheet(item: Binding(get: { library.stemsSound }, set: { library.stemsSound = $0 })) { sound in
                StemsSheet(sound: sound)
            }
            .sheet(item: Binding(get: { library.editingSound }, set: { library.editingSound = $0 })) { sound in
                EditSheet(sound: sound)
            }
            .sheet(isPresented: Binding(get: { library.duplicates != nil }, set: { if !$0 { library.duplicates = nil } })) {
                DuplicatesView(groups: library.duplicates ?? [])
            }
    }
}

/// Lets File ▸ Show in Finder (⌘R) reach the selection of this window.
private struct RevealFocus: ViewModifier {
    let action: (() -> Void)?
    let info: (() -> Void)?

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.revealSelection, action).focusedSceneValue(\.infoSelection, info)
    }
}
