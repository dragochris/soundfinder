import AppKit
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// The reference for Find Similar: a library sound or a file dropped from Finder.
/// The sounds Get Info shows: one, or several edited together.
struct InfoTarget: Identifiable {
    let sounds: [Sound]
    var id: [Int64] { sounds.map(\.id) }
}

/// The last step of a progress reported from another thread, so that only real changes reach the interface.
private nonisolated final class ProgressStep: @unchecked Sendable {
    var last = -1
}

struct SimilarSource {
    let title: String
    let vector: [Float]
    /// CLAP's point for the reference, when CLAP is on: the list is then ranked by it.
    var clap: [Float]? = nil
}

/// The track whose compatible tracks are listed: its key and tempo.
struct CompatibleSource {
    let id: Int64
    let title: String
    let music: MusicInfo
}

/// A one-line text question shown as an alert (naming a playlist, tag or preset).
enum TextPrompt: Identifiable {
    case renameTag(Tag)
    case savePreset
    case newPlaylist(addingSoundIDs: [Int64])
    case renamePlaylist(PlaylistInfo)
    case renameFolder(FolderNode, current: String)
    /// Apple Intelligence: a smart list from what the user writes.
    case smartListFromSentence

    var id: String {
        switch self {
        case .renameTag(let tag): return "renameTag-\(tag.id)"
        case .savePreset: return "savePreset"
        case .newPlaylist: return "newPlaylist"
        case .renamePlaylist(let playlist): return "renamePlaylist-\(playlist.id)"
        case .renameFolder(let node, _): return "renameFolder-\(node.id)"
        case .smartListFromSentence: return "smartListFromSentence"
        }
    }

    var title: LocalizedStringKey {
        switch self {
        case .renameTag: return "Rename Tag"
        case .savePreset: return "Save Filter Preset"
        case .newPlaylist: return "New List"
        case .renamePlaylist: return "Rename List"
        case .renameFolder: return "Rename Folder"
        case .smartListFromSentence: return "New Smart List from a Sentence"
        }
    }

    var confirmTitle: LocalizedStringKey {
        switch self {
        case .renameTag, .renamePlaylist, .renameFolder: return "Rename"
        case .savePreset: return "Save"
        case .newPlaylist: return "Create"
        case .smartListFromSentence: return "Make the Rules"
        }
    }

    var message: LocalizedStringKey? {
        switch self {
        case .savePreset:
            return "Saves the ticked libraries, tag and category filters and the Starred switch."
        case .newPlaylist(let ids) where !ids.isEmpty:
            return "The selected sounds will be added to it."
        case .renameTag:
            return "Use “/” to put it inside another tag, as in “Ambience/Rain”. Tags inside it move along."
        case .renameFolder:
            return "Only SoundFinder shows this name; the folder on disk keeps its own. Leave it empty to go back to it."
        case .smartListFromSentence:
            return "Say which sounds, in your own words (“house tracks between 120 and 126 BPM in A minor”). Apple Intelligence makes the rules on this Mac; you see them before the list is saved."
        default:
            return nil
        }
    }

    var initialText: String {
        switch self {
        case .renameTag(let tag): return tag.name
        case .renamePlaylist(let playlist): return playlist.name
        case .renameFolder(_, let current): return current
        default: return ""
        }
    }
}

/// UI state for the library: search text, filters, results and scan progress.
@Observable
final class LibraryViewModel {
    var query = ""
    private(set) var sounds: [Sound] = []
    private(set) var totalCount = 0
    private(set) var isScanning = false
    var errorMessage: String? {
        didSet {
            // Every error shown also goes to the log (Window ▸ Log), so it can be found later.
            if let errorMessage, errorMessage != oldValue {
                _ = try? repository?.log("error", errorMessage, isError: true)
            }
        }
    }

    /// A corrected query offered when a search finds nothing ("Did you mean…").
    private(set) var suggestion: String?
    private(set) var recentSearches: [String] = []

    // Libraries, tags and categories
    private(set) var libraries: [LibraryInfo] = []
    private(set) var disabledLibraries: Set<String> = []
    private(set) var starredOnly = false
    private(set) var tags: [Tag] = []
    private(set) var categories: [SoundCategory] = []
    private(set) var tagsBySound: [Int64: [Tag]] = [:]
    private(set) var categoriesBySound: [Int64: [SoundCategory]] = [:]
    private(set) var selectedTagIDs: Set<Int64> = []
    private(set) var selectedCategoryIDs: Set<Int64> = []
    private(set) var presets: [FilterPreset] = []
    private(set) var playlists: [PlaylistInfo] = []
    private(set) var selectedPlaylistID: Int64?
    private(set) var showHidden = false
    private(set) var hiddenCount = 0
    /// Lists only sounds whose file is no longer where it was (see `Sound.missing`).
    private(set) var showMissing = false
    private(set) var missingCount = 0
    private(set) var starredCount = 0
    /// Library Health: new and changed sounds since the changes were last marked as seen.
    private(set) var newSinceSeen = 0
    private(set) var changedSinceSeen = 0
    /// What the last check of every folder found (at launch, or Rescan).
    private(set) var lastCheck: LibraryCheck?
    /// Library Health's "Show": only the sounds added, or changed, since the changes were last seen.
    private(set) var changeFilter: ChangeFilter?
    /// Library Health is shown, as a page of Import.
    var isShowingHealth = false {
        didSet { if isShowingHealth { isShowingBench = false; isShowingReview = false; enterImport() } }
    }
    /// The websites under Online in the sidebar (Freesound is always first).
    var onlineLibraries: [OnlineLibrary] = OnlineLibraries.load()
    /// The online library shown instead of the sound list.
    var onlineLibrary: OnlineLibrary?
    /// Adding an online library, or changing one (its name and address).
    var editingOnlineLibrary: OnlineLibrary?
    var isShowingFreesoundSettings = false
    var isConnectingSharedLibrary = false
    /// The bench (sounds to look at before keeping them) is shown instead of the list, as a page of Import.
    var isShowingBench = false {
        didSet { if isShowingBench { isShowingReview = false; isShowingHealth = false; enterImport() } }
    }
    var benchEntries: [BenchEntry] = []
    /// Sounds on the bench not decided yet (the sidebar's counter).
    var benchCount = 0
    /// What the check found in each bench sound, once looked at.
    var benchChecks: [Int64: BenchCheck] = [:]
    var benchRegions: [Int64: [SoundRegion]] = [:]
    var isPrintingBench = false
    /// A crash report to show (after a crash, or from the Help menu).
    var crashReport: URL?
    /// What this catalogue shares with friends, and the server that answers them while the app is open.
    var shareSettings = ShareSettings()
    /// Why sharing is not working (the port is taken…), nil when it is fine or off.
    var shareProblem: String?
    @ObservationIgnored let shareServer = ShareServer()
    /// What a search for missing files found, waiting to be confirmed.
    var missingSearch: MissingSearch?
    /// The same Music track in several files, best copy first; nil while the window is closed.
    var duplicates: [[Sound]]?
    private(set) var isFindingDuplicates = false
    /// Sounds added in the last week (what Recently Added shows).
    private(set) var recentCount = 0
    /// Only the sounds inside one folder (chosen from the path bar).
    private(set) var folderFilter: FolderFilter?
    /// Only sounds added in the last week.
    private(set) var showRecents = false
    /// Path of every scanned folder by id, for the path bar.
    private(set) var rootPaths: [Int64: String] = [:]
    /// Audio applications found on this Mac (for "Open in").
    private(set) var dawApps: [DAWApp] = []

    // Find Similar and background audio analysis
    private(set) var similarSource: SimilarSource?
    /// Only the tracks that mix with this one, best first.
    private(set) var compatibleSource: CompatibleSource?
    /// Apple Intelligence is working on an answer.
    private(set) var isThinking = false
    /// Search words Apple Intelligence made for each natural-language query.
    private(set) var interpretations: [String: [String]] = [:]
    /// Match percentage (0...100) of each sound against the Find Similar reference.
    private(set) var similarityScores: [Int64: Int] = [:]
    private(set) var isAnalyzing = false
    /// The user paused the background analysis; it carries on from where it was when resumed.
    private(set) var isAnalysisPaused = false
    /// Set when a folder was chosen: the import sheet shows it.
    var importPlan: ImportPlan?
    /// Import's history: the sounds of one import are listed.
    private(set) var importFilter: SoundRepository.ImportRecord?
    /// Cards and sticks connected with audio the library does not have yet, offered on Import's desk.
    private(set) var newVolumes: [RemovableAudio.Found] = []
    private(set) var isPreparingImport = false
    private(set) var isEmbedding = false
    /// The jobs running now (scanning, analysing…), oldest first, and the last one to finish: the status bar
    /// shows the newest running one with its progress, and for a while how long the last one took.
    private(set) var activities: [Activity] = []
    private(set) var lastActivity: Activity?
    @ObservationIgnored private var lastActivityTimer: Task<Void, Never>?
    /// Set to ask the user for a name; the app shows one alert for whichever prompt is set.
    var prompt: TextPrompt?
    /// The sound whose metadata editor is open.
    /// Get Info is open for these sounds.
    var editingInfo: InfoTarget?
    /// Set to ask "Remove Missing Files?"; the app shows one confirmation for it.
    var isConfirmingRemoveMissing = false
    /// Proposals waiting for a decision, and whether their window is open.
    private(set) var pendingSuggestionCount = 0
    /// Review is shown, as a page of Import.
    var isShowingReview = false {
        didSet { if isShowingReview { isShowingBench = false; isShowingHealth = false; enterImport() } }
    }
    /// Only the sounds a group of proposals is about.
    private(set) var suggestionFilter: SuggestionKey?
    /// The last change that can be undone, for the Edit menu.
    private(set) var undoableSummary: String?
    /// Bumped on every logged operation, so the Log window reloads.
    private(set) var logVersion = 0
    /// The catalogue file that is open.
    private(set) var catalogueURL: URL?
    /// The sound the main window's player shows (the only one selected), for the mini player.
    var focusedSoundID: Int64?
    /// Selects the sound `offset` rows away from the given one (or from the selection) in the list as it is
    /// shown, and returns it. Set by the list; used by the mini player's previous and next.
    @ObservationIgnored var stepSelection: ((_ from: Int64?, _ offset: Int) -> Sound?)?

    /// Only sounds of this type (the type items of the sidebar).
    private(set) var kindFilter: SoundKind?
    /// The room the window shows (see `Room`), remembered for the next launch.
    private(set) var room: Room = Prefs.startRoom
    /// The All switch: every room's sounds instead of this room's.
    private(set) var showsAllRooms = false
    /// Import ▸ To Classify: only the sounds with no type yet.
    private(set) var unclassifiedOnly = false
    /// Visible sounds in each room (`Room.rawValue`; '' = no type yet).
    private(set) var roomCounts: [String: Int] = [:]
    /// The rooms the bar leaves out.
    private(set) var hiddenRooms: Set<Room> = Prefs.roomsHidden
    @ObservationIgnored private var isProposingRoles = false
    @ObservationIgnored private var isProposingInstruments = false
    /// Visible sounds of each type ('' = not classified).
    private(set) var kindCounts: [String: Int] = [:]
    /// Visible sounds directly in each folder, and what the user gave folders (type, name, icon).
    private(set) var folderCounts: [FolderCount] = [] {
        didSet { rebuildFolderTrees() }
    }
    /// The sidebar's folder trees, one per scanned folder, in the order they were added. Built when the counts
    /// or the folders change, not each time the sidebar is drawn.
    private(set) var folderTrees: [FolderNode] = []
    private(set) var folderEntries: [FolderEntry] = []
    /// Where each scanned folder lives.
    private(set) var volumes: [Int64: VolumeKind] = [:]
    /// Narrowing picked in the filter bar, applied to the search results in memory.
    private(set) var facetSelection = FacetSelection()
    /// Values of each facet among the results, with how many sounds have each; filled while the bar is shown.
    private(set) var facetCounts: [Facet: [FacetCount]] = [:]
    /// The list open in the editor (name and rules; a new one has no id).
    var editingList: ListDraft?
    /// Sounds about to be exported (the export sheet is open).
    var exportRequest: ExportRequest?
    /// The quick tag sheet is open (⌘T in the list), for these sounds.
    var taggingSounds: [Sound]?
    /// The rename sheet is open, for these sounds.
    var renamingSounds: [Sound]?
    /// The mixdown and binaural sheet is open, for this sound.
    var spatialSound: Sound?
    /// The stems sheet is open, for this sound.
    var stemsSound: Sound?
    /// The edit sheet is open, for this sound.
    var editingSound: Sound?
    /// Changes when an edit is saved or undone, so the player reloads what it shows.
    var editRevision = 0
    /// The results before the filter bar's facets narrow them; nil while no facet is picked (then `sounds` is it).
    @ObservationIgnored private var unfacetedSounds: [Sound]?
    @ObservationIgnored private var facetTask: Task<Void, Never>?
    /// Where each listed sound is in `sounds`, so a selection is found without scanning 100 000 rows.
    @ObservationIgnored private(set) var soundIndex: [Int64: Int] = [:]
    /// Changes whenever the list, or what its cells show (tags, categories, scores), changed.
    private(set) var listRevision = 0
    /// Changes when sounds already listed were edited in place (the list itself is the same).
    private(set) var patchRevision = 0
    /// A refresh is running on the reader thread.
    private(set) var isRefreshing = false
    @ObservationIgnored private var reader: ListReader?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var catalogRevision = 0
    /// The filter bar asks for counts only while it is visible.
    /// The filter bar and Club's browser each count themselves in while they are shown.
    @ObservationIgnored var facetCountWatchers = 0 { didSet { if facetCountWatchers > 0 && oldValue == 0 { updateFacetCounts() } } }
    private var wantsFacetCounts: Bool { facetCountWatchers > 0 }

    @ObservationIgnored private(set) var repository: SoundRepository?
    @ObservationIgnored private var indexer: LibraryIndexer?
    @ObservationIgnored private let thesaurus: Thesaurus?
    @ObservationIgnored private var similarityIndex: SimilarityIndex?
    @ObservationIgnored private var textEmbedder: TextEmbedder?
    @ObservationIgnored private var embeddingIndex: [TextEmbedder.Language: [NaturalLanguageRanker.Document]] = [:]
    /// CLAP (Clap.swift): the models while in use (released after 5 minutes without), every sound's point (read on a
    /// background connection when first needed), the points of recent descriptions.
    @ObservationIgnored private var clapEngine: ClapEngine?
    @ObservationIgnored private var clapIdle: Task<Void, Never>?
    @ObservationIgnored private var clapIndex: ClapIndex?
    @ObservationIgnored private var clapIndexTask: Task<Void, Never>?
    @ObservationIgnored private var clapQueries: [String: [Float]] = [:]
    @ObservationIgnored private var clapQueriesPending: Set<String> = []
    @ObservationIgnored private var clapDownload: Task<Void, Never>?
    /// 0...1 while CLAP's models are downloading.
    private(set) var clapDownloadProgress: Double?

