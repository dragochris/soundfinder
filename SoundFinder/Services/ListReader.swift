import Foundation

// One refresh of the sound list (search, filters, sidebar lists, counts) as plain values in and out, so it
// can run on a second database connection while the interface stays responsive. On a library of 96 000
// sounds the query and the 96 000 `Sound` values take a quarter of a second or more; on the main thread
// that is a visible stall every time the list changes.

/// What the sidebar lists and the per-sound tags and categories hold; reloaded only when something changed.
nonisolated struct CatalogSnapshot: Sendable {
    var libraries: [LibraryInfo]
    var tags: [Tag]
    var categories: [SoundCategory]
    var tagsBySound: [Int64: [Tag]]
    var categoriesBySound: [Int64: [SoundCategory]]
    /// Visible sounds of each type ('' = not classified).
    var kindCounts: [String: Int]
    /// Visible sounds in each room (`Room.rawValue`; '' = no type yet).
    var roomCounts: [String: Int]
    /// Visible sounds directly in each folder, for the folder tree.
    var folderCounts: [FolderCount]
    /// Types, names and icons the user gave folders.
    var folderEntries: [FolderEntry]
}

/// The app's state that decides what the list shows.
nonisolated struct RefreshInput: Sendable {
    /// Reload the catalogue lists too (an edit or a scan changed them); otherwise the cached ones below are used.
    var reloadCatalog: Bool
    var libraries: [LibraryInfo]
    var tags: [Tag]
    var categories: [SoundCategory]

    var query: String
    var selectedTagIDs: Set<Int64>
    var selectedCategoryIDs: Set<Int64>
    var disabledLibraries: Set<String>
    var starredOnly: Bool
    var showHidden: Bool
    var showMissing: Bool
    var folder: FolderFilter?
    var showRecents: Bool
    /// Library Health's "Show": sounds added, or changed, since a moment.
    var addedSince: Date? = nil
    var changedSince: Date? = nil
    /// Since when Library Health counts new and changed sounds (the last time they were marked as seen).
    var healthSince: Date? = nil
    var suggestionFilter: SuggestionKey?
    var playlistID: Int64?
    var kind: SoundKind?
    var room: Room?
    var unclassifiedOnly = false
    /// Only the sounds of one import (Import's history).
    var importID: Int64? = nil
    /// nil when the thesaurus is switched off.
    var thesaurus: Thesaurus?
    /// A "Did you mean" suggestion is wanted when nothing matches.
    var wantsSpellingSuggestion: Bool
    var limit = 1_000_000
}

nonisolated struct RefreshOutput: Sendable {
    /// Present when the catalogue lists were reloaded.
    var catalog: CatalogSnapshot?
    var presets: [FilterPreset]
    var playlists: [PlaylistInfo]
    var hiddenCount: Int
    var missingCount: Int
    var starredCount: Int
    var recentCount: Int
    /// New and changed sounds since `RefreshInput.healthSince`.
    var newSinceSeen: Int
    var changedSinceSeen: Int
    var pendingSuggestionCount: Int
    var rootPaths: [Int64: String]
    /// Where each scanned folder lives (this Mac, an external disk, the network, not reachable).
    var volumes: [Int64: VolumeKind]
    var totalCount: Int

    /// The selections after dropping what no longer exists (a deleted tag, an emptied playlist…).
    var selectedTagIDs: Set<Int64>
    var selectedCategoryIDs: Set<Int64>
    var playlistID: Int64?
    var showHidden: Bool
    var showMissing: Bool

    /// The filters the search used (natural-language search applies the same ones).
    var filters: SearchFilters
    var sounds: [Sound]
    var suggestion: String?
}

