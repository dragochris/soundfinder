import AppKit
import SwiftUI

/// The sound list as an AppKit table (a Finder-style list view). SwiftUI's `Table` rebuilt every row view's
/// bookkeeping whenever the list changed, which took seconds at 96 000 sounds; this one only ever builds the
/// rows on screen, and it can colour its rows the way the app wants (see `SoundRowView`).
struct SoundList: NSViewRepresentable {
    @Binding var selectedIDs: Set<Int64>
    let library: LibraryViewModel
    let player: AudioPlayer
    /// The list, or what it shows, changed: load again.
    let revision: Int
    /// Some sounds were edited in place (a rating, a label): refresh the rows on screen.
    let patchRevision: Int
    /// The sounds painted blue: the one playing and the one shown in the player.
    let currentIDs: Set<Int64>
    let showsMatch: Bool
    /// Text and icon size (Settings ▸ General ▸ List and sidebar).
    let appearance: ListAppearance
    /// Music has its own columns (order, widths, which are shown), apart from every other list.
    var layout: ColumnLayout.Name = .general

    func makeCoordinator() -> SoundListCoordinator { SoundListCoordinator(library: library, player: player) }

    func makeNSView(context: Context) -> NSScrollView { context.coordinator.makeScrollView() }

    /// The list takes whatever room it is given. Without this SwiftUI asks the table for its ideal size, which
    /// is the height of every row (96 000 of them) and makes each layout of the window take seconds.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 600, height: proposal.height ?? 300)
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.update(
            selectedIDs: $selectedIDs, revision: revision, patchRevision: patchRevision,
            currentIDs: currentIDs, showsMatch: showsMatch, appearance: appearance, layout: layout)
    }
}