    init() {
        thesaurus = Bundle.main.url(forResource: "thesaurus", withExtension: "json").flatMap(Thesaurus.init(url:))
        dawApps = DAWLauncher.installed()
        ProcessedFiles.removeOldFiles()
        AppPaths.migrateLegacyDefaults()
        let defaults = UserDefaults.standard
        recentSearches = defaults.stringArray(forKey: Prefs.recentSearches) ?? []
        do {
            try connect(to: try AppPaths.catalogueURL())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Catalogues

    private func connect(to url: URL) throws {
        let repository = SoundRepository(db: try DatabaseManager(url: url))
        self.repository = repository
        // Its own connection: searching a big library must not stall the main thread (a failure falls back to it).
        reader = try? ListReader(url: url)
        indexer = LibraryIndexer(repository: repository)
        AudioPlayer.shared.mixdowns = (try? repository.mixdowns()) ?? [:]
        AudioPlayer.shared.edits = (try? repository.edits()) ?? [:]
        catalogueURL = url
        loadSharing()
        loadBench()
        proposeRoles()
        AudioPlayer.shared.followsProjectKey = room == .studio
        // Library keys are "<root id>|<name>", which only mean something inside one catalogue.
        disabledLibraries = Set(UserDefaults.standard.stringArray(forKey: disabledLibrariesKey) ?? [])
        similarityIndex = nil
        embeddingIndex = [:]
        clapIndex = nil
        trackInfoTask?.cancel()   // it was asking for the other catalogue
        startWatchingVolumes()
        markCatalogChanged()
        refresh()
        updateWatcher()
    }

    /// Where the switched-off libraries of the open catalogue are remembered: the default catalogue keeps
    /// the original key, every other catalogue (and a throw-away one) has its own.
    private var disabledLibrariesKey: String {
        guard let catalogueURL else { return Prefs.disabledLibraries }
        let isTestFolder = !(ProcessInfo.processInfo.environment["SOUNDFINDER_DATA_DIR"] ?? "").isEmpty
        if !isTestFolder, catalogueURL == (try? AppPaths.databaseURL()) { return Prefs.disabledLibraries }
        return Prefs.disabledLibraries + "|" + catalogueURL.path
    }

    /// "Library" for the default catalogue, else the catalogue file's name.
    var catalogueName: String {
        guard let catalogueURL else { return "Library" }
        if catalogueURL.standardizedFileURL == (try? AppPaths.databaseURL())?.standardizedFileURL { return "Library" }
        return catalogueURL.deletingPathExtension().lastPathComponent
    }

    var recentCatalogues: [URL] { AppPaths.recentCatalogues.filter { $0 != catalogueURL } }

    /// Closes the current catalogue and opens `url` (created when it does not exist yet).
    func openCatalogue(_ url: URL) {
        guard url != catalogueURL else { return }
        AudioPlayer.shared.stop()
        PlayerDisplay.shared.clear()
        query = ""
        clearFilters()
        do {
            try connect(to: url)
            AppPaths.rememberCatalogue(url)
            record("catalogue", "Opened catalogue “\(catalogueName)”")
        } catch {
            errorMessage = String(localized: "Could not open the catalogue: \(error.localizedDescription)")
        }
        Task { await rescanAll(requested: false) }
    }

    func openDefaultCatalogue() {
        if let url = try? AppPaths.databaseURL() { openCatalogue(url) }
    }

    /// File ▸ New Catalogue…: an empty catalogue in a file the user names.
    func newCatalogue() {
        let panel = NSSavePanel()
        panel.title = "New Catalogue"
        panel.prompt = "Create"
        panel.nameFieldStringValue = "Sounds.sfcatalog"
        panel.allowedContentTypes = [Self.catalogueType]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? FileManager.default.removeItem(at: url)
        openCatalogue(url)
    }

    /// File ▸ Open Catalogue…
    func chooseCatalogue() {
        let panel = NSOpenPanel()
        panel.title = "Open Catalogue"
        panel.allowedContentTypes = [Self.catalogueType, .database]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openCatalogue(url)
    }

    static let catalogueType = UTType(filenameExtension: "sfcatalog", conformingTo: .database) ?? .database

    // MARK: - Log and undo

    /// Writes an operation to the log; with `undo` it can be reversed from the Edit menu or the Log window.
    func record(_ kind: String, _ summary: String, undo: UndoAction? = nil) {
        _ = try? repository?.log(kind, summary, undo: undo)
        logVersion += 1
        undoableSummary = (try? repository?.lastUndoableOperation())??.summary
    }

    func operations(errorsOnly: Bool) -> [OperationEntry] {
        (try? repository?.operations(errorsOnly: errorsOnly)) ?? []
    }

    /// Edit ▸ Undo: reverses the most recent operation that can be.
    func undoLast() {
        guard let repository, let last = try? repository.lastUndoableOperation() else { return }
        undo(last)
    }

    func undo(_ entry: OperationEntry) {
        guard let repository else { return }
        perform {
            if try repository.undoOperation(entry.id) {
                _ = try repository.log("undo", "Undone: \(entry.summary)")
            }
        }
        // an undone edit: the player follows what the catalogue says now
        AudioPlayer.shared.edits = (try? repository.edits()) ?? [:]
        editRevision &+= 1
        logVersion += 1
        undoableSummary = (try? repository.lastUndoableOperation())?.summary
        markCatalogChanged()
        refresh()
    }

    func clearLog() {
        perform { try repository?.clearLog() }
        logVersion += 1
        undoableSummary = nil
    }

    func logText() -> String { (try? repository?.logText()) ?? "" }

    // MARK: - Suggestions

    /// Accepts or rejects the pending proposals of one sound (the tag popover).
    func decide(suggestionIDs ids: [Int64], accept: Bool) {
        guard let repository, !ids.isEmpty else { return }
        perform {
            let undo = try repository.decide(suggestionIDs: ids, accept: accept)
            record("suggestion", "\(accept ? "Accepted" : "Rejected") \(ids.count) proposal(s)", undo: undo)
        }
        proposeRoles()
        markCatalogChanged()
        refresh()
    }

    func pendingSuggestions(for sound: Sound) -> [(id: Int64, field: SuggestionField, value: String, confidence: Double)] {
        (try? repository?.pendingSuggestions(for: sound.id)) ?? []
    }

    /// "Music" rather than "music" for a type, "Track (Club)" for a role; tags and categories as they are.
    static func displayValue(_ field: SuggestionField, _ value: String) -> String {
        switch field {
        case .kind: return SoundKind(rawValue: value)?.title ?? value
        case .role: return MusicRole(rawValue: value).map { "\($0.title) (\($0 == .track ? Room.club.title : Room.studio.title))" } ?? value
        case .instrument: return Instrument(rawValue: value)?.title ?? value
        case .tag, .category, .genre, .year, .album: return value
        case .cover: return String(localized: "Album cover")
        }
    }

    // MARK: - Review

    func reviewBlocks(below threshold: Double) -> [ReviewBlock] {
        (try? repository?.reviewBlocks(below: threshold)) ?? []
    }

    func confidentCount(atLeast threshold: Double) -> Int {
        (try? repository?.confidentSuggestionIDs(atLeast: threshold).count) ?? 0
    }

    /// Opening Review: the types marked to review become proposals to keep or change.
    func prepareReview() {
        perform { try repository?.prepareReview() }
        pendingSuggestionCount = (try? repository?.pendingSuggestionCount()) ?? pendingSuggestionCount
    }

    /// Accepts every proposal at or above `threshold`, in one undoable step.
    func confirmConfident(atLeast threshold: Double) {
        guard let repository else { return }
        perform {
            let ids = try repository.confidentSuggestionIDs(atLeast: threshold)
            guard !ids.isEmpty else { return }
            let undo = try repository.decide(suggestionIDs: ids, accept: true)
            record("review", "Confirmed \(ids.count) proposals at least \(Int(threshold * 100))% sure", undo: undo)
        }
        reviewChanged()
    }

    /// Accepts or rejects a block, and remembers it for that folder or prefix.
    func decide(_ block: ReviewBlock, accept: Bool) {
        guard let repository else { return }
        perform {
            let undo = try repository.decide(suggestionIDs: block.suggestionIDs, accept: accept)
            try repository.saveRule(block.field, scope: block.scope, value: block.value, accepted: accept)
            if !accept, block.field == .role, let role = MusicRole(rawValue: block.value) {
                record("review", "\(role.other.title) instead of \(Self.describe(block)) for \(block.count) sounds", undo: undo)
            } else {
                record("review", "\(accept ? "Accepted" : "Rejected") \(Self.describe(block)) for \(block.count) sounds", undo: undo)
            }
        }
        reviewChanged()
    }

    /// The block's sounds get another type than the one proposed (the proposal is rejected).
    func change(_ block: ReviewBlock, to kind: SoundKind) {
        guard let repository, block.field == .kind else { return }
        perform {
            let rejected = try repository.decide(suggestionIDs: block.suggestionIDs, accept: false)
            let typed = try repository.setKind(kind, soundIDs: block.soundIDs)
            try repository.saveRule(.kind, scope: block.scope, value: block.value, accepted: false)
            try repository.saveRule(.kind, scope: block.scope, value: kind.rawValue, accepted: true)
            record("review", "Type \(kind.title) instead of \(Self.describe(block)) for \(block.count) sounds",
                   undo: .group([typed, rejected]))
        }
        reviewChanged()
    }

    /// Accepts the block and gives the same value to the other sounds of its folder or prefix (not to a sound
    /// that has a type of its own, nor where the same proposal was said no to before).
    func applyToSimilar(_ block: ReviewBlock) {
        guard let repository else { return }
        perform {
            let similar = try repository.soundIDs(in: block.scope)
            try repository.addSuggestions(similar.map {
                NewSuggestion(soundID: $0, field: block.field, value: block.value, confidence: 1, source: "similar",
                              sourceVersion: SuggestionEngine.version)
            })
            let ids = Set(block.suggestionIDs).union(try repository.pendingSuggestionIDs(field: block.field, value: block.value, soundIDs: similar))
            let undo = try repository.decide(suggestionIDs: Array(ids), accept: true)
            try repository.saveRule(block.field, scope: block.scope, value: block.value, accepted: true)
            record("review", "Accepted \(Self.describe(block)) for \(ids.count) sounds, the similar ones included", undo: undo)
        }
        reviewChanged()
    }

    /// "Type = Music in Drums/Loops", "Category ESM for ESM_".
    static func describe(_ block: ReviewBlock) -> String {
        let place: String
        switch block.scope {
        case .folder(_, let path): place = path.isEmpty ? "the scanned folder" : path
        case .prefix(let code): place = code + "_"
        }
        return "\(block.field.title) “\(displayValue(block.field, block.value))” in \(place)"
    }

    /// Lists the sounds with this proposal (in the block's folder, for a folder block).
    func showReviewBlock(_ block: ReviewBlock) {
        suggestionFilter = SuggestionKey(field: block.field, value: block.value)
        if case .folder(let rootID, let path) = block.scope { folderFilter = FolderFilter(rootID: rootID, path: path) }
        isShowingReview = false
        refresh()
    }

    private func reviewChanged() {
        proposeRoles()
        pendingSuggestionCount = (try? repository?.pendingSuggestionCount()) ?? pendingSuggestionCount
        markCatalogChanged()
        refresh()
    }

    func clearSuggestionFilter() {
        suggestionFilter = nil
        refresh()
    }

    // MARK: - Long jobs

    @discardableResult
    func beginActivity(_ kind: Activity.Kind, title: String, detail: String? = nil, unit: String, total: Int? = nil) -> UUID {
        lastActivityTimer?.cancel()
        lastActivity = nil
        let activity = Activity(kind: kind, title: title, detail: detail, unit: unit, total: total)
        activities.append(activity)
        return activity.id
    }

    func advanceActivity(_ id: UUID, done: Int, total: Int? = nil) {
        guard let position = activities.firstIndex(where: { $0.id == id }) else { return }
        activities[position].done = done
        if let total { activities[position].total = total }
    }

    func finishActivity(_ id: UUID, summary: String) {
        guard let position = activities.firstIndex(where: { $0.id == id }) else { return }
        var finished = activities.remove(at: position)
        finished.finished = Date()
        finished.summary = summary
        guard activities.isEmpty else { return }   // another job still runs: that is what the bar shows
        lastActivity = finished
        lastActivityTimer?.cancel()
        lastActivityTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.lastActivity = nil
        }
    }

    // MARK: - Analysis control

    func pauseAnalysis() { isAnalysisPaused = true }

    func resumeAnalysis() {
        isAnalysisPaused = false
        Task { await analyzePending() }
    }

    /// "Analyze Now" on a selection: analyses these sounds whatever the automation settings say.
    func analyze(_ sounds: [Sound]) async {
        guard let repository else { return }
        let items = sounds.filter { !$0.missing && !CloudFiles.isOnlineOnly($0.path) }.map {
            SoundRepository.PendingAnalysis(
                id: $0.id, path: $0.path, modified: $0.modified.timeIntervalSince1970, fingerprint: $0.fingerprint)
        }
        guard !items.isEmpty else { return }
        let activity = beginActivity(.analysis, title: String(localized: "Analyzing audio"), unit: String(localized: "sounds"), total: items.count)
        let results = await SoundAnalyzer.analyze(items, requested: true)
        perform { try repository.saveAnalysis(results) }
        similarityIndex = nil
        markCatalogChanged()
        refresh()
        record("analysis", "Analyzed \(Self.describe(sounds))")
        finishActivity(activity, summary: String(localized: "Analyzed \(ListText.count(items.count)) sounds"))
    }

    // MARK: - Import

    /// A folder was chosen: build the import sheet (names and file headers only, no audio is analysed).
    func prepareImport(_ url: URL) async {
        await prepareImport([url])
    }

    /// Folders or files were chosen or dropped. One folder is imported as a folder; anything else as loose files
    /// (the folders among them opened up), which are copied or moved into a library folder.
    func prepareImport(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        isPreparingImport = true
        defer { isPreparingImport = false }
        let known = (try? repository?.fingerprints()) ?? []
        let roots = (try? repository?.rootPaths()) ?? []
        var isDirectory: ObjCBool = false
        var plan: ImportPlan
        if urls.count == 1, FileManager.default.fileExists(atPath: urls[0].path, isDirectory: &isDirectory), isDirectory.boolValue {
            plan = await ImportPlan.make(url: urls[0], analyze: Prefs.isEnabled(.analysis), watch: Prefs.isEnabled(.watchFolder),
                                         knownFingerprints: known, roots: roots)
        } else {
            let files = await Task.detached(priority: .userInitiated) { Self.audioFiles(in: urls) }.value
            let parent = Self.commonFolder(of: files) ?? urls[0].deletingLastPathComponent()
            plan = await ImportPlan.make(url: parent, files: files, analyze: Prefs.isEnabled(.analysis), watch: false,
                                         knownFingerprints: known, roots: roots)
        }
        if !plan.canStayInPlace {
            // loose files go into a library folder: the first one to begin with, changed in the sheet
            plan.destination = .copy(URL(fileURLWithPath: roots.first ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0].path))
        }
        // the preview takes Import's desk until it is confirmed or cancelled
        if room != .importing { enter(.importing) } else { showImportDesk() }
        importPlan = plan
    }