nonisolated enum RefreshWork {
    static func run(_ input: RefreshInput, repository: SoundRepository) throws -> RefreshOutput {
        var libraries = input.libraries, tags = input.tags, categories = input.categories
        var catalog: CatalogSnapshot?
        if input.reloadCatalog {
            libraries = try repository.libraries()
            tags = try repository.tags()
            categories = try repository.categories()
            catalog = CatalogSnapshot(
                libraries: libraries, tags: tags, categories: categories,
                tagsBySound: try repository.tagsBySound(), categoriesBySound: try repository.categoriesBySound(),
                kindCounts: try repository.kindCounts(), roomCounts: try repository.roomCounts(),
                folderCounts: try repository.folderCounts(),
                folderEntries: try repository.folderEntries())
        }

        let presets = try repository.presets()
        let playlists = try repository.playlists()
        let hidden = try repository.hiddenCount()
        let missing = try repository.missingCount()
        let recentSince = Date(timeIntervalSinceNow: -7 * 86_400)
        let starred = try repository.starredCount(in: input.room)
        let recent = try repository.addedCount(since: recentSince, in: input.room)
        let newSinceSeen = try input.healthSince.map { try repository.addedCount(since: $0) } ?? 0
        let changedSinceSeen = try input.healthSince.map { try repository.changedCount(since: $0) } ?? 0
        let pending = try repository.pendingSuggestionCount()
        let roots = try repository.roots()
        let volumes = roots.mapValues { VolumeKind.of(path: $0) }

        var playlistID = input.playlistID
        if let id = playlistID, !playlists.contains(where: { $0.id == id }) { playlistID = nil }
        var showHidden = input.showHidden, showMissing = input.showMissing
        if showHidden && hidden == 0 { showHidden = false }
        if showMissing && missing == 0 { showMissing = false }
        let tagIDs = input.selectedTagIDs.intersection(tags.map(\.id))
        let categoryIDs = input.selectedCategoryIDs.intersection(categories.map(\.id))

        let parsed = SearchQuery.parse(input.query, knownLibraries: libraries.map(\.name))
        let filters = SearchFilters(
            tagIDs: tagIDs, categoryIDs: categoryIDs,
            disabledLibraries: input.disabledLibraries, starredOnly: input.starredOnly,
            hiddenOnly: showHidden, missingOnly: showMissing,
            folder: input.folder, addedAfter: input.showRecents ? recentSince : input.addedSince,
            changedAfter: input.changedSince, pendingSuggestion: input.suggestionFilter,
            playlistID: playlistID, kind: input.kind, room: input.room, unclassifiedOnly: input.unclassifiedOnly,
            rules: playlistID.flatMap { id in playlists.first { $0.id == id && $0.smart }?.rules }, importID: input.importID)
        let found = try repository.search(parsed, filters: filters, thesaurus: input.thesaurus, limit: input.limit)
        let total = try repository.totalCount()
        let suggestion = (found.isEmpty && input.wantsSpellingSuggestion) ? try repository.suggestion(for: input.query) : nil

        return RefreshOutput(
            catalog: catalog, presets: presets, playlists: playlists, hiddenCount: hidden, missingCount: missing,
            starredCount: starred, recentCount: recent, newSinceSeen: newSinceSeen, changedSinceSeen: changedSinceSeen,
            pendingSuggestionCount: pending, rootPaths: roots, volumes: volumes, totalCount: total,
            selectedTagIDs: tagIDs, selectedCategoryIDs: categoryIDs, playlistID: playlistID,
            showHidden: showHidden, showMissing: showMissing,
            filters: filters, sounds: found, suggestion: suggestion)
    }
}

/// Runs refreshes on its own connection to the catalogue (SQLite's WAL mode lets it read while the main
/// connection writes), one at a time, off the main thread. A refresh that was replaced by a newer one
/// before its turn is skipped.
actor ListReader {
    private let repository: SoundRepository

    init(url: URL) throws {
        repository = SoundRepository(db: try DatabaseManager(url: url))
    }

    /// Nil when the task was cancelled before it started (a newer refresh replaced it).
    func run(_ input: RefreshInput) throws -> RefreshOutput? {
        if Task.isCancelled { return nil }
        return try RefreshWork.run(input, repository: repository)
    }
}
