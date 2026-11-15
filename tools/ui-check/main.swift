import AppKit
import SwiftUI

// Checks the sound list and the window without showing anything: the real ContentView in an off-screen window,
// on the catalogue given by SOUNDFINDER_DATA_DIR. It measures how long the main thread is stalled when the list
// changes, and tries the list's hover, colours, selection, context menu, header menu and sorting.
// Run it with tools/ui-check/run.sh on a COPY of a catalogue (the app writes to it).

/// A thread that asks the main thread to answer every 10 ms and records the longest wait: the longest stall.
final class Watchdog {
    private let lock = NSLock()
    private var worst = 0.0
    private var running = false

    var longest: Double { lock.lock(); defer { lock.unlock() }; return worst }

    func start() {
        lock.lock(); worst = 0; lock.unlock()
        guard !running else { return }
        running = true
        Thread.detachNewThread { [self] in
            while running {
                let sent = CFAbsoluteTimeGetCurrent()
                let answered = DispatchSemaphore(value: 0)
                DispatchQueue.main.async { answered.signal() }
                answered.wait()
                let wait = (CFAbsoluteTimeGetCurrent() - sent) * 1000
                lock.lock(); worst = max(worst, wait); lock.unlock()
                usleep(10_000)
            }
        }
    }

    func stop() { running = false; usleep(20_000) }
}

/// Runs the main run loop (and the window's layout and display, as a real window would) until `condition` or the time is up.
func spin(_ seconds: Double, until condition: () -> Bool = { false }, window: NSWindow) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end, !condition() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
        window.contentView?.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
    }
}

func findTable(_ view: NSView) -> SoundNSTableView? {
    if let table = view as? SoundNSTableView { return table }
    for subview in view.subviews { if let found = findTable(subview) { return found } }
    return nil
}

func findSurface(_ view: NSView) -> WaveformSurfaceView? {
    if let surface = view as? WaveformSurfaceView { return surface }
    for subview in view.subviews { if let found = findSurface(subview) { return found } }
    return nil
}

/// The sidebar's list (the outline view inside the split view's first pane).
func findSidebar(_ view: NSView) -> NSView? {
    if let outline = view as? NSOutlineView, !(outline is SoundNSTableView) { return outline.enclosingScrollView }
    for subview in view.subviews { if let found = findSidebar(subview) { return found } }
    return nil
}

func menuTitles(_ menu: NSMenu, depth: Int = 0) -> [String] {
    menu.items.flatMap { item -> [String] in
        let title = item.isSeparatorItem ? "—" : item.title
        return [String(repeating: "  ", count: depth) + title] + (item.submenu.map { menuTitles($0, depth: depth + 1) } ?? [])
    }
}

var failures = 0
func check(_ condition: Bool, _ message: String) {
    print(condition ? "  ok   " : "  FAIL ", message)
    if !condition { failures += 1 }
}