    /// The audio files among `urls`, folders opened up.
    nonisolated static func audioFiles(in urls: [URL]) -> [URL] {
        var found: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
                while let item = enumerator?.nextObject() as? URL {
                    if LibraryScanner.supportedExtensions.contains(item.pathExtension.lowercased()) { found.append(item) }
                }
            } else if LibraryScanner.supportedExtensions.contains(url.pathExtension.lowercased()) {
                found.append(url)
            }
        }
        return found
    }

    nonisolated static func commonFolder(of files: [URL]) -> URL? {
        guard var parts = files.first?.deletingLastPathComponent().pathComponents else { return nil }
        for file in files.dropFirst() {
            let other = file.deletingLastPathComponent().pathComponents
            parts = Array(zip(parts, other).prefix { $0 == $1 }.map(\.0))
        }
        return parts.isEmpty ? nil : URL(fileURLWithPath: NSString.path(withComponents: parts))
    }

    /// Imports as the sheet says: copies or moves the files when asked (never over a file already there), catalogues
    /// them, sets the types chosen, gives every imported sound the tags and recording details written in the sheet,
    /// leaves out what is already in the library, and files proposals for the rest.
    func performImport(_ plan: ImportPlan) async {
        importPlan = nil
        guard let repository else { return }
        let started = Date()
        let skipped = plan.skipDuplicates ? Set(plan.duplicates) : []
        var placed: [URL] = []
        if let destination = plan.destination.folder {
            let moving: Bool
            if case .move = plan.destination { moving = true } else { moving = false }
            let wanted = plan.audio.filter { !skipped.contains($0) }
            let activity = beginActivity(.export, title: moving ? String(localized: "Moving") : String(localized: "Copying"),
                                         detail: destination.lastPathComponent, unit: String(localized: "files"), total: wanted.count)
            let outcome = await Task.detached(priority: .userInitiated) { plan.place(wanted, moving: moving) }.value
            placed = outcome.placed
            for failure in outcome.failed { record("error", String(localized: "Could not import “\(failure)”")) }
            finishActivity(activity, summary: moving ? String(localized: "Moved \(placed.count) files into “\(destination.lastPathComponent)”")
                                                     : String(localized: "Copied \(placed.count) files into “\(destination.lastPathComponent)”"))
            if !outcome.failed.isEmpty {
                errorMessage = String(localized: "\(outcome.failed.count) files could not be imported. See the log for which ones.")
            }
        }

        let folder = plan.importedFolder
        do {
            // inside a library folder already: that one is checked again; otherwise the folder becomes one
            let roots = try repository.libraryRoots()
            let existing = roots.first { LibraryPath.isInside(folder.path, root: $0.path) || LibraryPath.normalized($0.path) == LibraryPath.normalized(folder.path) }
            let rootPath = existing?.path ?? folder.path
            let rootID = try repository.rootID(for: rootPath)
            if existing == nil {
                var settings = FolderSettings()
                settings.overrides[.analysis] = plan.analyze == Prefs.isEnabled(.analysis) ? nil : plan.analyze
                settings.overrides[.watchFolder] = plan.watch == Prefs.isEnabled(.watchFolder) ? nil : plan.watch
                try repository.setFolderSettings(settings, for: rootID)
            }
            await scan([rootPath], suggest: false)

            // the imported sounds
            let ids: [Int64]
            if plan.files != nil {
                ids = try repository.soundIDs(paths: (plan.destination.folder == nil ? plan.audio : placed).map(\.path))
            } else {
                ids = try repository.soundIDs(inside: folder.path)
            }
            let imported = try repository.search(SearchQuery(), filters: { var f = SearchFilters(); f.soundIDs = Set(ids); return f }(), limit: ids.count + 1)

            var skipKind: [String] = []
            if plan.files != nil {
                // loose files: the type goes on the sounds, not on the folder they went into
                if case .kind(let kind) = plan.folders.first?.choice { setKind(kind, for: imported) }
                if plan.folders.first?.choice != .later { skipKind = [""] }
            } else {
                let base = ImportPlan.relative(folder.path, to: rootPath)
                for part in plan.folders {
                    let path = [base, part.path].filter { !$0.isEmpty }.joined(separator: "/")
                    switch part.choice {
                    case .kind(let kind):
                        // The folder gets the type; its sounds, and the ones added later, inherit it.
                        let undo = try repository.setFolderKind(kind, rootID: rootID, path: path)
                        record("kind", "Type \(kind.title) for the folder \(part.name)", undo: undo)
                        skipKind.append(path)
                    case .none:
                        skipKind.append(path)
                    case .later:
                        break
                    }
                }
            }
            for tag in plan.tags.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !tag.isEmpty {
                for id in ids { try repository.addTag(named: tag, to: id) }
            }
            try repository.fillRecordingInfo(source: plan.source, microphone: plan.microphone, location: plan.location,
                                             licence: plan.licence, soundIDs: ids)
            // catalogued where they are: what is already in the library is left out (hidden, files untouched)
            if plan.destination == .inPlace, !skipped.isEmpty {
                let twins = try repository.soundIDs(paths: skipped.map(\.path))
                try repository.setHidden(true, soundIDs: twins)
            }
            record("import", String(localized: "Imported \(ids.count) sounds from “\(plan.title)”"))
            try repository.recordImport(title: plan.title, source: plan.url.path, soundIDs: ids)
            if plan.review {
                let twins = Set(try repository.soundIDs(paths: skipped.map(\.path)))
                sendToBench(ids.filter { !twins.contains($0) })
            }
            await suggest(rootID: rootID, since: started, skippingKindIn: skipKind)
        } catch {
            errorMessage = error.localizedDescription
        }
        updateWatcher()
        markCatalogChanged()
        refresh()
        await recheckVolumes()
        await analyzePending()
        await embedPending()
    }

    // MARK: - Cards and sticks

    @ObservationIgnored private var watchingVolumes = false

    /// Looks at the cards and sticks connected now, and at each one connected later.
    func startWatchingVolumes() {
        guard !watchingVolumes else { return }
        watchingVolumes = true
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            guard let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in await self?.checkVolume(volume) }
        }
        center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] note in
            guard let volume = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            Task { @MainActor in self?.newVolumes.removeAll { $0.volume.standardizedFileURL == volume.standardizedFileURL } }
        }
        Task {
            for volume in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [] {
                await checkVolume(volume)
            }
        }
    }

    /// A card or stick with audio the library does not have yet goes on Import's desk.
    private func checkVolume(_ volume: URL) async {
        guard let repository, RemovableAudio.isRemovable(volume),
              !RemovableAudio.holdsLibrary(volume, roots: (try? repository.rootPaths()) ?? []),
              let known = try? repository.knownFileKeys() else { return }
        let files = await Task.detached(priority: .utility) { RemovableAudio.newAudio(in: volume, known: known) }.value
        newVolumes.removeAll { $0.volume == volume }
        guard !files.isEmpty else { return }
        let name = (try? volume.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName) ?? volume.lastPathComponent
        newVolumes.append(RemovableAudio.Found(volume: volume, name: name ?? volume.lastPathComponent, files: files))
    }

    /// After an import: what came in from a card is no longer new.
    private func recheckVolumes() async {
        for found in newVolumes { await checkVolume(found.volume) }
    }

    /// Import's desk: the new audio of a card or stick goes to the import preview.
    func importVolume(_ found: RemovableAudio.Found) async {
        await prepareImport(found.files)
    }

    /// Not offered again until it is connected again.
    func ignoreVolume(_ found: RemovableAudio.Found) {
        newVolumes.removeAll { $0.id == found.id }
    }

    /// Makes the name-based proposals that are switched on for a folder (for its sounds added since
    /// `since`, or all of them), and files them in Suggestions.
    func suggest(rootID: Int64, since: Date?, skippingKindIn skipped: [String] = []) async {
        guard let repository else { return }
        proposeRoles()
        do {
            let kinds = try repository.isEnabled(.suggestKind, rootID: rootID)
            let tags = try repository.isEnabled(.suggestTags, rootID: rootID)
            let categories = try repository.isEnabled(.suggestCategories, rootID: rootID)
            guard kinds || tags || categories else { return }
            let items = try repository.suggestionItems(rootID: rootID, since: since)
            guard !items.isEmpty else { return }
            let ucs = UCSCategories.entries
            let rules = try repository.reviewRules()
            var fields = Set<SuggestionField>()
            if kinds { fields.insert(.kind) }
            if tags { fields.insert(.tag) }
            if categories { fields.insert(.category) }
            let proposals = await Task.detached(priority: .utility) {
                SuggestionEngine.applying(
                    rules, to: SuggestionEngine.proposals(for: items, kinds: kinds, tags: tags, categories: categories, ucs: ucs),
                    items: items, rootID: rootID, fields: fields)
            }.value
            let byID = Dictionary(items.map { ($0.soundID, $0) }, uniquingKeysWith: { first, _ in first })
            let kept = skipped.isEmpty ? proposals : proposals.filter { proposal in
                guard proposal.field == .kind, let item = byID[proposal.soundID] else { return true }
                return !skipped.contains { $0.isEmpty ? item.folders.isEmpty : (item.folders == $0 || item.folders.hasPrefix($0 + "/")) }
            }
            let added = try repository.addSuggestions(kept)
            if added > 0 {
                let name = (rootPaths[rootID] as NSString?)?.lastPathComponent ?? "a folder"
                record("suggestion", "\(added) new suggestions for \(name)")
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        pendingSuggestionCount = (try? repository.pendingSuggestionCount()) ?? pendingSuggestionCount
    }

    /// "Look for suggestions": every folder, every sound (proposals already decided are not made again).
    func suggestEverywhere() async {
        guard let repository, let roots = try? repository.libraryRoots() else { return }
        for root in roots { await suggest(rootID: root.id, since: nil) }
        refresh()
    }

    // MARK: - Watched folders

    @ObservationIgnored private lazy var watcher = FolderWatcher { [weak self] roots in
        guard let self else { return }
        Task { await self.watchedFoldersChanged(roots) }
    }

    /// Watches the folders whose "Watch the folder" automation is on.
    func updateWatcher() {
        let roots = libraryRoots().filter {
            ((try? repository?.isEnabled(.watchFolder, rootID: $0.id)) ?? false) == true
                && FileManager.default.fileExists(atPath: $0.path)
        }
        watcher.watch(roots.map(\.path))
    }

    private func watchedFoldersChanged(_ roots: [String]) async {
        await scan(roots)
        await analyzePending()
        await embedPending()
    }

    // MARK: - Folder settings

    func libraryRoots() -> [LibraryRoot] { (try? repository?.libraryRoots()) ?? [] }

    func setFolderSettings(_ settings: FolderSettings, for root: LibraryRoot) {
        perform { try repository?.setFolderSettings(settings, for: root.id) }
        updateWatcher()
    }

    var hasActiveFilters: Bool {
        !selectedTagIDs.isEmpty || !selectedCategoryIDs.isEmpty || starredOnly
            || !disabledLibraries.isDisjoint(with: libraries.map(\.key)) || selectedPlaylistID != nil || showHidden
            || showMissing || folderFilter != nil || showRecents || changeFilter != nil || suggestionFilter != nil || similarSource != nil
            || kindFilter != nil || !facetSelection.isEmpty || unclassifiedOnly || compatibleSource != nil || importFilter != nil
    }

    // MARK: - Loading

    /// The sidebar lists and the tags/categories of every sound changed (an edit, a scan…): reload
    /// them on the next refresh. A search or a filter alone does not need them again, which keeps
    /// typing fast on a large library.
    @ObservationIgnored private var catalogIsStale = true

    func markCatalogChanged() {
        catalogIsStale = true
        catalogRevision &+= 1
    }

    /// Re-runs the current search, and reloads libraries, tags and categories when they changed. The query runs
    /// on the reader thread; the list changes when it is done, and a newer refresh replaces one still running.
    func refresh() {
        guard let repository else { return }
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let revision = catalogRevision
        let hasText = !query.trimmingCharacters(in: .whitespaces).isEmpty
        let input = RefreshInput(
            reloadCatalog: catalogIsStale, libraries: libraries, tags: tags, categories: categories,
            query: query, selectedTagIDs: selectedTagIDs, selectedCategoryIDs: selectedCategoryIDs,
            disabledLibraries: disabledLibraries, starredOnly: starredOnly, showHidden: showHidden,
            showMissing: showMissing, folder: folderFilter, showRecents: showRecents,
            addedSince: changeFilter?.added, changedSince: changeFilter?.changed, healthSince: Prefs.healthSeenSince,
            suggestionFilter: suggestionFilter, playlistID: selectedPlaylistID, kind: kindFilter,
            room: room == .importing || showsAllRooms ? nil : room, unclassifiedOnly: unclassifiedOnly, importID: importFilter?.id,
            thesaurus: Prefs.thesaurusEnabled ? thesaurus : nil,
            wantsSpellingSuggestion: hasText && !Prefs.naturalLanguageEnabled)
        refreshTask?.cancel()
        guard let reader else {
            perform { apply(try RefreshWork.run(input, repository: repository), catalogRevision: revision) }
            return
        }
        isRefreshing = true
        refreshTask = Task { [weak self] in
            do {
                guard let output = try await reader.run(input) else { return }
                guard let self, generation == self.refreshGeneration else { return }
                self.apply(output, catalogRevision: revision)
            } catch {
                guard let self, generation == self.refreshGeneration else { return }
                self.isRefreshing = false
                self.errorMessage = error.localizedDescription
            }
        }
    }

    /// Takes the result of a refresh: the lists, the selections that still make sense, and the sounds.
    private func apply(_ output: RefreshOutput, catalogRevision revision: Int) {
        isRefreshing = false
        perform {
            if let catalog = output.catalog {
                libraries = catalog.libraries
                tags = catalog.tags
                categories = catalog.categories
                tagsBySound = catalog.tagsBySound
                categoriesBySound = catalog.categoriesBySound
                if kindCounts != catalog.kindCounts { kindCounts = catalog.kindCounts }
                if roomCounts != catalog.roomCounts { roomCounts = catalog.roomCounts }
                if folderCounts != catalog.folderCounts { folderCounts = catalog.folderCounts }
                if folderEntries != catalog.folderEntries { folderEntries = catalog.folderEntries }
                // An edit made while this ran still needs a reload.
                if revision == catalogRevision { catalogIsStale = false }
            }
            if volumes != output.volumes { volumes = output.volumes }
            if selectedPlaylistID != output.playlistID { selectedPlaylistID = output.playlistID }
            if showHidden != output.showHidden { showHidden = output.showHidden }
            if showMissing != output.showMissing { showMissing = output.showMissing }
            if selectedTagIDs != output.selectedTagIDs { selectedTagIDs = output.selectedTagIDs }
            if selectedCategoryIDs != output.selectedCategoryIDs { selectedCategoryIDs = output.selectedCategoryIDs }
            if presets != output.presets { presets = output.presets }
            if playlists != output.playlists { playlists = output.playlists }
            if hiddenCount != output.hiddenCount { hiddenCount = output.hiddenCount }
            if missingCount != output.missingCount { missingCount = output.missingCount }
            if starredCount != output.starredCount { starredCount = output.starredCount }
            if recentCount != output.recentCount { recentCount = output.recentCount }
            if newSinceSeen != output.newSinceSeen { newSinceSeen = output.newSinceSeen }
            if changedSinceSeen != output.changedSinceSeen { changedSinceSeen = output.changedSinceSeen }
            if pendingSuggestionCount != output.pendingSuggestionCount { pendingSuggestionCount = output.pendingSuggestionCount }
            if rootPaths != output.rootPaths {
                rootPaths = output.rootPaths
                rebuildFolderTrees()
            }
            if totalCount != output.totalCount { totalCount = output.totalCount }

            var found = output.sounds
            if let source = similarSource, let repository {
                // Rank the matching sounds by closeness to the reference and keep the best 200: by what they sound
                // like to CLAP when it has listened, otherwise by the analysis' measures.
                let scores: [Int64: Int]
                if let point = source.clap, let clap = clapIndexIfReady() {
                    scores = clap.scores(point).mapValues { Int((max($0, 0) * 100).rounded()) }
                } else {
                    let index: SimilarityIndex
                    if let cached = similarityIndex {
                        index = cached
                    } else {
                        index = SimilarityIndex(entries: try repository.allFeatures())
                        similarityIndex = index
                    }
                    scores = Dictionary(index.rank(source.vector).map { ($0.id, $0.score) },
                                        uniquingKeysWith: { first, _ in first })
                }
                found = found.filter { scores[$0.id] != nil }
                    .sorted { (scores[$0.id] ?? 0) > (scores[$1.id] ?? 0) }
                found = Array(found.prefix(200))
                similarityScores = scores
            } else if !similarityScores.isEmpty {
                similarityScores = [:]
            }
            if let source = compatibleSource {
                let fits = Dictionary(found.compactMap { sound in
                    sound.id == source.id ? nil : Compatibility.fit(source.music, sound.music).map { (sound.id, $0) }
                }, uniquingKeysWith: { first, _ in first })
                found = found.filter { fits[$0.id] != nil }.sorted { fits[$0.id]! < fits[$1.id]! }
            }
            suggestion = output.suggestion
            setResults(found)

            let hasText = !query.trimmingCharacters(in: .whitespaces).isEmpty
            if let repository, Prefs.naturalLanguageEnabled, similarSource == nil, hasText {
                try applyNaturalLanguage(filters: output.filters, repository: repository)
            }
            if let repository, similarSource != nil, sounds.isEmpty, hasText, !Prefs.naturalLanguageEnabled {
                suggestion = try repository.suggestion(for: query)
            }
        }
    }

    // MARK: - Facets

    func toggleFacet(_ facet: Facet, _ key: String) {
        var keys = facetSelection.picked[facet] ?? []
        if keys.contains(key) { keys.remove(key) } else { keys.insert(key) }
        facetSelection.picked[facet] = keys
        applyFacets()
    }

    func clearFacet(_ facet: Facet) {
        facetSelection.picked[facet] = nil
        applyFacets()
    }

    func clearFacets() {
        facetSelection = FacetSelection()
        applyFacets()
    }

    /// The browser's columns in this room (Club: genre, artist, album; Studio: instrument, loop or one-shot, pack).
    var browserFacets: [Facet] { Facet.browser(for: room) }

    /// A room's browser: one value per column (nil: all), and a new choice in a column clears the narrower ones, as
    /// a column browser does.
    func browse(_ facet: Facet, _ key: String?) {
        facetSelection.picked[facet] = key.map { [$0] }
        for narrower in browserFacets.drop(while: { $0 != facet }).dropFirst() { facetSelection.picked[narrower] = nil }
        applyFacets()
    }

    /// Leaving a room drops what its browser picked.
    private func clearBrowser() {
        let facets = browserFacets
        guard facets.contains(where: { !(facetSelection.picked[$0] ?? []).isEmpty }) else { return }
        for facet in facets { facetSelection.picked[facet] = nil }
        applyFacets()
    }

    /// A new list from a refresh (or from the natural-language ranking).
    private func setResults(_ found: [Sound]) {
        if facetSelection.isEmpty {
            unfacetedSounds = nil
            sounds = found
        } else {
            unfacetedSounds = found
            sounds = found.filter { facetSelection.matches($0) }
        }
        resultsChanged()
    }

    /// The facet picks changed: narrow the results that are already there.
    private func applyFacets() {
        let base = unfacetedSounds ?? sounds
        if facetSelection.isEmpty {
            unfacetedSounds = nil
            sounds = base
        } else {
            unfacetedSounds = base
            sounds = base.filter { facetSelection.matches($0) }
        }
        resultsChanged()
    }

    private func resultsChanged() {
        var index = [Int64: Int](minimumCapacity: sounds.count)
        for (position, sound) in sounds.enumerated() where index[sound.id] == nil { index[sound.id] = position }
        soundIndex = index
        listRevision &+= 1
        updateFacetCounts()
    }

    /// Counted off the main actor: on 100k results it takes a moment, and typing must not wait for it.
    private func updateFacetCounts() {
        facetTask?.cancel()
        guard wantsFacetCounts else { return }
        let base = unfacetedSounds ?? sounds, selection = facetSelection
        facetTask = Task { [weak self] in
            let counts = await Task.detached(priority: .userInitiated) {
                FacetSelection.counts(base, selection: selection).mapValues { $0.map { FacetCount(key: $0.key, count: $0.count) } }
            }.value
            guard !Task.isCancelled else { return }
            self?.facetCounts = counts
        }
    }

    // MARK: - Finding listed sounds

    func sound(withID id: Int64) -> Sound? { soundIndex[id].map { sounds[$0] } }

    func contains(_ id: Int64) -> Bool { soundIndex[id] != nil }

    /// The listed sounds among `ids`, in list order.
    func sounds(withIDs ids: Set<Int64>) -> [Sound] {
        ids.compactMap { soundIndex[$0] }.sorted().map { sounds[$0] }
    }

    /// Updates sounds already on screen without searching again (a rating set from the keyboard must not
    /// make the list jump). The next search picks the change up anyway.
    func patchSounds(_ ids: Set<Int64>, _ change: (inout Sound) -> Void) {
        for id in ids {
            if let position = soundIndex[id] { change(&sounds[position]) }
        }
        if unfacetedSounds != nil {
            for position in unfacetedSounds!.indices where ids.contains(unfacetedSounds![position].id) {
                change(&unfacetedSounds![position])
            }
        }
        patchRevision &+= 1
    }

    // MARK: - Types

    private func rebuildFolderTrees() {
        folderTrees = rootPaths.sorted { $0.key < $1.key }.map {
            FolderNode.tree(rootID: $0.key, rootPath: $0.value, counts: folderCounts)
        }
    }

    /// The sidebar's type items: one type at a time; the same one again shows everything.
    func toggleKind(_ kind: SoundKind) {
        kindFilter = kindFilter == kind ? nil : kind
        refresh()
    }

    // MARK: - Natural-language search

    /// Replaces `sounds` with the sounds whose descriptive words are closest in meaning to the
    /// query, with a bonus for sounds that literally contain the query's words.
    private func applyNaturalLanguage(
        filters: SearchFilters, repository: SoundRepository
    ) throws {
        if textEmbedder == nil { textEmbedder = TextEmbedder() }
        guard let embedder = textEmbedder, embedder.isAvailable else { return }
        // what Apple Intelligence understood, when it has: English words, ranked against the English embeddings
        let interpreted = interpretedWords?.joined(separator: " ")
        let text = interpreted ?? query
        let language = TextEmbedder.language(of: text)
        guard let queryVector = embedder.vector(for: text, language: language) else { return }

        if embeddingIndex[language] == nil {
            let words = Dictionary(
                try repository.embeddingSources().map { ($0.id, Set($0.text.split(separator: " ").map(String.init))) },
                uniquingKeysWith: { first, _ in first })
            embeddingIndex[language] = try repository.embeddings(language: language).map {
                NaturalLanguageRanker.Document(id: $0.id, vector: $0.vector, words: words[$0.id] ?? [])
            }
        }
        // Filters (libraries, tags, hidden…) still apply; only the text constraint is replaced.
        let candidates = try repository.search(SearchQuery(), filters: filters, limit: 100_000)
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        let documents = (embeddingIndex[language] ?? []).filter { byID[$0.id] != nil }
        // what the sounds sound like, for those CLAP has listened to: the description against each of them
        var heard: [Int64: Float] = [:]
        if let point = clapQueryPoint(for: interpretedWords?.joined(separator: ", ") ?? query), let index = clapIndexIfReady() {
            heard = index.scores(point).filter { byID[$0.key] != nil }
        }
        let ranked = NaturalLanguageRanker.rank(
            query: queryVector, queryWords: NaturalLanguageRanker.significantWords(in: query)
                + NaturalLanguageRanker.significantWords(in: interpreted ?? ""),
            documents: documents, heard: heard)
        similarityScores = Dictionary(ranked.map { ($0.id, $0.percent) }, uniquingKeysWith: { first, _ in first })
        setResults(ranked.compactMap { byID[$0.id] })
    }

    /// Embeds the words of sounds that have no up-to-date embedding, in the background.
    func embedPending() async {
        // the language model is only loaded when natural-language search is on
        guard let repository, !isEmbedding, Prefs.naturalLanguageEnabled else { return }
        if textEmbedder == nil { textEmbedder = TextEmbedder() }
        guard textEmbedder?.isAvailable == true else { return }

        let pending: [(id: Int64, text: String)]
        do { pending = try repository.pendingEmbeddings() } catch {
            errorMessage = error.localizedDescription
            return
        }
        guard !pending.isEmpty else { return }

        isEmbedding = true
        defer { isEmbedding = false }
        let activity = beginActivity(.embedding, title: String(localized: "Indexing descriptions"), unit: String(localized: "descriptions"), total: pending.count)
        var embedded = 0

        let batchSize = 250
        for start in stride(from: 0, to: pending.count, by: batchSize) {
            let batch = Array(pending[start..<min(start + batchSize, pending.count)])
            let results = await TextEmbedder.embed(batch)
            perform { try repository.saveEmbeddings(results) }
            embedded += batch.count
            advanceActivity(activity, done: embedded)
            embeddingIndex = [:]
        }
        finishActivity(activity, summary: String(localized: "Indexed \(ListText.count(embedded)) descriptions"))
        if Prefs.naturalLanguageEnabled { refresh() }
    }

    // MARK: - Search history

    /// Remembers the current query (call when the user presses Return).
    func commitSearch() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return }
        recentSearches.removeAll { $0.caseInsensitiveCompare(text) == .orderedSame }
        recentSearches.insert(text, at: 0)
        recentSearches = Array(recentSearches.prefix(10))
        UserDefaults.standard.set(recentSearches, forKey: Prefs.recentSearches)
    }

    func clearSearchHistory() {
        recentSearches = []
        UserDefaults.standard.removeObject(forKey: Prefs.recentSearches)
    }

    func useSearch(_ text: String) {
        query = text
        refresh()
    }

    // MARK: - Filters

    func toggleTagFilter(_ id: Int64) {
        if selectedTagIDs.contains(id) { selectedTagIDs.remove(id) } else { selectedTagIDs.insert(id) }
        refresh()
    }

    /// Several selected categories widen the result: a sound matches if it has any of them.
    func toggleCategoryFilter(_ id: Int64) {
        if selectedCategoryIDs.contains(id) { selectedCategoryIDs.remove(id) } else { selectedCategoryIDs.insert(id) }
        refresh()
    }

    func toggleStarredOnly() {
        starredOnly.toggle()
        refresh()
    }

    func setLibrary(_ library: LibraryInfo, enabled: Bool) {
        if enabled { disabledLibraries.remove(library.key) } else { disabledLibraries.insert(library.key) }
        saveDisabledLibraries()
    }

    /// Switches every library off except this one.
    func showOnly(_ library: LibraryInfo) {
        disabledLibraries = Set(libraries.map(\.key)).subtracting([library.key])
        saveDisabledLibraries()
    }

    func enableAllLibraries() {
        disabledLibraries = []
        saveDisabledLibraries()
    }

    /// Ticks or unticks several libraries at once (a scanned folder's, or all of them).
    func setLibraries(_ keys: [String], enabled: Bool) {
        if enabled { disabledLibraries.subtract(keys) } else { disabledLibraries.formUnion(keys) }
        saveDisabledLibraries()
    }

    private func saveDisabledLibraries() {
        UserDefaults.standard.set(Array(disabledLibraries), forKey: disabledLibrariesKey)
        refresh()
    }

    func clearFilters() {
        selectedTagIDs = []
        selectedCategoryIDs = []
        starredOnly = false
        selectedPlaylistID = nil
        kindFilter = nil
        unclassifiedOnly = false
        facetSelection = FacetSelection()
        showHidden = false
        showMissing = false
        folderFilter = nil
        showRecents = false
        changeFilter = nil
        suggestionFilter = nil
        similarSource = nil
        compatibleSource = nil
        disabledLibraries = []
        UserDefaults.standard.removeObject(forKey: disabledLibrariesKey)
        refresh()
    }

    // MARK: - Presets

    /// The filters as they are right now, in a form that can be saved.
    var currentFilterState: FilterState {
        FilterState(
            disabledLibraries: disabledLibraries.sorted(),
            tags: tags.filter { selectedTagIDs.contains($0.id) }.map(\.name).sorted(),
            categories: categories.filter { selectedCategoryIDs.contains($0.id) }.map(\.code).sorted(),
            starredOnly: starredOnly)
    }

    /// The preset whose filters match the current ones, if any.
    var activePresetID: Int64? {
        let state = currentFilterState
        return presets.first { $0.state == state }?.id
    }

    func savePreset(named name: String) {
        let state = currentFilterState
        mutate { try $0.savePreset(name: name, state: state) }
    }

    func applyPreset(_ preset: FilterPreset) {
        let tagNames = Set(preset.state.tags.map { $0.lowercased() })
        let categoryCodes = Set(preset.state.categories.map { $0.lowercased() })
        selectedTagIDs = Set(tags.filter { tagNames.contains($0.name.lowercased()) }.map(\.id))
        selectedCategoryIDs = Set(categories.filter { categoryCodes.contains($0.code.lowercased()) }.map(\.id))
        starredOnly = preset.state.starredOnly
        disabledLibraries = Set(preset.state.disabledLibraries)
        UserDefaults.standard.set(Array(disabledLibraries), forKey: disabledLibrariesKey)
        refresh()
    }

    func deletePreset(_ preset: FilterPreset) {
        mutate { try $0.deletePreset(preset.id) }
    }

    // MARK: - Find Similar

    /// Lists the sounds that sound most like `sound`, best match first. Works on the sound's stored
    /// analysis, or analyses it on the spot if the background analysis has not reached it yet.
    func findSimilar(to sound: Sound) async {
        guard let repository else { return }
        var vector = (try? repository.features(for: sound.id)).flatMap { $0 }
        let clap = await clapPoint(soundID: sound.id, url: sound.url)
        if vector == nil, clap == nil, sound.missing {
            errorMessage = String(localized: "“\(sound.fileName)” is missing, so it cannot be analyzed. Relocate it first.")
            return
        }
        if vector == nil, clap == nil { vector = await AudioFeatures.compute(url: sound.url) }
        guard vector != nil || clap != nil else {
            errorMessage = String(localized: "Could not analyze “\(sound.fileName)”.")
            return
        }
        showSimilar(SimilarSource(title: sound.fileName, vector: vector ?? [], clap: clap))
    }

    /// Same, for an audio file that is not in the library (dropped onto the window).
    func findSimilar(toFile url: URL) async {
        guard LibraryScanner.supportedExtensions.contains(url.pathExtension.lowercased()) else {
            errorMessage = String(localized: "“\(url.lastPathComponent)” is not a supported audio file.")
            return
        }
        let clap = await clapPoint(soundID: nil, url: url)
        let vector = clap == nil ? await AudioFeatures.compute(url: url) : nil
        guard vector != nil || clap != nil else {
            errorMessage = String(localized: "Could not analyze “\(url.lastPathComponent)”.")
            return
        }
        showSimilar(SimilarSource(title: url.lastPathComponent, vector: vector ?? [], clap: clap))
    }

    func clearSimilar() {
        similarSource = nil
        refresh()
    }

    // MARK: - Compatible tracks

    /// Lists the tracks that mix with `sound`: in key on the Camelot wheel and in tempo (see `Compatibility`), best
    /// first, among what the room and the filters show.
    func showCompatible(with sound: Sound) {
        guard let music = sound.music, music.camelot != nil || music.bpm != nil else {
            errorMessage = String(localized: "“\(sound.displayName)” has no tempo or key yet: analyze it, or set them by hand.")
            return
        }
        similarSource = nil
        compatibleSource = CompatibleSource(id: sound.id, title: sound.displayName, music: music)
        query = ""
        refresh()
    }

    func clearCompatible() {
        compatibleSource = nil
        refresh()
    }

    private func showSimilar(_ source: SimilarSource) {
        similarSource = source
        query = ""
        refresh()
    }

    /// Analyses sounds that have no up-to-date feature vector, a few at a time in the background.
    @ObservationIgnored private var lastAnalysisRefresh = Date.distantPast
    /// The music files that failed were tried again in this run of the app.
    @ObservationIgnored private var retriedFailedMusic = false

    func analyzePending() async {
        lookUpTrackInfo()   // online, beside the analysis rather than after it
        guard let repository, !isAnalyzing else { return }
        var pending: [SoundRepository.PendingAnalysis]
        do { pending = try repository.pendingAnalysis() } catch {
            errorMessage = error.localizedDescription
            return
        }
        // Only folders where analysis is on (the app's switch, or the folder's own choice), and not on a
        // drive that is not connected: those are left for later instead of failing one by one.
        let mounted = rootPaths
            .filter { (try? repository.isEnabled(.analysis, rootID: $0.key)) == true && FileManager.default.fileExists(atPath: $0.value) }
            .map(\.value)
        // files whose audio is only in the cloud wait until they are on the Mac (reading them would download them)
        pending = pending.filter { item in mounted.contains { LibraryPath.isInside(item.path, root: $0) } && !CloudFiles.isOnlineOnly(item.path) }
        guard !pending.isEmpty else {
            await listenForMusic()
            return
        }

        isAnalyzing = true
        defer { isAnalyzing = false }
        let activity = beginActivity(.analysis, title: String(localized: "Analyzing audio"), unit: String(localized: "sounds"), total: pending.count)
        var analysed = 0

        let batchSize = 32
        for start in stride(from: 0, to: pending.count, by: batchSize) {
            if isAnalysisPaused { break }
            let batch = Array(pending[start..<min(start + batchSize, pending.count)])
            let results = await SoundAnalyzer.analyze(batch)
            perform { try repository.saveAnalysis(results) }
            analysed += batch.count
            advanceActivity(activity, done: analysed)
            similarityIndex = nil
            // show the new loudness columns now and then, not after every batch
            if Date().timeIntervalSince(lastAnalysisRefresh) > 5 {
                lastAnalysisRefresh = Date()
                markCatalogChanged()   // smart collection counts can depend on loudness
                refresh()
            }
        }
        markCatalogChanged()
        refresh()
        finishActivity(activity, summary: analysed < pending.count
            ? String(localized: "Analysis paused after \(ListText.count(analysed)) of \(ListText.count(pending.count)) sounds")
            : String(localized: "Analyzed \(ListText.count(analysed)) sounds"))
        if analysed == pending.count {
            isAnalyzing = false   // the next step checks it
            await listenForMusic()
        }
    }

    /// Full analysis, for sounds of type Music: tempo, key, losslessness, faults and the picture for duplicates.
    /// Pausable like the analysis.
    func analyzeMusicPending() async {
        guard let repository, !isAnalyzing else { return }
        let roots = Set(rootPaths.filter {
            (try? repository.isEnabled(.analyzeMusic, rootID: $0.key)) == true && FileManager.default.fileExists(atPath: $0.value)
        }.keys)
        // the files that could not be read are tried again once each time the app runs
        let retry = !retriedFailedMusic
        guard let pending = try? repository.pendingMusicAnalysis(rootIDs: roots, retryFailed: retry).filter({ !CloudFiles.isOnlineOnly($0.path) }),
              !pending.isEmpty else {
            if retry { retriedFailedMusic = true }
            await listenForInstruments()
            return
        }
        isAnalyzing = true
        defer { isAnalyzing = false }
        let activity = beginActivity(.analysis, title: String(localized: "Analyzing music"), unit: String(localized: "sounds"), total: pending.count)
        var done = 0
        for start in stride(from: 0, to: pending.count, by: 8) {
            if isAnalysisPaused { break }
            let batch = Array(pending[start..<min(start + 8, pending.count)])
            let workers = PowerPolicy.workers()
            let results = await Task.detached(priority: PowerPolicy.priority()) {
                var found = [MusicAnalyzer.Result?](repeating: nil, count: batch.count)
                let lock = NSLock()
                PowerPolicy.forEach(batch.count, workers: workers) { index in
                    let result = MusicAnalyzer.analyze(url: URL(fileURLWithPath: batch[index].path))
                    lock.lock(); found[index] = result; lock.unlock()
                }
                return batch.indices.map { (id: batch[$0].id, modified: batch[$0].modified, result: found[$0]) }
            }.value
            perform { try repository.saveMusicAnalysis(results) }
            done += batch.count
            advanceActivity(activity, done: done)
            if Date().timeIntervalSince(lastAnalysisRefresh) > 5 {
                lastAnalysisRefresh = Date()
                refresh()
            }
        }
        refresh()
        finishActivity(activity, summary: done < pending.count
            ? String(localized: "Music analysis paused after \(ListText.count(done)) of \(ListText.count(pending.count)) sounds")
            : String(localized: "Analyzed \(ListText.count(done)) music sounds"))
        if done == pending.count {
            if retry { retriedFailedMusic = true }
            isAnalyzing = false
            await listenForInstruments()
        }
    }

    /// Full analysis, Studio: listens with Apple's classifier to the samples whose names do not say what plays, in
    /// folders where listening is on, and proposes the instrument it hears. Pausable like the analysis.
    func listenForInstruments() async {
        guard let repository, !isAnalyzing else { return }
        let roots = Set(rootPaths.filter {
            (try? repository.isEnabled(.detectMusic, rootID: $0.key)) == true && FileManager.default.fileExists(atPath: $0.value)
        }.keys)
        guard let pending = try? repository.pendingInstrumentListening(rootIDs: roots, version: InstrumentDetector.version)
            .filter({ !CloudFiles.isOnlineOnly($0.path) }), !pending.isEmpty else {
            await listenWithClap()
            return
        }
        isAnalyzing = true
        defer { isAnalyzing = false }
        let activity = beginActivity(.analysis, title: String(localized: "Listening for instruments"), unit: String(localized: "sounds"), total: pending.count)
        var listened = 0, proposed = 0
        for start in stride(from: 0, to: pending.count, by: 16) {
            if isAnalysisPaused { break }
            let batch = Array(pending[start..<min(start + 16, pending.count)])
            let workers = PowerPolicy.workers()
            let results = await Task.detached(priority: PowerPolicy.priority()) {
                var heard = [(instrument: Instrument?, confidence: Double)](repeating: (nil, 0), count: batch.count)
                let lock = NSLock()
                PowerPolicy.forEach(batch.count, workers: workers) { index in
                    let result = InstrumentDetector.listen(url: URL(fileURLWithPath: batch[index].path)) ?? (nil, 0)
                    lock.lock(); heard[index] = result; lock.unlock()
                }
                return batch.indices.map { (soundID: batch[$0].soundID, instrument: heard[$0].instrument, confidence: heard[$0].confidence) }
            }.value
            perform { proposed += try repository.storeInstrumentListening(results, version: InstrumentDetector.version) }
            listened += batch.count
            advanceActivity(activity, done: listened)
        }
        pendingSuggestionCount = (try? repository.pendingSuggestionCount()) ?? pendingSuggestionCount
        if proposed > 0 { record("suggestion", "Listening proposed an instrument for \(proposed) samples") }
        markCatalogChanged()
        refresh()
        finishActivity(activity, summary: listened < pending.count
            ? String(localized: "Listening paused after \(ListText.count(listened)) of \(ListText.count(pending.count)) samples")
            : String(localized: "Listened to \(ListText.count(listened)) samples: \(ListText.count(proposed)) instruments heard"))
        if listened == pending.count {
            isAnalyzing = false
            await listenWithClap()
        }
    }

    // MARK: - DJ players

    /// Club: the players the tracks are checked against (the Players column and Check for Players).
    private(set) var djDevices = DJDevice.chosen(from: UserDefaults.standard.string(forKey: Prefs.djDevices) ?? "")
    /// Check for Players is open.
    var isCheckingPlayers = false

    func setDJDevice(_ device: DJDevice, chosen: Bool) {
        var ids = Set(djDevices.map(\.id))
        if chosen { ids.insert(device.id) } else { ids.remove(device.id) }
        UserDefaults.standard.set(ids.sorted().joined(separator: ","), forKey: Prefs.djDevices)
        djDevices = DJDevice.chosen(from: ids.joined(separator: ","))
        patchRevision &+= 1   // the Players column says it again
    }

    // MARK: - Track info from the internet

    @ObservationIgnored private var trackInfoTask: Task<Void, Never>?

    /// Looks up the Club tracks that lack a genre, year, album or cover (TrackInfo.swift), when switched on in Settings;
    /// nothing when it already runs. What is found waits in Review.
    func lookUpTrackInfo() {
        guard UserDefaults.standard.bool(forKey: Prefs.trackInfoEnabled), trackInfoTask == nil, repository != nil else { return }
        trackInfoTask = Task { [weak self] in
            await self?.runTrackLookups()
            self?.trackInfoTask = nil
        }
    }

    private func runTrackLookups() async {
        guard let repository, let catalogueURL, let pending = try? repository.pendingTrackLookups(), !pending.isEmpty else { return }
        let covers = TrackInfo.coversFolder(besides: catalogueURL)
        let token = Keychain.string(TrackInfo.discogsTokenAccount)
        let activity = beginActivity(.analysis, title: String(localized: "Looking up track info"), unit: String(localized: "albums"), total: pending.count)
        var done = 0, proposed = 0, slowDowns = 0
        var stopped: String?
        var lastAsked = Date.distantPast
        for lookup in pending {
            if isAnalysisPaused || Task.isCancelled || !UserDefaults.standard.bool(forKey: Prefs.trackInfoEnabled) { break }
            var wanted = lookup.wanted
            // a cover in the file is a cover: none is looked for
            if wanted.contains(.cover), await CoverArt.embeddedData(URL(fileURLWithPath: lookup.firstPath)) != nil { wanted.remove(.cover) }
            var proposals: [TrackInfo.Proposal] = []
            if !wanted.isEmpty {
                let wait = TrackInfo.spacing - Date().timeIntervalSince(lastAsked)
                if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
                lastAsked = Date()
                do {
                    let found = try await TrackInfo.lookUp(lookup.query, discogsToken: token)
                    proposals = TrackInfo.proposals(apple: found.apple, discogs: found.discogs, wanted: wanted)
                    slowDowns = 0
                    if let index = proposals.firstIndex(where: { $0.field == .cover }) {
                        if let url = URL(string: proposals[index].value), let name = try? await TrackInfo.downloadCover(url, into: covers) {
                            proposals[index].value = name
                        } else {
                            proposals.remove(at: index)
                        }
                    }
                } catch TrackInfo.Failure.rateLimited {
                    // asked too often: a minute's rest, three times at most in a row; this one is asked again next time
                    slowDowns += 1
                    if slowDowns == 3 {
                        stopped = String(localized: "Apple or Discogs asked SoundFinder to slow down: the rest is looked up later")
                        break
                    }
                    try? await Task.sleep(for: .seconds(60))
                    continue
                } catch TrackInfo.Failure.unauthorized {
                    stopped = String(localized: "Discogs did not accept the token: check it in Settings ▸ Automation")
                    errorMessage = stopped
                    break
                } catch {
                    stopped = String(localized: "Track info lookup stopped: \(error.localizedDescription)")
                    break
                }
            }
            if Task.isCancelled { break }
            perform { proposed += try repository.saveTrackLookup(soundIDs: lookup.soundIDs, proposals: proposals) }
            done += 1
            advanceActivity(activity, done: done)
        }
        if let stopped { perform { try repository.log("lookup", stopped, isError: true) } }
        if proposed > 0 {
            record("suggestion", "Track info found online: \(proposed) proposals")
            pendingSuggestionCount = (try? repository.pendingSuggestionCount()) ?? pendingSuggestionCount
            markCatalogChanged()
            refresh()
        }
        finishActivity(activity, summary: stopped ?? (done < pending.count
            ? String(localized: "Track info lookup paused after \(ListText.count(done)) of \(ListText.count(pending.count))")
            : String(localized: "Looked up \(ListText.count(done)) albums and tracks: \(ListText.count(proposed)) proposals in Review")))
    }

    func trackLookupCount() -> Int { (try? repository?.trackLookupCount()) ?? 0 }

    /// Settings ▸ Look Again: every track is asked about again (with a Discogs token added since, say).
    func forgetTrackLookups() {
        perform { try repository?.forgetTrackLookups() }
        lookUpTrackInfo()
    }

    /// Where a cover kept by SoundFinder is ('' = none).
    func coverURL(_ name: String) -> URL? {
        guard !name.isEmpty, let catalogueURL else { return nil }
        return TrackInfo.coversFolder(besides: catalogueURL).appendingPathComponent(name)
    }

    /// Get Info: keeps a picture as a cover and returns its file name (a JPEG, whatever the picture was).
    func storeCover(_ image: NSImage) -> String? {
        guard let catalogueURL, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else { return nil }
        return try? TrackInfo.storeCover(jpeg, in: TrackInfo.coversFolder(besides: catalogueURL))
    }

    // MARK: - CLAP

    /// CLAP's point for each sound, in folders where audio analysis is on, once its models are downloaded and it is
    /// switched on. The last step of the analysis; pausable like it.
    func listenWithClap() async {
        guard let repository, !isAnalyzing, let engine = clapEngineInUse() else { return }
        let roots = Set(rootPaths.filter {
            (try? repository.isEnabled(.analysis, rootID: $0.key)) == true && FileManager.default.fileExists(atPath: $0.value)
        }.keys)
        guard let pending = try? repository.pendingClap(rootIDs: roots).filter({ !CloudFiles.isOnlineOnly($0.path) }),
              !pending.isEmpty else { return }
        isAnalyzing = true
        defer { isAnalyzing = false }
        do {
            try await Task.detached(priority: PowerPolicy.priority()) { try engine.prepareAudio() }.value
        } catch {
            errorMessage = String(localized: "CLAP could not start: \(error.localizedDescription)")
            return
        }
        let activity = beginActivity(.analysis, title: String(localized: "Listening with CLAP"), unit: String(localized: "sounds"), total: pending.count)
        var done = 0
        for start in stride(from: 0, to: pending.count, by: 32) {
            if isAnalysisPaused || !Prefs.clapActive { break }
            _ = clapEngineInUse()   // still in use: not released while this runs
            let batch = Array(pending[start..<min(start + 32, pending.count)])
            let workers = PowerPolicy.workers()
            let results = await Task.detached(priority: PowerPolicy.priority()) {
                var points = [[Float]?](repeating: nil, count: batch.count)
                let lock = NSLock()
                PowerPolicy.forEach(batch.count, workers: workers) { index in
                    let point = engine.vector(forSoundAt: URL(fileURLWithPath: batch[index].path))
                    lock.lock(); points[index] = point; lock.unlock()
                }
                return batch.indices.map { (id: batch[$0].id, modified: batch[$0].modified, vector: points[$0]) }
            }.value
            perform { try repository.saveClap(results) }
            done += batch.count
            advanceActivity(activity, done: done)
            clapIndex = nil
        }
        finishActivity(activity, summary: done < pending.count
            ? String(localized: "CLAP paused after \(ListText.count(done)) of \(ListText.count(pending.count)) sounds")
            : String(localized: "CLAP listened to \(ListText.count(done)) sounds"))
    }

    /// The models, loaded on first use; released after 5 minutes without any, to give their memory back.
    private func clapEngineInUse() -> ClapEngine? {
        guard Prefs.clapActive else { return nil }
        let engine = clapEngine ?? ClapEngine()
        clapEngine = engine
        clapIdle?.cancel()
        clapIdle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            guard !Task.isCancelled else { return }
            self?.clapEngine = nil
        }
        return engine
    }

    /// Every sound's point, read on a background connection the first time it is needed; nil until it is there (the
    /// list is refreshed then).
    private func clapIndexIfReady() -> ClapIndex? {
        if let clapIndex { return clapIndex }
        guard Prefs.clapActive, clapIndexTask == nil, let url = catalogueURL else { return nil }
        clapIndexTask = Task { [weak self] in
            let index = await Task.detached(priority: .userInitiated) { () -> ClapIndex? in
                guard let db = try? DatabaseManager(url: url), let entries = try? SoundRepository(db: db).clapEntries() else { return nil }
                return ClapIndex(entries: entries)
            }.value
            guard let self else { return }
            self.clapIndexTask = nil
            guard let index, self.catalogueURL == url else { return }
            self.clapIndex = index
            self.refresh()
        }
        return nil
    }

    /// CLAP's point for a description (in English: Apple Intelligence's words when it has them), made in the
    /// background the first time; the list is refreshed when it is ready.
    private func clapQueryPoint(for text: String) -> [Float]? {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Prefs.clapActive, !key.isEmpty else { return nil }
        if let point = clapQueries[key] { return point }
        guard !clapQueriesPending.contains(key), let engine = clapEngineInUse() else { return nil }
        clapQueriesPending.insert(key)
        Task { [weak self] in
            let point = await Task.detached(priority: .userInitiated) { (try? engine.vector(forText: key)) ?? nil }.value
            guard let self else { return }
            self.clapQueriesPending.remove(key)
            guard let point else { return }
            if self.clapQueries.count > 50 { self.clapQueries.removeAll() }
            self.clapQueries[key] = point
            self.refresh()
        }
        return nil
    }

    /// CLAP's point for a sound: the stored one, or made now (a few seconds the first time, while the model loads).
    private func clapPoint(soundID: Int64?, url: URL) async -> [Float]? {
        guard Prefs.clapActive else { return nil }
        if let soundID, let stored = (try? repository?.clapVector(for: soundID)) ?? nil { return stored }
        guard FileManager.default.fileExists(atPath: url.path), let engine = clapEngineInUse() else { return nil }
        return await Task.detached(priority: .userInitiated) { engine.vector(forSoundAt: url) }.value
    }

    /// Downloads CLAP's models (only when asked), switches it on and starts listening.
    func downloadClap() {
        guard clapDownload == nil else { return }
        clapDownloadProgress = 0
        let step = ProgressStep()
        clapDownload = Task { [weak self] in
            do {
                try await Clap.install { value in
                    let half = Int(value * 200)
                    guard half != step.last else { return }
                    step.last = half
                    Task { @MainActor in self?.clapDownloadProgress = value }
                }
                guard let self else { return }
                self.clapDownload = nil
                self.clapDownloadProgress = nil
                UserDefaults.standard.set(true, forKey: Prefs.clapEnabled)
                self.record("clap", "Downloaded CLAP's models")
                await self.analyzePending()
            } catch {
                guard let self else { return }
                self.clapDownload = nil
                self.clapDownloadProgress = nil
                if !(error is CancellationError), (error as? URLError)?.code != .cancelled {
                    self.errorMessage = String(localized: "CLAP could not be downloaded: \(error.localizedDescription)")
                }
            }
        }
    }

    func cancelClapDownload() {
        clapDownload?.cancel()
    }

    /// Switches CLAP off and deletes its models; the points already made stay, for when it comes back.
    func removeClap() {
        UserDefaults.standard.set(false, forKey: Prefs.clapEnabled)
        clapEngine = nil
        clapIndex = nil
        clapQueries = [:]
        Clap.remove()
        refresh()
    }

    /// How many sounds CLAP has listened to.
    func clapHeardCount() -> Int { (try? repository?.clapCount()) ?? 0 }

    /// Full analysis: listens to the sounds whose type is still open and proposes Music where it hears music.
    /// Only in folders where listening is on and that are connected; it can be paused like the analysis.
    func listenForMusic() async {
        guard let repository, !isAnalyzing else { return }
        let roots = Set(rootPaths.filter {
            (try? repository.isEnabled(.detectMusic, rootID: $0.key)) == true && FileManager.default.fileExists(atPath: $0.value)
        }.keys)
        guard let pending = try? repository.pendingMusic(rootIDs: roots).filter({ !CloudFiles.isOnlineOnly($0.path) }), !pending.isEmpty else {
            await analyzeMusicPending()
            return
        }
        isAnalyzing = true
        defer { isAnalyzing = false }
        let activity = beginActivity(.analysis, title: String(localized: "Listening for music"), unit: String(localized: "sounds"), total: pending.count)
        var listened = 0, proposed = 0
        for start in stride(from: 0, to: pending.count, by: 16) {
            if isAnalysisPaused { break }
            let batch = Array(pending[start..<min(start + 16, pending.count)])
            let workers = PowerPolicy.workers()
            let results = await Task.detached(priority: PowerPolicy.priority()) {
                // several files at a time
                var scores = [Double?](repeating: nil, count: batch.count)
                let lock = NSLock()
                PowerPolicy.forEach(batch.count, workers: workers) { index in
                    let score = MusicDetector.score(url: URL(fileURLWithPath: batch[index].path))
                    lock.lock(); scores[index] = score; lock.unlock()
                }
                return batch.indices.map { (id: batch[$0].id, modified: batch[$0].modified, score: scores[$0]) }
            }.value
            perform { proposed += try repository.saveMusic(results) }
            listened += batch.count
            advanceActivity(activity, done: listened)
        }
        pendingSuggestionCount = (try? repository.pendingSuggestionCount()) ?? pendingSuggestionCount
        if proposed > 0 { record("suggestion", "Listening proposed Music for \(proposed) sounds") }
        finishActivity(activity, summary: listened < pending.count
            ? String(localized: "Listening paused after \(ListText.count(listened)) of \(ListText.count(pending.count)) sounds")
            : String(localized: "Listened to \(ListText.count(listened)) sounds: \(ListText.count(proposed)) sound like music"))
        if listened == pending.count {
            isAnalyzing = false
            await analyzeMusicPending()
        }
    }

    // MARK: - Playlists and hidden clips

    func togglePlaylist(_ id: Int64) {
        selectedPlaylistID = (selectedPlaylistID == id) ? nil : id
        refresh()
    }

    func toggleShowHidden() {
        showHidden.toggle()
        if showHidden { showMissing = false }
        refresh()
    }

    // MARK: - Folders and the path bar

    /// One step of a sound's path: a folder (clickable) or the file itself.
    struct Crumb: Identifiable {
        let id: String
        let label: String
        let folder: FolderFilter?
    }

    /// Scanned folder, then each folder down to the sound, then the file name.
    func crumbs(for sound: Sound) -> [Crumb] {
        let rootPath = rootPaths[sound.rootID] ?? ""
        let rootName = rootPath.isEmpty ? sound.library : (rootPath as NSString).lastPathComponent
        var result = [Crumb(id: "root", label: rootName, folder: FolderFilter(rootID: sound.rootID, path: ""))]
        var path: [String] = []
        for part in sound.folders.split(separator: "/").map(String.init) {
            path.append(part)
            result.append(Crumb(id: path.joined(separator: "/"), label: part,
                                folder: FolderFilter(rootID: sound.rootID, path: path.joined(separator: "/"))))
        }
        result.append(Crumb(id: "file", label: sound.fileName, folder: nil))
        return result
    }

    /// Lists only the sounds inside `folder` (and its subfolders), like opening it in Finder.
    func browse(_ folder: FolderFilter) {
        folderFilter = folder
        showHidden = false
        showMissing = false
        refresh()
    }

    func clearFolder() {
        folderFilter = nil
        refresh()
    }

    /// "Folder ▸ Sub" for the banner and the window title.
    var folderFilterTitle: String? {
        guard let folder = folderFilter else { return nil }
        let rootName = (rootPaths[folder.rootID] ?? "") as NSString
        return ([rootName.lastPathComponent] + folder.path.split(separator: "/").map(String.init))
            .filter { !$0.isEmpty }.joined(separator: " ▸ ")
    }

    /// "All Sounds": back to the whole library.
    func showAll() {
        clearFilters()
        query = ""
        refresh()
    }

    /// The sidebar's first two rows: the room's sounds, or every room's.
    func showAll(everyRoom: Bool) {
        showsAllRooms = everyRoom
        showAll()
    }

    /// What the window is showing, as Finder titles a window after its folder.
    var contextTitle: String {
        if let importFilter { return importFilter.title }
        if unclassifiedOnly { return String(localized: "To Classify") }
        if showMissing { return String(localized: "Missing Files") }
        if showHidden { return String(localized: "Hidden Clips") }
        if let id = selectedPlaylistID, let playlist = playlists.first(where: { $0.id == id }) { return playlist.name }
        if let kindFilter { return kindFilter.title }
        if let title = folderFilterTitle { return (title.components(separatedBy: " ▸ ").last ?? title) }
        if showRecents { return String(localized: "Recently Added") }
        if let changeFilter { return changeFilter.added != nil ? String(localized: "New Since Last Seen") : String(localized: "Changed Since Last Seen") }
        if starredOnly { return String(localized: "Starred") }
        return room == .importing || showsAllRooms ? String(localized: "All Sounds") : room.title
    }

    // MARK: - Rooms

    var visibleRooms: [Room] { Room.allCases.filter { !hiddenRooms.contains($0) } }

    /// Which columns the list shows: Club's own, Music's (also Studio's), or the others'.
    var columnLayout: ColumnLayout.Name {
        if !showsAllRooms && room == .club { return .club }
        if kindFilter == .music || (!showsAllRooms && room == .studio) { return .music }
        return .general
    }

    /// Goes to a room: its sounds, the type items that belong to it; Import opens on its desk.
    func enter(_ newRoom: Room) {
        guard newRoom != room else { return }
        if room == .importing { leaveImportPages() }
        clearBrowser()
        room = newRoom
        AudioPlayer.shared.followsProjectKey = newRoom == .studio
        facetCounts = [:]   // the browser counts the new room's sounds, not the last one's
        showsAllRooms = false
        if newRoom != .cinema || kindFilter == .music { kindFilter = nil }
        onlineLibrary = nil
        UserDefaults.standard.set(newRoom.rawValue, forKey: Prefs.room)
        if newRoom == .importing { showImportDesk() } else { refresh() }
    }

    /// Review, the Bench and Library Health live in Import: showing one goes there.
    private func enterImport() {
        guard room != .importing else { return }
        room = .importing
        AudioPlayer.shared.followsProjectKey = false
        showsAllRooms = false
        kindFilter = nil
        onlineLibrary = nil
        UserDefaults.standard.set(Room.importing.rawValue, forKey: Prefs.room)
        refresh()
    }

    /// Back to the sound list from a page of Import (the Bench, Review, Library Health).
    func showSoundList() {
        isShowingBench = false
        isShowingReview = false
        isShowingHealth = false
    }

    private func leaveImportPages() {
        isShowingBench = false
        isShowingReview = false
        isShowingHealth = false
        showRecents = false
        importFilter = nil
        unclassifiedOnly = false
        if showMissing { showMissing = false }
    }

    /// Import shows its desk: no page open, no import being prepared, nothing searched or shown from it.
    var showsImportDesk: Bool {
        room == .importing && importPlan == nil && importPage == nil && importFilter == nil && !showHidden
            && query.trimmingCharacters(in: .whitespaces).isEmpty && folderFilter == nil && changeFilter == nil
            && suggestionFilter == nil && similarSource == nil && compatibleSource == nil
    }

    /// Back to Import's desk from one of its pages or lists.
    func showImportDesk() {
        if room != .importing { enter(.importing); return }
        leaveImportPages()
        if showHidden { showHidden = false }
        changeFilter = nil
        suggestionFilter = nil
        folderFilter = nil
        similarSource = nil
        compatibleSource = nil
        query = ""
        refresh()
    }

    /// Import's history, newest first.
    func recentImports() -> [SoundRepository.ImportRecord] {
        (try? repository?.recentImports()) ?? []
    }

    /// Lists the sounds of one import.
    func showImport(_ record: SoundRepository.ImportRecord) {
        leaveImportPages()
        importFilter = record
        refresh()
    }

    /// Which page of Import is showing (nil: the sound list with filters of its own).
    var importPage: ImportPage? {
        guard room == .importing else { return nil }
        if isShowingBench { return .bench }
        if isShowingReview { return .review }
        if isShowingHealth { return .health }
        if showMissing { return .missing }
        if unclassifiedOnly { return .toClassify }
        if showRecents { return .arrived }
        return nil
    }

    func openImportPage(_ page: ImportPage) {
        if room != .importing { enter(.importing) }
        onlineLibrary = nil
        changeFilter = nil
        suggestionFilter = nil
        similarSource = nil
        importFilter = nil
        isShowingBench = page == .bench
        isShowingReview = page == .review
        isShowingHealth = page == .health
        showRecents = page == .arrived
        unclassifiedOnly = page == .toClassify
        showMissing = page == .missing
        if showMissing { showHidden = false }
        if page == .review { prepareReview() }
        refresh()
    }

    /// The All switch of a room.
    func setShowsAllRooms(_ on: Bool) {
        showsAllRooms = on
        refresh()
    }

    /// Shows or hides a room in the bar (Import always stays). Hiding the room in use goes to the first one shown.
    func setRoom(_ hiddenRoom: Room, hidden: Bool) {
        guard hiddenRoom != .importing else { return }
        if hidden { hiddenRooms.insert(hiddenRoom) } else { hiddenRooms.remove(hiddenRoom) }
        Prefs.roomsHidden = hiddenRooms
        if hidden && room == hiddenRoom { enter(visibleRooms.first { $0 != .importing } ?? .importing) }
    }

    /// The first-launch answer: the rooms of the user's work stay in the bar, and the first of them opens.
    func chooseRooms(_ chosen: Set<Room>) {
        hiddenRooms = Set(Room.soundRooms).subtracting(chosen)
        Prefs.roomsHidden = hiddenRooms
        UserDefaults.standard.set(true, forKey: Prefs.roomsChosen)
        if let first = Room.soundRooms.first(where: chosen.contains) { enter(first) }
    }

    /// Works out track or sample for the Music sounds with neither a decision nor a proposal: a decision taken in
    /// Review for their folder or name prefix first, else their metadata. A few at once (a type changed) right away;
    /// many (a new library, the first launch with rooms: 31 000 take a second) off the main thread.
    func proposeRoles() {
        proposeInstruments()
        guard let repository, !isProposingRoles,
              let items = try? repository.pendingRoleItems(), !items.isEmpty,
              let rules = try? repository.reviewRules().filter({ $0.field == .role }) else { return }
        guard items.count > 500 else {
            storeRoleGuesses(Self.roleGuesses(items, rules: rules))
            return
        }
        isProposingRoles = true
        Task {
            let guesses = await Task.detached(priority: .utility) { Self.roleGuesses(items, rules: rules) }.value
            storeRoleGuesses(guesses)
            isProposingRoles = false
            refresh()
            proposeRoles()   // the ones a scan reset meanwhile
        }
    }

    private func storeRoleGuesses(_ guesses: [(soundID: Int64, guess: MusicRole.Guess)]) {
        guard let repository else { return }
        perform { try repository.storeRoleGuesses(guesses) }
        markCatalogChanged()
        pendingSuggestionCount = (try? repository.pendingSuggestionCount()) ?? pendingSuggestionCount
    }

    nonisolated private static func roleGuesses(
        _ items: [SoundRepository.RoleItem], rules: [ReviewRule]
    ) -> [(soundID: Int64, guess: MusicRole.Guess)] {
        items.map { item in
            if let rule = rules.first(where: { $0.covers(rootID: item.rootID, folders: item.clues.folders, fileName: item.clues.fileName) }),
               let role = MusicRole(rawValue: rule.value) {
                return (item.soundID, MusicRole.Guess(role: rule.accepted ? role : role.other, confidence: 0.95, source: "earlier decision"))
            }
            return (item.soundID, MusicRole.guess(item.clues))
        }
    }

    /// Studio: proposes an instrument for the samples whose names were not looked at yet (many off the main thread).
    func proposeInstruments() {
        guard let repository, !isProposingInstruments,
              let items = try? repository.pendingInstrumentNames(), !items.isEmpty else { return }
        func found(_ items: [SoundRepository.InstrumentItem]) -> [(soundID: Int64, found: (instrument: Instrument, confidence: Double)?)] {
            items.map { ($0.soundID, Instrument.fromNames(fileName: $0.fileName, folders: $0.folders)) }
        }
        guard items.count > 500 else {
            perform { try repository.storeInstrumentNames(found(items)) }
            markCatalogChanged()
            return
        }
        isProposingInstruments = true
        Task {
            let results = await Task.detached(priority: .utility) {
                items.map { ($0.soundID, Instrument.fromNames(fileName: $0.fileName, folders: $0.folders)) }
            }.value
            perform { try repository.storeInstrumentNames(results) }
            isProposingInstruments = false
            markCatalogChanged()
            pendingSuggestionCount = (try? repository.pendingSuggestionCount()) ?? pendingSuggestionCount
            refresh()
            proposeInstruments()
        }
    }

    /// Studio: the instrument decided by hand (nil: back to the proposal). Logged and undoable.
    func setInstrument(_ instrument: Instrument?, for sounds: [Sound]) {
        guard let repository, !sounds.isEmpty else { return }
        perform {
            let undo = try repository.setInstrument(instrument, soundIDs: sounds.map(\.id))
            record("kind", "\(instrument?.title ?? "Proposed instrument") for \(Self.describe(sounds))", undo: undo)
        }
        pendingSuggestionCount = (try? repository.pendingSuggestionCount()) ?? pendingSuggestionCount
        markCatalogChanged()
        refresh()
    }

    /// Track or sample, decided by hand (nil: back to the proposal). Logged and undoable.
    func setMusicRole(_ role: MusicRole?, for sounds: [Sound]) {
        guard let repository, !sounds.isEmpty else { return }
        perform {
            let undo = try repository.setRole(role, soundIDs: sounds.map(\.id))
            record("kind", "\(role?.title ?? "Proposed role") for \(Self.describe(sounds))", undo: undo)
        }
        pendingSuggestionCount = (try? repository.pendingSuggestionCount()) ?? pendingSuggestionCount
        markCatalogChanged()
        refresh()
    }

    // MARK: - Missing files

    func toggleShowMissing() {
        showMissing.toggle()
        if showMissing { showHidden = false }
        refresh()
    }

    /// Deletes every missing sound from the library, with its tags, stars, playlist entries and
    /// edited metadata. The audio files themselves are not touched.
    func removeMissingFiles() {
        guard let repository else { return }
        perform {
            let removed = try repository.removeMissing()
            record("missing", "Removed \(removed) missing sounds from the library")
        }
        markCatalogChanged()
        similarityIndex = nil
        embeddingIndex = [:]
        refresh()
    }

    /// Asks the user for the file a missing sound moved to, and points the sound at it.
    func relocate(_ sound: Sound) {
        guard let indexer else { return }
        let panel = NSOpenPanel()
        panel.title = "Locate “\(sound.fileName)”"
        panel.message = "Choose the file that this sound now lives in. It must be inside one of your library folders."
        panel.prompt = "Relocate"
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        // Start at the nearest folder that still exists.
        var folder = sound.url.deletingLastPathComponent()
        while folder.path != "/", !FileManager.default.fileExists(atPath: folder.path) {
            folder = folder.deletingLastPathComponent()
        }
        panel.directoryURL = folder
        guard panel.runModal() == .OK, let url = panel.url else { return }

        Task {
            do {
                try await indexer.relocate(soundID: sound.id, to: url)
            } catch {
                errorMessage = error.localizedDescription
            }
            markCatalogChanged()
            refresh()
            await analyzePending()
        }
    }

    /// Creates a playlist, adds `soundIDs` to it, and shows it.
    func createPlaylist(named name: String, adding soundIDs: [Int64] = []) {
        guard let repository else { return }
        perform {
            guard let id = try repository.createPlaylist(named: name) else { return }
            if !soundIDs.isEmpty { try repository.addToPlaylist(id, soundIDs: soundIDs) }
        }
        markCatalogChanged()
        refresh()
    }

    func addToPlaylist(_ sounds: [Sound], _ playlist: PlaylistInfo) {
        mutate { try $0.addToPlaylist(playlist.id, soundIDs: sounds.map(\.id)) }
    }

    /// Takes the sounds out of the playlist being viewed (the files and the library are untouched).
    func removeFromCurrentPlaylist(_ sounds: [Sound]) {
        guard let playlistID = selectedPlaylistID else { return }
        mutate { try $0.removeFromPlaylist(playlistID, soundIDs: sounds.map(\.id)) }
    }

    func deletePlaylist(_ playlist: PlaylistInfo) {
        mutate { try $0.deletePlaylist(playlist.id) }
    }

    /// "Remove": hide clips from the library. Files stay on disk and can be restored.
    func hide(_ sounds: [Sound]) {
        mutate { try $0.setHidden(true, soundIDs: sounds.map(\.id)) }
        record("hide", "Removed \(Self.describe(sounds)) from the library",
               undo: .setHidden(Dictionary(uniqueKeysWithValues: sounds.map { ($0.id, false) })))
    }

    func restore(_ sounds: [Sound]) {
        mutate { try $0.setHidden(false, soundIDs: sounds.map(\.id)) }
        record("hide", "Restored \(Self.describe(sounds))",
               undo: .setHidden(Dictionary(uniqueKeysWithValues: sounds.map { ($0.id, true) })))
    }

    /// Sets (or clears) the type of the sounds. Logged and undoable.
    func setKind(_ kind: SoundKind?, for sounds: [Sound]) {
        guard let repository, !sounds.isEmpty else { return }
        perform {
            let undo = try repository.setKind(kind, soundIDs: sounds.map(\.id))
            record("kind", "Type \(kind?.title ?? "none") for \(Self.describe(sounds))", undo: undo)
        }
        proposeRoles()
        markCatalogChanged()
        refresh()
    }

    /// “Door.wav” for one sound, “12 sounds” for several.
    static func describe(_ sounds: [Sound]) -> String {
        sounds.count == 1 ? "“\(sounds[0].fileName)”" : "\(sounds.count) sounds"
    }

    /// Carries out the alert that `prompt` describes.
    func submitPrompt(_ text: String) {
        guard let current = prompt else { return }
        prompt = nil
        switch current {
        case .renameTag(let tag): renameTag(tag, to: text)
        case .savePreset: savePreset(named: text)
        case .newPlaylist(let ids): createPlaylist(named: text, adding: ids)
        case .renamePlaylist(let playlist):
            mutate { try $0.renamePlaylist(playlist.id, to: text) }
        case .renameFolder(let node, _): renameFolder(node, to: text)
        case .smartListFromSentence: Task { await makeSmartList(from: text) }
        }
    }

    // MARK: - Apple Intelligence

    /// Apple Intelligence makes the rules of a smart list from a sentence; the list editor opens with them, so
    /// nothing is saved before the user has seen it.
    func makeSmartList(from sentence: String) async {
        let text = sentence.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        isThinking = true
        defer { isThinking = false }
        do {
            let list = try await AppleIntelligence.smartList(from: text)
            guard !list.rules.rules.isEmpty else {
                errorMessage = String(localized: "Apple Intelligence could not make rules from “\(text)”. Try other words, or make the list by hand.")
                return
            }
            editingList = ListDraft(id: nil, name: list.name, smart: true, rules: list.rules)
        } catch {
            errorMessage = String(localized: "Apple Intelligence could not answer: \(error.localizedDescription)")
        }
    }

    /// Natural-language search: Apple Intelligence turns the description into search words (in English, as most
    /// libraries are named), kept for this query; the ranking then uses them.
    func interpretQuery() async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Prefs.naturalLanguageEnabled, AppleIntelligence.isAvailable, text.count >= 3, interpretations[text] == nil else { return }
        guard let words = try? await AppleIntelligence.searchWords(for: text), !words.isEmpty else { return }
        interpretations[text] = words
        if query.trimmingCharacters(in: .whitespacesAndNewlines) == text { refresh() }
    }

    /// The search words Apple Intelligence made for the current query, if any.
    var interpretedWords: [String]? {
        Prefs.naturalLanguageEnabled ? interpretations[query.trimmingCharacters(in: .whitespacesAndNewlines)] : nil
    }

    // MARK: - Open in an application

    /// Opens the files with `app`; the app decides how to import them. Each of `soundIDs` counts one use when it worked.
    func send(_ urls: [URL], to app: DAWApp, soundIDs: [Int64]) async {
        if let error = await DAWLauncher.open(urls, with: app) {
            errorMessage = error
        } else {
            noteUse(soundIDs)
        }
    }

    /// One more use of each sound (Open in, dragged out of the list, exported), shown in the Uses column at once.
    func noteUse(_ soundIDs: [Int64]) {
        guard let repository, !soundIDs.isEmpty else { return }
        let now = Date()
        perform { try repository.recordUse(soundIDs, at: now) }
        patchSounds(Set(soundIDs)) { sound in
            sound.uses += 1
            sound.lastUsed = now
        }
    }

    /// The files of `sounds` that can be handed to another application (missing ones cannot).
    func availableURLs(_ sounds: [Sound]) -> [URL] {
        sounds.filter { !$0.missing }.map(\.url)
    }

    /// Lets the user pick any application, then sends the files to it.
    func sendChoosingApplication(_ urls: [URL], soundIDs: [Int64]) async {
        let panel = NSOpenPanel()
        panel.title = "Choose an application"
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        await send(urls, to: DAWApp(name: url.deletingPathExtension().lastPathComponent, url: url), soundIDs: soundIDs)
    }

    // MARK: - Metadata

    func saveMetadata(_ metadata: EmbeddedMetadata, for sound: Sound) {
        mutate { try $0.updateMetadata(metadata, for: sound.id) }
    }

    /// Saves a Get Info edit for one or several sounds: the fields changed (`change`), the recording and licence
    /// details of one sound (`recording`), tempo and key by hand (nil: unchanged).
    func saveInfo(_ change: SoundRepository.InfoChange, recording: RecordingInfo?, bpm: Double??, key: String??, for sounds: [Sound]) {
        guard let repository, !sounds.isEmpty, !change.isEmpty || recording != nil || bpm != nil || key != nil else { return }
        perform {
            try repository.updateInfo(change, for: sounds.map(\.id))
            if let recording, sounds.count == 1, let sound = sounds.first {
                try repository.saveRecordingInfo(recording, for: sound.id, includingLicence: true)
            }
            if bpm != nil || key != nil {
                for sound in sounds {
                    // what is not changed stays as it was set by hand, or as the analysis says
                    let ownBPM = sound.music?.bpmByHand == true ? sound.music?.bpm : nil
                    let ownKey = sound.music?.keyByHand == true ? sound.music?.key : nil
                    _ = try repository.setTempoAndKey(bpm: bpm ?? ownBPM, key: key ?? ownKey, for: sound.id)
                }
            }
        }
        record("metadata", sounds.count == 1 ? "Edited the details of “\(sounds[0].fileName)”" : "Edited the details of \(sounds.count) sounds")
        markCatalogChanged()
        refresh()
        if Prefs.naturalLanguageEnabled { Task { await embedPending() } }
    }

    /// Reads the file's own metadata again and drops the user's edits.
    func revertMetadata(for sound: Sound) {
        let fromFile = MetadataReader.read(url: sound.url)
        mutate { try $0.revertMetadata(fromFile, for: sound.id) }
    }

    // MARK: - Editing

    func toggleStar(_ sound: Sound) {
        mutate { try $0.setStarred(!sound.starred, for: sound.id) }
        record("star", "\(sound.starred ? "Removed the star from" : "Starred") “\(sound.fileName)”",
               undo: .setStarred([sound.id: sound.starred]))
    }

    /// Stars or unstars several sounds in one go (⌘S in the list: all starred when any was not).
    func setStarred(_ starred: Bool, for sounds: [Sound]) {
        let changing = sounds.filter { $0.starred != starred }
        guard !changing.isEmpty else { return }
        mutate { repository in
            for sound in changing { try repository.setStarred(starred, for: sound.id) }
        }
        record("star", "\(starred ? "Starred" : "Removed the star from") \(Self.describe(changing))",
               undo: .setStarred(Dictionary(uniqueKeysWithValues: changing.map { ($0.id, !starred) })))
    }

    /// Adds a tag to several sounds (the quick tag sheet).
    func addTag(_ name: String, to sounds: [Sound]) {
        let name = TagPath.normalized(name)
        let missing = sounds.filter { sound in
            !(tagsBySound[sound.id] ?? []).contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        guard !name.isEmpty, !missing.isEmpty else { return }
        mutate { repository in
            for sound in missing { try repository.addTag(named: name, to: sound.id) }
        }
        record("tag", "Tag “\(name)” added to \(Self.describe(missing))", undo: .removeTag(name: name, soundIDs: missing.map(\.id)))
    }

    func addTag(_ name: String, to sound: Sound) {
        let name = TagPath.normalized(name)
        guard !name.isEmpty else { return }
        let hadIt = (tagsBySound[sound.id] ?? []).contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        mutate { try $0.addTag(named: name, to: sound.id) }
        if !hadIt { record("tag", "Tag “\(name)” added to “\(sound.fileName)”", undo: .removeTag(name: name, soundIDs: [sound.id])) }
    }

    func removeTag(_ tag: Tag, from sound: Sound) {
        mutate { try $0.removeTag(tag.id, from: sound.id) }
        record("tag", "Tag “\(tag.name)” removed from “\(sound.fileName)”", undo: .addTag(name: tag.name, soundIDs: [sound.id]))
    }

    func renameTag(_ tag: Tag, to name: String) {
        mutate { try $0.renameTag(tag.id, to: name) }
    }

    func deleteTag(_ tag: Tag) {
        mutate { try $0.deleteTag(tag.id) }
    }

    /// Selects the file in a Finder window. Reports a missing file instead of opening its folder.
    func reveal(_ sound: Sound) {
        guard FileManager.default.fileExists(atPath: sound.path) else {
            errorMessage = String(localized: "File not found: \(sound.path)")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([sound.url])
    }

    /// Shows several files at once, selected in one Finder window.
    func reveal(_ sounds: [Sound]) {
        // Missing sounds are already marked as such in the list; they are skipped without a message.
        let sounds = sounds.filter { !$0.missing }
        let existing = sounds.filter { FileManager.default.fileExists(atPath: $0.path) }
        if existing.count < sounds.count {
            errorMessage = String(localized: "Some files were not found and were skipped.")
        }
        guard !existing.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(existing.map(\.url))
    }

    func assign(_ category: SoundCategory, to sound: Sound) {
        mutate { try $0.assignCategory(category.id, to: sound.id) }
        record("category", "Category \(category.code) given to “\(sound.fileName)”",
               undo: .unassignCategory(code: category.code, soundIDs: [sound.id]))
    }

    func unassign(_ category: SoundCategory, from sound: Sound) {
        mutate { try $0.unassignCategory(category.id, from: sound.id) }
        record("category", "Category \(category.code) taken from “\(sound.fileName)”",
               undo: .assignCategory(code: category.code, soundIDs: [sound.id]))
    }

    func addCategory(code: String, label: String) {
        mutate { try $0.addCategory(code: code, label: label) }
    }

    func deleteCategory(_ category: SoundCategory) {
        mutate { try $0.deleteCategory(category.id) }
    }

    func mutate(_ change: (SoundRepository) throws -> Void) {
        guard let repository else { return }
        perform { try change(repository) }
        markCatalogChanged()
        refresh()
        if Prefs.naturalLanguageEnabled { Task { await embedPending() } }
    }

    func perform(_ body: () throws -> Void) {
        do { try body() } catch { errorMessage = error.localizedDescription }
    }

    // MARK: - Scanning

    /// Indexes a folder the user just picked.
    func addFolder(_ url: URL) async {
        await prepareImport(url)
    }

    /// Rescans every folder already in the library (picks up new, changed and deleted files). What it found is
    /// kept for Library Health.
    /// `requested` is false for the check made by itself at launch, which runs at background priority.
    func rescanAll(requested: Bool = true) async {
        guard let paths = try? repository?.rootPaths() else { return }
        let started = Date()
        guard let outcome = await scan(paths, requested: requested) else { return }
        lastCheck = LibraryCheck(date: started, duration: Date().timeIntervalSince(started),
                                 scanned: outcome.scanned, notConnected: outcome.notConnected)
        PowerPolicy.releaseUnusedMemory()   // what the scan and the reloads after it no longer need
        await analyzePending()
        await embedPending()
    }

    /// Nil when a scan was already running. A folder on a disk that is not connected is skipped quietly: its
    /// sounds stay as they are, and the sidebar and Library Health say it is not connected.
    @discardableResult
    private func scan(_ paths: [String], suggest makeSuggestions: Bool = true, requested: Bool = true) async -> (scanned: [String], notConnected: [String])? {
        guard let indexer, !isScanning else { return nil }
        isScanning = true
        defer { isScanning = false }
        var scanned: [String] = [], notConnected: [String] = []

        for path in paths {
            let started = Date()
            let name = (path as NSString).lastPathComponent
            let activity = beginActivity(.scan, title: String(localized: "Scanning"), detail: name, unit: String(localized: "files"))
            do {
                let summary = try await indexer.index(folder: URL(fileURLWithPath: path), requested: requested) { [weak self] seen, expected in
                    Task { @MainActor [weak self] in self?.advanceActivity(activity, done: seen, total: expected) }
                }
                let changes = [(String(localized: "added"), summary.added), (String(localized: "updated"), summary.updated),
                               (String(localized: "moved"), summary.moved), (String(localized: "missing"), summary.missing)]
                    .filter { $0.1 > 0 }.map { "\(ListText.count($0.1)) \($0.0)" }
                finishActivity(activity, summary: String(localized: "Scanned \(name): \(changes.isEmpty ? String(localized: "nothing new") : changes.joined(separator: ", "))"))
                if makeSuggestions, summary.added > 0, let repository {
                    let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                    if let rootID = try repository.libraryRoots().first(where: { $0.path == resolved })?.id {
                        await suggest(rootID: rootID, since: started)
                    }
                }
                if summary.added + summary.updated + summary.moved + summary.missing > 0 {
                    record("scan", "Scanned \((path as NSString).lastPathComponent): \(summary.added) added, "
                        + "\(summary.updated) updated, \(summary.moved) moved, \(summary.missing) missing")
                }
                scanned.append(name)
            } catch IndexError.folderNotFound {
                finishActivity(activity, summary: String(localized: "\(name) is not connected: left as it was"))
                notConnected.append(name)
            } catch {
                finishActivity(activity, summary: String(localized: "Could not scan \(name)"))
                errorMessage = error.localizedDescription
            }
            proposeRoles()   // files read again (their tags may have changed) are placed again
            markCatalogChanged()
            refresh()
        }
        applyFreesoundCredits()
        return (scanned, notConnected)
    }

    // MARK: - Freesound

    /// A file downloaded from Freesound: its author and licence go to the catalogue once a scan has it.
    func noteFreesoundDownload(_ file: URL, sound: FreesoundSound) {
        var credits = UserDefaults.standard.dictionary(forKey: Prefs.freesoundCredits) as? [String: [String]] ?? [:]
        credits[file.resolvingSymlinksInPath().standardizedFileURL.path] = [sound.sourceText, "\(sound.licenseName) (\(sound.license))"]
        UserDefaults.standard.set(credits, forKey: Prefs.freesoundCredits)
    }

    /// Brings a download into the library: rescans its scanned folder, or, outside them, offers to import its folder.
    /// True when it is in the library now.
    @discardableResult
    func importFreesoundDownload(_ file: URL) async -> Bool {
        guard let repository, let roots = try? repository.libraryRoots() else { return false }
        if let root = roots.first(where: { LibraryPath.isInside(file.path, root: $0.path) }) {
            await scan([root.path])
            return true
        }
        await addFolder(file.deletingLastPathComponent())
        return false
    }

    /// Adds an online library, or changes the one with the same id, and shows it.
    func saveOnlineLibrary(_ online: OnlineLibrary) {
        if let index = onlineLibraries.firstIndex(where: { $0.id == online.id }) {
            onlineLibraries[index] = online
        } else {
            onlineLibraries.append(online)
        }
        OnlineLibraries.save(onlineLibraries)
        isShowingBench = false
        onlineLibrary = online
    }

    func removeOnlineLibrary(_ online: OnlineLibrary) {
        onlineLibraries.removeAll { $0.id == online.id }
        OnlineLibraries.save(onlineLibraries)
        if onlineLibrary?.id == online.id { onlineLibrary = nil }
    }

    /// A file downloaded from a website: its source is kept for the catalogue (as for Freesound), then it comes in.
    func importOnlineDownload(_ file: URL, from online: OnlineLibrary) async {
        var credits = UserDefaults.standard.dictionary(forKey: Prefs.freesoundCredits) as? [String: [String]] ?? [:]
        credits[file.resolvingSymlinksInPath().standardizedFileURL.path] = [
            "\(online.name) · \(online.url.absoluteString)", String(localized: "See the terms of \(online.name)"),
        ]
        UserDefaults.standard.set(credits, forKey: Prefs.freesoundCredits)
        record("online", String(localized: "Downloaded “\(file.lastPathComponent)” from \(online.name)"))
        await importFreesoundDownload(file)
    }

    private func applyFreesoundCredits() {
        guard let repository,
              let credits = UserDefaults.standard.dictionary(forKey: Prefs.freesoundCredits) as? [String: [String]], !credits.isEmpty,
              let applied = try? repository.applyCredits(credits), !applied.isEmpty else { return }
        UserDefaults.standard.set(credits.filter { !applied.contains($0.key) }, forKey: Prefs.freesoundCredits)
        markCatalogChanged()
    }

    // MARK: - Library health

    /// What needs a look: folders not connected, missing files, and new and changed sounds not seen yet.
    var healthIssueCount: Int {
        volumes.values.filter { $0 == .unavailable }.count + missingCount + newSinceSeen + changedSinceSeen
    }

    func show(_ filter: ChangeFilter) {
        clearFilters()
        changeFilter = filter
        isShowingHealth = false
        refresh()
    }

    func clearChangeFilter() {
        changeFilter = nil
        refresh()
    }

    /// The new and changed sounds have been looked at: counting starts again from now.
    func markChangesSeen() {
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: Prefs.healthSeenAt)
        if changeFilter != nil { changeFilter = nil }
        refresh()
    }

    /// Asks for a folder and looks through it, subfolders included, for the files of the missing sounds.
    func searchForMissing() {
        guard let repository, let wanted = try? repository.missingWanted(), !wanted.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.title = "Search for Missing Files"
        panel.message = "Choose a folder to look through, with everything inside it, for the \(ListText.count(wanted.count)) missing files."
        panel.prompt = "Search"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        Task {
            let activity = beginActivity(.scan, title: String(localized: "Searching for missing files"), detail: folder.lastPathComponent, unit: String(localized: "files"))
            let matches = await Task.detached(priority: .userInitiated) {
                MissingFinder.find(wanted, in: folder) { looked in
                    Task { @MainActor in self.advanceActivity(activity, done: looked) }
                }
            }.value
            finishActivity(activity, summary: String(localized: "Found \(ListText.count(matches.count)) of \(ListText.count(wanted.count)) missing files"))
            let roots = (try? repository.libraryRoots()) ?? []
            let inside = matches.filter { match in roots.contains { LibraryPath.isInside(match.url.path, root: $0.path) } }
            missingSearch = MissingSearch(folder: folder, wanted: wanted.count, matches: inside,
                                          outside: matches.count - inside.count)
        }
    }

    /// Looks for the same Music track in several files (Full analysis must have run) and opens the duplicates window.
    func findDuplicates() {
        guard let repository, !isFindingDuplicates else { return }
        isFindingDuplicates = true
        Task {
            defer { isFindingDuplicates = false }
            let groups = await Task.detached(priority: .userInitiated) { try? repository.duplicateGroups() }.value ?? []
            var filters = SearchFilters()
            filters.soundIDs = Set(groups.flatMap { $0 })
            let found = (try? repository.search(SearchQuery(), filters: filters, limit: 1_000_000)) ?? []
            let byID = Dictionary(uniqueKeysWithValues: found.map { ($0.id, $0) })
            duplicates = groups.map { $0.compactMap { byID[$0] } }.filter { $0.count > 1 }
            record("duplicates", "Found \(duplicates?.count ?? 0) Music tracks in more than one file")
        }
    }

    /// Takes the other copies of each group out of the library (hidden, files untouched; Hidden Clips gives them back).
    func keepOnly(_ keepers: [Sound], of groups: [[Sound]]) {
        let keep = Set(keepers.map(\.id))
        let others = groups.flatMap { $0 }.filter { !keep.contains($0.id) }
        guard !others.isEmpty else { return }
        hide(others)
        duplicates = duplicates?.compactMap { group in
            groups.contains(group) ? nil : group
        }
    }

    /// Points every found sound at its file, in one go.
    func relocateAll(_ search: MissingSearch) {
        missingSearch = nil
        guard let indexer, !search.matches.isEmpty else { return }
        Task {
            var done = 0, failed = 0
            for match in search.matches {
                do {
                    try await indexer.relocate(soundID: match.soundID, to: match.url)
                    done += 1
                } catch {
                    failed += 1
                }
            }
            record("missing", "Found again \(done) missing files in \(search.folder.lastPathComponent)"
                   + (failed > 0 ? " (\(failed) could not be relocated)" : ""))
            markCatalogChanged()
            refresh()
            await analyzePending()
        }
    }
}

/// What the last check of every folder found.
struct LibraryCheck {
    let date: Date
    let duration: TimeInterval
    let scanned: [String]
    let notConnected: [String]
}

/// Library Health's "Show": the sounds added, or changed, since a moment.
struct ChangeFilter: Equatable {
    var added: Date?
    var changed: Date?
}

/// A search for missing files: what it found inside the library's folders, and how many it found outside them
/// (those cannot be relocated until their folder is imported).
struct MissingSearch: Identifiable {
    let id = UUID()
    let folder: URL
    let wanted: Int
    let matches: [MissingFinder.Match]
    let outside: Int
}