final class SoundListCoordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private let library: LibraryViewModel
    private let player: AudioPlayer
    private var selectedIDs: Binding<Set<Int64>> = .constant([])
    private(set) var tableView: SoundNSTableView?

    /// What the table shows, in order, and where each sound is.
    private var rows: [Sound] = []
    private var index: [Int64: Int] = [:]
    private var revision = -1
    private var patchRevision = 0
    private var currentIDs: Set<Int64> = []
    private var showsMatch = false
    private var appearance = ListAppearance.current
    private var didFit = false
    private var layout = ColumnLayout.Name.general
    /// While a layout is being put on the table, its column moves and resizes are not saved.
    private var isApplyingLayout = false
    private var sortColumn: String?
    private var sortAscending = true
    private var sortTask: Task<Void, Never>?
    /// Selection changes made by the code must not be reported back as the user's.
    private var isSettingSelection = false
    private let headerMenu = NSMenu()

    /// Lists up to this long are sorted on the spot; longer ones in the background.
    private let sortOnTheSpotLimit = 4_000

    init(library: LibraryViewModel, player: AudioPlayer) {
        self.library = library
        self.player = player
        super.init()
    }

    // MARK: - Building

    func makeScrollView() -> NSScrollView {
        let table = SoundNSTableView()
        tableView = table
        table.dataSource = self
        table.delegate = self
        table.style = .fullWidth
        table.rowHeight = appearance.rowHeight
        table.intercellSpacing = NSSize(width: 4, height: 0)
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.allowsColumnSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.gridStyleMask = []
        table.focusRingType = .none
        table.setDraggingSourceOperationMask(.copy, forLocal: false)
        table.target = self
        table.doubleAction = #selector(rowDoubleClicked)
        table.onSpace = { [weak self] in self?.togglePlayback() }
        table.onRating = { [weak self] value in
            guard let self else { return }
            self.library.setRating(value, for: self.selectedSounds())
        }
        table.onLabel = { [weak self] value in
            guard let self else { return }
            self.library.setLabel(value == 0 ? nil : ColorLabel(rawValue: value), for: self.selectedSounds())
        }
        table.onStar = { [weak self] in
            guard let self else { return }
            let sounds = self.selectedSounds()
            self.library.setStarred(!sounds.allSatisfy(\.starred), for: sounds)
        }
        table.onTag = { [weak self] in
            guard let self else { return }
            self.library.taggingSounds = self.selectedSounds()
        }
        table.onRemove = { [weak self] in
            guard let self else { return }
            let sounds = self.selectedSounds()
            if !sounds.isEmpty, !self.library.showHidden { self.library.hide(sounds) }
        }
        table.menuForRow = { [weak self] row in self?.contextMenu() }
        library.stepSelection = { [weak self] id, offset in self?.step(from: id, by: offset) }

        for spec in ListColumn.all {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(spec.id))
            column.title = spec.title
            column.headerCell.alignment = spec.alignment
            switch spec.width {
            case .fixed(let width):
                column.width = width
                column.minWidth = width
                column.maxWidth = width
                column.resizingMask = []
            case .flexible(let minimum, let ideal, let grows):
                column.width = ideal
                column.minWidth = minimum
                column.maxWidth = 3_000
                column.resizingMask = grows ? [.userResizingMask, .autoresizingMask] : .userResizingMask
            }
            if ListSort.isSortable(spec.id) { column.sortDescriptorPrototype = NSSortDescriptor(key: spec.id, ascending: true) }
            column.isHidden = spec.hiddenByDefault
            table.addTableColumn(column)
        }
        // After the columns exist: the order, widths and hidden columns the user left. Kept by the app, one
        // layout for Music and one for everything else; the table's own autosave is read once, from before.
        if let saved = ColumnLayout.load(.general) {
            apply(saved, to: table)
        } else {
            table.autosaveName = "SoundList"
            table.autosaveTableColumns = true
            table.autosaveName = nil
            ColumnLayout.capture(table).save(.general)
        }
        // The order is not kept between launches: results start ranked by relevance, as a search expects.
        table.sortDescriptors = []

        headerMenu.delegate = self
        table.headerView?.menu = headerMenu

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    @objc private func scrolled() { tableView?.refreshHover() }

    // MARK: - Updating from SwiftUI

    func update(selectedIDs binding: Binding<Set<Int64>>, revision newRevision: Int, patchRevision newPatch: Int,
                currentIDs newCurrent: Set<Int64>, showsMatch newShowsMatch: Bool, appearance newAppearance: ListAppearance,
                layout newLayout: ColumnLayout.Name) {
        selectedIDs = binding
        if newLayout != layout, let table = tableView {
            ColumnLayout.capture(table).save(layout)
            layout = newLayout
            let general = ColumnLayout.load(.general) ?? ColumnLayout.capture(table)
            apply(ColumnLayout.load(newLayout) ?? (newLayout == .club ? ColumnLayout.defaultClub(from: general)
                : newLayout == .music ? ColumnLayout.defaultMusic(from: general) : general), to: table)
        }
        if newAppearance != appearance, let table = tableView {
            appearance = newAppearance
            table.rowHeight = newAppearance.rowHeight
            isSettingSelection = true
            table.reloadData()
            applySelection(binding.wrappedValue, alreadyGuarded: true)
            isSettingSelection = false
        }
        if newShowsMatch != showsMatch {
            showsMatch = newShowsMatch
            tableView?.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("match"))?.isHidden = !newShowsMatch
        }
        if !didFit, let table = tableView, table.bounds.width > 0 {
            // First time with a width: let the flexible columns share it instead of scrolling sideways.
            didFit = true
            DispatchQueue.main.async { table.sizeToFit() }
        }
        if newRevision != revision {
            revision = newRevision
            patchRevision = newPatch
            loadRows()
        } else if newPatch != patchRevision {
            patchRevision = newPatch
            reloadVisibleRows()
        } else {
            applySelection(binding.wrappedValue)
        }
        setCurrent(newCurrent)
    }

    /// Takes the library's list, in its own order or sorted by the chosen column.
    private func loadRows() {
        sortTask?.cancel()
        let source = library.sounds
        guard let column = sortColumn, ListSort.isSortable(column) else {
            install(rows: source, index: library.soundIndex)
            return
        }
        let ascending = sortAscending
        if source.count <= sortOnTheSpotLimit {
            let sorted = ListSort.sorted(source, by: column, ascending: ascending)
            install(rows: sorted.rows, index: sorted.index)
            return
        }
        // Big list: keep showing the current rows until the sorted ones are ready.
        sortTask = Task { [weak self] in
            let sorted = await Task.detached(priority: .userInitiated) {
                ListSort.sorted(source, by: column, ascending: ascending)
            }.value
            guard !Task.isCancelled else { return }
            self?.install(rows: sorted.rows, index: sorted.index)
        }
    }

    private func install(rows newRows: [Sound], index newIndex: [Int64: Int]) {
        guard let table = tableView else { return }
        let before = (count: rows.count, first: rows.first?.id, last: rows.last?.id)
        rows = newRows
        index = newIndex
        isSettingSelection = true
        table.reloadData()
        applySelection(selectedIDs.wrappedValue, alreadyGuarded: true)
        isSettingSelection = false
        let sameList = before.count == rows.count && before.first == rows.first?.id && before.last == rows.last?.id
        if !sameList {
            // A different list: show the selection if there is one, else the top (as opening a folder in the Finder).
            if let first = table.selectedRowIndexes.first { table.scrollRowToVisible(first) } else { table.scrollRowToVisible(0) }
        }
    }

    private func reloadVisibleRows() {
        guard let table = tableView else { return }
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0 else { return }
        isSettingSelection = true
        table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<(visible.location + visible.length)),
                         columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
        isSettingSelection = false
        // a label set from the keyboard colours its row at once
        for row in visible.location..<(visible.location + visible.length) {
            (table.rowView(atRow: row, makeIfNecessary: false) as? SoundRowView)?.labelColor = sound(at: row)?.label.map { NSColor($0.color) }
        }
    }

    private func applySelection(_ ids: Set<Int64>, alreadyGuarded: Bool = false) {
        guard let table = tableView else { return }
        var wanted = IndexSet()
        for id in ids { if let row = index[id] { wanted.insert(row) } }
        guard table.selectedRowIndexes != wanted else { return }
        if alreadyGuarded {
            table.selectRowIndexes(wanted, byExtendingSelection: false)
        } else {
            isSettingSelection = true
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            isSettingSelection = false
        }
    }

    /// The mini player's previous and next: the row `offset` away from the sound's row (or the selected one),
    /// selected and scrolled into view.
    private func step(from id: Int64?, by offset: Int) -> Sound? {
        guard let table = tableView, !rows.isEmpty else { return nil }
        let start = id.flatMap { index[$0] } ?? table.selectedRowIndexes.first ?? -1
        let row = min(max(start + offset, 0), rows.count - 1)
        guard row != start else { return nil }
        let sound = rows[row]
        selectedIDs.wrappedValue = [sound.id]
        applySelection([sound.id])
        table.scrollRowToVisible(row)
        return sound
    }

    private func setCurrent(_ ids: Set<Int64>) {
        guard ids != currentIDs, let table = tableView else { return }
        let changed = ids.symmetricDifference(currentIDs)
        currentIDs = ids
        for id in changed {
            if let row = index[id] { (table.rowView(atRow: row, makeIfNecessary: false) as? SoundRowView)?.isCurrent = ids.contains(id) }
        }
    }

    // MARK: - Data source

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    /// What to show for a row: the library's current version of the sound (an edit may be newer than the sorted copy).
    private func sound(at row: Int) -> Sound? {
        guard rows.indices.contains(row) else { return nil }
        return library.sound(withID: rows[row].id) ?? rows[row]
    }

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard let sound = sound(at: row), !sound.missing else { return nil }
        return NSURL(fileURLWithPath: sound.path)   // a file dragged to the Finder, a DAW, any app
    }

    /// The sounds being dragged out: each counts one use if the drag ends in another place that takes it.
    private var draggedIDs: [Int64] = []

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, willBeginAt screenPoint: NSPoint,
                   forRowIndexes rowIndexes: IndexSet) {
        draggedIDs = rowIndexes.compactMap { sound(at: $0) }.filter { !$0.missing }.map(\.id)
    }

    func tableView(_ tableView: NSTableView, draggingSession session: NSDraggingSession, endedAt screenPoint: NSPoint,
                   operation: NSDragOperation) {
        if !operation.isEmpty { library.noteUse(draggedIDs) }
        draggedIDs = []
    }

    /// Typing a name jumps to it, as in the Finder.
    func tableView(_ tableView: NSTableView, typeSelectStringFor tableColumn: NSTableColumn?, row: Int) -> String? {
        sound(at: row)?.listName
    }

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        sortColumn = tableView.sortDescriptors.first?.key
        sortAscending = tableView.sortDescriptors.first?.ascending ?? true
        loadRows()
    }

    // MARK: - Delegate: rows and cells

    private static let rowIdentifier = NSUserInterfaceItemIdentifier("soundRow")

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = (tableView.makeView(withIdentifier: Self.rowIdentifier, owner: nil) as? SoundRowView) ?? {
            let created = SoundRowView()
            created.identifier = Self.rowIdentifier
            return created
        }()
        view.isCurrent = rows.indices.contains(row) && currentIDs.contains(rows[row].id)
        view.isHovered = (tableView as? SoundNSTableView)?.hoveredRow == row
        view.labelColor = sound(at: row)?.label.map { NSColor($0.color) }
        return view
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let spec = ListColumn.byID[tableColumn.identifier.rawValue],
              let sound = sound(at: row) else { return nil }
        let identifier = tableColumn.identifier
        func reused<Cell: NSTableCellView>(_ type: Cell.Type) -> Cell {
            if let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? Cell { return cell }
            let cell = Cell()
            cell.identifier = identifier
            return cell
        }
        switch spec.kind {
        case .text:
            let cell = reused(TextCell.self)
            cell.configure(spec.text(sound, library), column: spec, dimmed: sound.missing, tooltip: spec.tooltip?(sound, library),
                           color: spec.color?(sound, library))
            return cell
        case .name:
            let cell = reused(NameCell.self)
            cell.configure(sound)
            return cell
        case .controls:
            let cell = reused(HostingCell.self)
            cell.configure(SoundControls(sound: sound).padding(.leading, 8), dimmed: false)
            return cell
        case .rating:
            let cell = reused(HostingCell.self)
            let library = library
            cell.configure(
                RatingView(rating: sound.rating) { library.setRating($0, for: [sound]) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity), dimmed: sound.missing)
            return cell
        case .actions:
            let cell = reused(HostingCell.self)
            cell.configure(SoundActions(sound: sound), dimmed: false)
            return cell
        case .waveform:
            let cell = reused(HostingCell.self)
            cell.configure(WaveformThumbnail(sound: sound).padding(.horizontal, 2), dimmed: sound.missing)
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isSettingSelection, let table = tableView else { return }
        let ids = Set(table.selectedRowIndexes.compactMap { rows.indices.contains($0) ? rows[$0].id : nil })
        if ids != selectedIDs.wrappedValue { selectedIDs.wrappedValue = ids }
    }

    // MARK: - Actions

    @objc private func rowDoubleClicked() {
        guard let table = tableView, table.clickedRow >= 0, let sound = sound(at: table.clickedRow) else { return }
        // the first click may already have started it (Auto Play): a double-click only ever plays
        if !player.isPlaying(sound) { player.play(sound) }
    }

    private func selectedSounds() -> [Sound] {
        guard let table = tableView else { return [] }
        return table.selectedRowIndexes.compactMap { sound(at: $0) }
    }

    private func togglePlayback() {
        let selected = selectedSounds()
        if selected.count == 1, let sound = selected.first { player.toggle(sound) }
    }

    /// The right-click menu for the selected sounds: the same items as the ⋯ button, rating and label first.
    private func contextMenu() -> NSMenu? {
        let targets = selectedSounds()
        guard !targets.isEmpty else { return nil }
        return NSHostingMenu(rootView: SoundContextMenu(sounds: targets))
    }

    // MARK: - Header menu: show and hide columns

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === headerMenu, let table = tableView else { return }
        menu.removeAllItems()
        let relevance = NSMenuItem(title: "Sort by Relevance", action: #selector(sortByRelevance), keyEquivalent: "")
        relevance.target = self
        relevance.state = table.sortDescriptors.isEmpty ? .on : .off
        menu.addItem(relevance)
        menu.addItem(.separator())
        // the columns that matter in this room first, the others in a few groups: a short menu, not 40 words
        func item(_ id: String) -> NSMenuItem? {
            guard let spec = ListColumn.byID[id], spec.canHide else { return nil }
            let item = NSMenuItem(title: spec.title, action: #selector(toggleColumn(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = spec.id
            item.state = (table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(spec.id))?.isHidden ?? true) ? .off : .on
            return item
        }
        let main = ColumnMenu.main(for: layout)
        for id in main { if let item = item(id) { menu.addItem(item) } }
        menu.addItem(.separator())
        for group in ColumnMenu.groups {
            let items = group.ids.filter { !main.contains($0) }.compactMap(item)
            guard !items.isEmpty else { continue }
            let submenu = NSMenu(title: group.title)
            items.forEach(submenu.addItem)
            let holder = NSMenuItem(title: group.title, action: nil, keyEquivalent: "")
            holder.submenu = submenu
            menu.addItem(holder)
        }
    }

    /// Back to the order the search gave (best match first, or by name when browsing).
    @objc private func sortByRelevance() { tableView?.sortDescriptors = [] }

    @objc private func toggleColumn(_ item: NSMenuItem) {
        guard let table = tableView, let id = item.representedObject as? String,
              let column = table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier(id)) else { return }
        column.isHidden.toggle()
        ColumnLayout.capture(table).save(layout)
    }

    func tableViewColumnDidMove(_ notification: Notification) { saveLayout() }
    func tableViewColumnDidResize(_ notification: Notification) { saveLayout() }

    private func saveLayout() {
        guard !isApplyingLayout, let table = tableView else { return }
        ColumnLayout.capture(table).save(layout)
    }

    private func apply(_ saved: ColumnLayout, to table: NSTableView) {
        isApplyingLayout = true
        defer { isApplyingLayout = false }
        saved.apply(to: table, shownIfNew: layout.shownColumns)
        // the match column only shows with similarity results, whatever the layout says
        table.tableColumn(withIdentifier: NSUserInterfaceItemIdentifier("match"))?.isHidden = !showsMatch
    }
}