@main struct UICheck {
    static let stallLimit = 400.0   // ms, on a Debug build

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        // The check has its own preferences: answer the first-launch question so its sheet does not cover the window.
        if Prefs.chosenLevel == nil { Prefs.apply(.basic) }
        UserDefaults.standard.set(true, forKey: Prefs.roomsChosen)   // no first-launch question over the window
        UserDefaults.standard.removeObject(forKey: Prefs.room)        // start in the default room, not the last run's
        let library = LibraryViewModel.shared
        let startRoom = library.room
        let player = AudioPlayer.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: ContentView().environment(\.library, library).environment(\.player, player))
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))   // on no screen
        window.orderBack(nil)

        spin(120, until: { library.totalCount > 0 && !library.isRefreshing && !library.sounds.isEmpty }, window: window)
        spin(2, window: window)
        let total = library.sounds.count
        guard total > 0, var table = findTable(window.contentView!), let first = library.sounds.first else {
            print("FAIL no sounds or no table (room \(library.room.rawValue), \(library.totalCount) in all, \(library.sounds.count) listed, page \(String(describing: library.importPage)))"); exit(1)
        }
        print("catalogue: \(total) sounds")
        check(table.numberOfRows == total, "the table has one row per sound (\(table.numberOfRows))")

        let watchdog = Watchdog()
        func stall(_ what: String, limit: Double = stallLimit) {
            let worst = watchdog.longest
            print(String(format: "  %@: longest main-thread stall %.0f ms", what, worst))
            check(worst < limit, "\(what) does not stall the interface over \(Int(limit)) ms")
        }

        print("-- Into a folder and out again")
        let folder = FolderFilter(rootID: first.rootID, path: first.folders.split(separator: "/").first.map(String.init) ?? "")
        watchdog.start()
        library.browse(folder)
        spin(60, until: { library.sounds.count != total && !library.isRefreshing }, window: window)
        spin(1, window: window)
        stall("opening the folder")
        if folder.path.isEmpty == false, library.sounds.count < total { check(table.numberOfRows == library.sounds.count, "the list shows the folder (\(table.numberOfRows) rows)") }
        watchdog.start()
        library.clearFolder()
        spin(60, until: { library.sounds.count == total && !library.isRefreshing }, window: window)
        spin(1, window: window)
        stall("Done")
        check(table.numberOfRows == total, "the list is back to everything (\(table.numberOfRows) rows)")

        print("-- Sidebar: a type and the folder tree")
        let kind = SoundKind.allCases.max { (library.kindCounts[$0.rawValue] ?? 0) < (library.kindCounts[$1.rawValue] ?? 0) }!
        let expected = library.kindCounts[kind.rawValue] ?? 0
        watchdog.start()
        library.toggleKind(kind)
        spin(60, until: { library.sounds.count != total && !library.isRefreshing }, window: window)
        spin(1, window: window)
        stall("showing \(kind.title)")
        check(library.sounds.count == expected && library.sounds.allSatisfy { $0.kind == kind },
              "\(kind.title) lists its \(expected) sounds (\(library.sounds.count))")
        watchdog.start()
        library.toggleKind(kind)
        spin(60, until: { library.sounds.count == total && !library.isRefreshing }, window: window)
        spin(1, window: window)
        stall("back to all sounds")
        let trees = library.folderTrees
        check(trees.count == library.rootPaths.count, "one tree per imported folder (\(trees.count))")
        check(trees.map(\.count).reduce(0, +) == library.totalCount, "the trees count every visible sound")
        for tree in trees {
            print("   \((library.volumes[tree.rootID] ?? .local).title): \(library.displayName(tree)) \(tree.count), \(tree.children?.count ?? 0) libraries")
        }

        print("-- A search")
        let word = first.listName.split(separator: " ").first.map(String.init) ?? "a"
        watchdog.start()
        library.query = word
        library.refresh()
        spin(60, until: { library.sounds.count != total && !library.isRefreshing }, window: window)
        spin(1, window: window)
        stall("searching “\(word)”")
        library.query = ""
        library.refresh()
        spin(60, until: { library.sounds.count == total && !library.isRefreshing }, window: window)
        spin(1, window: window)

        print("-- Selection, colours and the player")
        guard total >= 6 else { print("  (fewer than 6 sounds: skipping the rest)"); finish() }
        check(findSurface(window.contentView!) == nil, "no player while nothing is selected")
        table.selectRowIndexes([2], byExtendingSelection: false)
        spin(1, window: window)
        check((table.rowView(atRow: 2, makeIfNecessary: false) as? SoundRowView)?.isCurrent == true, "a single selected row is the blue one")
        check(findSurface(window.contentView!) != nil, "selecting a sound opens the player")
        table.selectRowIndexes([2, 3, 4], byExtendingSelection: false)
        spin(1, window: window)
        check((table.rowView(atRow: 2, makeIfNecessary: false) as? SoundRowView)?.isCurrent == false, "with several selected none is blue")
        check(findSurface(window.contentView!) == nil, "with several selected the player closes")

        print("-- Hover")
        let rowRect = table.rect(ofRow: 5)
        let inWindow = table.convert(NSPoint(x: rowRect.midX, y: rowRect.midY), to: nil)
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: inWindow, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                               context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        table.mouseMoved(with: event(.mouseMoved))
        check(table.hoveredRow == 5, "the mouse over row 5 hovers it")
        check((table.rowView(atRow: 5, makeIfNecessary: false) as? SoundRowView)?.isHovered == true, "row 5 knows it is hovered")
        table.mouseExited(with: event(.mouseMoved))
        check(table.hoveredRow == -1 && (table.rowView(atRow: 5, makeIfNecessary: false) as? SoundRowView)?.isHovered == false, "leaving clears it")

        print("-- Context menu")
        table.selectRowIndexes([5], byExtendingSelection: false)
        if let menu = table.menu(for: event(.rightMouseDown)) {
            let titles = menuTitles(menu).map { $0.trimmingCharacters(in: .whitespaces) }
            print("   " + titles.joined(separator: " | "))
            for expected in ["Play", "Star", "Rating", "Label", "Find Similar", "Add to List", "Edit Metadata…", "Export…", "Analyze Now", "Show in Finder", "Remove from Library"] {
                check(titles.contains(expected), "the menu has “\(expected)”")
            }
        } else {
            check(false, "the context menu exists")
        }

        print("-- Header menu")
        if let header = table.headerView?.menu {
            (table.delegate as? NSMenuDelegate)?.menuNeedsUpdate?(header)
            let titles = header.items.filter { !$0.isSeparatorItem }.map(\.title)
            check(titles.contains("Sort by Relevance") && titles.contains("Duration") && titles.contains("Tags"), "the header menu lists the columns")
            check(!titles.contains("Name") && !titles.contains(""), "Name cannot be hidden, and the controls columns are not listed")
        } else {
            check(false, "the header menu exists")
        }

        print("-- Sorting")
        watchdog.start()
        table.sortDescriptors = [NSSortDescriptor(key: "duration", ascending: false)]
        spin(20, window: window)
        stall("sorting by duration")
        let durationColumn = table.column(withIdentifier: NSUserInterfaceItemIdentifier("duration"))
        let longest = library.sounds.compactMap(\.duration).max()
        let shown = (table.view(atColumn: durationColumn, row: 0, makeIfNecessary: true) as? TextCell)?.textField?.stringValue
        check(longest.map { ListText.duration($0) == shown } ?? true, "the longest sound is first (\(shown ?? "?"))")
        table.sortDescriptors = []
        spin(3, window: window)
        check(table.sortDescriptors.isEmpty, "back to relevance")
        print("-- Keys in the list")
        window.makeFirstResponder(table)
        table.selectRowIndexes([1], byExtendingSelection: false)
        spin(1, window: window)
        func key(_ code: UInt16, _ characters: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber,
                             context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        let target = library.focusedSoundID
        func current() -> Sound? { target.flatMap { library.sound(withID: $0) } }
        let before = current()
        table.keyDown(with: key(20, "3"))
        spin(5, until: { current()?.rating == 3 }, window: window)
        check(current()?.rating == 3, "3 rates the selected sound ★★★")
        table.keyDown(with: key(19, "2", .option))
        spin(5, until: { current()?.label == ColorLabel(rawValue: 2) }, window: window)
        check(current()?.label == ColorLabel(rawValue: 2), "⌥2 gives it the second label")
        _ = table.performKeyEquivalent(with: key(1, "s", .command))
        // a busy Mac can take more than a second to show it
        spin(5, until: { current()?.starred == !(before?.starred ?? false) }, window: window)
        check(current()?.starred == !(before?.starred ?? false), "⌘S stars it")
        _ = table.performKeyEquivalent(with: key(17, "t", .command))
        spin(1, window: window)
        check(library.taggingSounds?.map(\.id) == target.map { [$0] }, "⌘T opens the tag sheet for it")
        library.taggingSounds = nil
        // back as it was (the catalogue is a copy, but the next run should start the same)
        table.keyDown(with: key(29, "0"))
        table.keyDown(with: key(29, "0", .option))
        _ = table.performKeyEquivalent(with: key(1, "s", .command))
        spin(5, until: { current()?.rating == 0 && current()?.label == nil && current()?.starred == before?.starred }, window: window)
        check(current()?.rating == 0 && current()?.label == nil && current()?.starred == before?.starred, "0, ⌥0 and ⌘S again undo it")

        print("-- Review")
        library.prepareReview()
        let reviewStart = Date()
        let blocks = library.reviewBlocks(below: 0.85)
        let reviewTime = Date().timeIntervalSince(reviewStart) * 1000
        print(String(format: "   making the blocks took %.0f ms", reviewTime))
        check(reviewTime < 400, "the blocks are made without a long stall")
        let toKeep = blocks.filter { $0.sources == ["earlier type"] }.reduce(0) { $0 + $1.count }
        print("   \(blocks.count) blocks, \(blocks.reduce(0) { $0 + $1.count }) cases; \(toKeep) sounds of the old Effects to review; \(library.confidentCount(atLeast: 0.85)) sure enough to confirm")
        check(!blocks.isEmpty, "Review has blocks to go through")
        library.isShowingReview = true
        spin(2, window: window)
        check(library.room == .importing && library.importPage == .review, "Review opens as a page of Import")
        library.isShowingReview = false
        spin(1, window: window)

        print("-- Library Health")
        spin(30, until: { library.lastCheck != nil && !library.isScanning }, window: window)
        if let check = library.lastCheck {
            print("   last check: \(check.scanned.count) folders in \(Int(check.duration)) s, not connected: \(check.notConnected)")
        }
        check(library.lastCheck != nil, "the launch check is kept")
        print("   \(library.healthIssueCount) to look at: \(library.missingCount) missing, \(library.newSinceSeen) new, \(library.changedSinceSeen) changed")
        library.isShowingHealth = true
        spin(2, window: window)
        check(library.room == .importing && library.importPage == .health, "Library Health opens as a page of Import")
        library.show(ChangeFilter(added: Date(timeIntervalSince1970: 0)))
        spin(30, until: { !library.isRefreshing && library.sounds.count == library.totalCount }, window: window)
        check(!library.isShowingHealth && library.sounds.count == library.totalCount, "Show lists the new sounds, every room's (everything is new since 1970)")
        library.show(ChangeFilter(changed: Date()))
        spin(30, until: { !library.isRefreshing && library.sounds.isEmpty }, window: window)
        check(library.sounds.isEmpty, "nothing changed since now")
        library.clearChangeFilter()
        spin(30, until: { !library.isRefreshing && library.sounds.count == library.totalCount }, window: window)
        check(library.sounds.count == library.totalCount, "Done goes back to everything")
        library.enter(startRoom)
        spin(30, until: { !library.isRefreshing && library.sounds.count == total }, window: window)
        check(library.sounds.count == total, "back in \(startRoom.title) (\(library.sounds.count) sounds)")
        // the Import pages took the list's place: it is a new table now
        spin(1, window: window)
        if let shown = findTable(window.contentView!) { table = shown }

        print("-- Mini player")
        table.selectRowIndexes([3], byExtendingSelection: false)
        spin(1, window: window)
        let third = library.focusedSoundID
        MiniPlayer.shared.open()
        spin(1, window: window)
        let panel = NSApp.windows.first { $0 is NSPanel && $0.title == "Mini Player" }
        check(MiniPlayer.shared.isOpen && panel?.isVisible == true, "the mini player opens as a window of its own")
        check(window.isVisible, "next to the main window, which stays")
        check(panel?.level == .floating && panel?.collectionBehavior.contains(.canJoinAllSpaces) == true, "above other windows, on every Space")
        let next = library.stepSelection?(third, 1)
        spin(1, window: window)
        check(next != nil && table.selectedRow == 4 && library.focusedSoundID == next?.id, "Next selects the next row of the list")
        _ = library.stepSelection?(next?.id, -1)
        spin(1, window: window)
        check(table.selectedRow == 3, "Previous goes back")
        MiniPlayer.shared.close()
        spin(1, window: window)
        check(!MiniPlayer.shared.isOpen, "and it closes")

        print("-- Window and view options")
        check(window.contentMinSize.width >= 1000 && window.contentMinSize.height >= 640,
              "the window has a large minimum size (\(Int(window.contentMinSize.width))×\(Int(window.contentMinSize.height)))")
        let sidebar = findSidebar(window.contentView!)
        let sidebarWidth = sidebar?.frame.width ?? 0
        window.setContentSize(NSSize(width: 1700, height: 1000))
        spin(1, window: window)
        check(sidebar != nil && abs((sidebar?.frame.width ?? 0) - sidebarWidth) < 1,
              "the sidebar keeps its width when the window grows (\(Int(sidebarWidth)) → \(Int(sidebar?.frame.width ?? 0)))")
        window.setContentSize(NSSize(width: 1400, height: 900))
        spin(1, window: window)
        let rowHeight = table.rowHeight
        UserDefaults.standard.set(16.0, forKey: Prefs.listTextSize)
        spin(1, window: window)
        check(table.rowHeight > rowHeight, "larger text makes taller rows (\(Int(rowHeight)) → \(Int(table.rowHeight)))")
        UserDefaults.standard.removeObject(forKey: Prefs.listTextSize)
        spin(1, window: window)
        check(table.rowHeight == rowHeight, "and back")

        // UICHECK_SNAPSHOT=<file.png> saves the window as drawn, to look at without a screen (with one sound selected).
        table.selectRowIndexes([0], byExtendingSelection: false)
        spin(3, window: window)
        if let file = ProcessInfo.processInfo.environment["UICHECK_SNAPSHOT"], let view = window.contentView,
           let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
            // and the mini player's view, drawn by SwiftUI (a panel cannot be captured without a screen)
            let renderer = ImageRenderer(content: MiniPlayerView()
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, .dark))
            renderer.scale = 2
            if let image = renderer.nsImage, let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff) {
                try? bitmap.representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: file).deletingPathExtension().appendingPathExtension("mini.png"))
            }
        }
        finish()
    }

    static func finish() -> Never {
        print(failures == 0 ? "ALL OK" : "\(failures) FAILURES")
        exit(failures == 0 ? 0 : 1)
    }
}