/// The right-click menu of a row.
struct SoundContextMenu: View {
    let sounds: [Sound]
    @Environment(\.library) private var library
    @Environment(\.player) private var player

    var body: some View {
        if sounds.count == 1, let first = sounds.first {
            Button(player.isPlaying(first) ? "Pause" : "Play") { player.toggle(first) }
                .disabled(first.missing)
            Button(first.starred ? "Remove Star" : "Star") { library.toggleStar(first) }
        }
        RatingAndLabelMenus(sounds: sounds)
        Divider()
        SoundActionMenuItems(sounds: sounds)
    }
}

/// How the columns are offered in the header's menu: the ones each room uses at the top, the rest in groups.
enum ColumnMenu {
    static func main(for layout: ColumnLayout.Name) -> [String] {
        switch layout {
        case .club: return ["artist", "album", "genre", "year", "bpm", "players", "duration", "rating", "waveform"]
        case .music: return ["instrument", "pack", "bpm", "duration", "rating", "tags", "waveform"]
        case .general: return ["duration", "kind", "description", "rating", "tags", "categories", "waveform"]
        }
    }

    /// Every column that can be hidden is in one of these (or at the top).
    static let groups: [(title: String, ids: [String])] = [
        (String(localized: "Music"), ["artist", "album", "genre", "year", "bpm", "quality", "instrument", "pack"]),
        (String(localized: "Description"), ["kind", "description", "tags", "categories", "rating", "uses"]),
        (String(localized: "Sound"), ["loudness", "truePeak", "loudnessRange", "crest", "brightness", "waveform"]),
        (String(localized: "Recording"), ["scene", "take", "source", "microphone", "location", "licence", "recorded"]),
        (String(localized: "File"), ["duration", "format", "sampleFormat", "channels", "size", "modified", "added", "folder", "library", "players"]),
    ]
}

/// The columns of the list as the user left them: order, widths of the resizable ones, and which are hidden.
struct ColumnLayout: Codable, Equatable {
    /// `general` for most lists, `music` for Music and the Studio room, `club` for the Club room.
    enum Name: String {
        case general, music, club

        /// The columns this layout shows at first, also when it was saved before they existed.
        var shownColumns: Set<String> {
            switch self {
            case .general: return []
            case .music: return ["bpm", "quality", "instrument", "pack"]
            case .club: return ["artist", "album", "genre", "year", "bpm", "players"]
            }
        }
    }

    var order: [String]
    var widths: [String: Double]
    var hidden: [String]

    static func key(_ name: Name) -> String { "listColumns.\(name.rawValue)" }

    static func load(_ name: Name, _ defaults: UserDefaults = .standard) -> ColumnLayout? {
        defaults.data(forKey: key(name)).flatMap { try? JSONDecoder().decode(ColumnLayout.self, from: $0) }
    }

    func save(_ name: Name, _ defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(self), forKey: Self.key(name))
    }

    static func capture(_ table: NSTableView) -> ColumnLayout {
        let columns = table.tableColumns
        return ColumnLayout(
            order: columns.map(\.identifier.rawValue),
            widths: Dictionary(uniqueKeysWithValues: columns.filter { !$0.resizingMask.isEmpty }.map { ($0.identifier.rawValue, Double($0.width)) }),
            hidden: columns.filter(\.isHidden).map(\.identifier.rawValue))
    }

    /// Music (and Studio) the first time: the other lists' layout, with tempo and key, the quality, the instrument and
    /// the pack shown.
    static func defaultMusic(from general: ColumnLayout) -> ColumnLayout {
        var layout = general
        layout.hidden.removeAll { Name.music.shownColumns.contains($0) }
        return layout
    }

    /// Club the first time: the other lists' layout as a music collection: name, artist, album, genre, year, tempo
    /// and key, duration, rating, tags; the sound-effects columns hidden.
    static func defaultClub(from general: ColumnLayout) -> ColumnLayout {
        var layout = general
        let shown = ["artist", "album", "genre", "year", "bpm", "players"]
        let hidden = ["description", "categories", "channels", "sampleFormat", "loudness", "library", "quality"]
        layout.hidden.removeAll { shown.contains($0) }
        layout.hidden += hidden.filter { !layout.hidden.contains($0) }
        // the collection right after the name (also when the other lists' layout is older than these columns)
        layout.order.removeAll { shown.contains($0) }
        let after = (layout.order.firstIndex(of: "name") ?? 0) + 1
        layout.order.insert(contentsOf: shown, at: min(after, layout.order.count))
        return layout
    }

    /// `shownIfNew`: columns this layout does not know (added after it was saved) that it shows at first.
    func apply(to table: NSTableView, shownIfNew: Set<String> = []) {
        for (target, id) in order.enumerated() {
            let current = table.column(withIdentifier: NSUserInterfaceItemIdentifier(id))
            if current >= 0, current != target, target < table.numberOfColumns { table.moveColumn(current, toColumn: target) }
        }
        for column in table.tableColumns {
            let id = column.identifier.rawValue
            // a column added after this layout was saved starts as it would in a new one
            column.isHidden = order.contains(id) ? hidden.contains(id)
                : shownIfNew.contains(id) ? false : ListColumn.byID[id]?.hiddenByDefault ?? false
            if let width = widths[id], !column.resizingMask.isEmpty { column.width = CGFloat(width) }
        }
    }
}
