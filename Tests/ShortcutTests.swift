import AppKit
import Foundation

// Keyboard shortcuts: what the presets give, changes on top of them, where keys clash, and that they are kept.

private func testShortcuts(_ ctx: Context) async throws {
    let suite = "SoundFinderTests.shortcuts.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let shortcuts = Shortcuts(defaults: defaults)

    equal(shortcuts.combo(for: .playPause), KeyCombo("space"), "Space plays")
    equal(shortcuts.combo(for: .rate3), KeyCombo("3"), "digits rate")
    equal(shortcuts.combo(for: .label2), KeyCombo("2", option: true), "⌥digits label")
    check(shortcuts.combo(for: .stop) == nil, "Stop has no key of its own to begin with")
    equal(shortcuts.combo(for: .remove)?.text ?? "", "⌘⌫", "as the Mac writes it")
    equal(KeyCombo("k", command: true, option: true, control: true, shift: true).text, "⌃⌥⇧⌘K", "modifiers in the Mac's order")

    shortcuts.apply(.ableton)
    equal(shortcuts.combo(for: .cut)?.text ?? "", "⌘E", "Ableton: split")
    equal(shortcuts.combo(for: .loop)?.text ?? "", "⌘L", "Ableton: loop")
    equal(shortcuts.combo(for: .playPause), KeyCombo("space"), "Space everywhere")
    shortcuts.apply(.davinci)
    equal(shortcuts.combo(for: .cut)?.text ?? "", "⌘B", "DaVinci: razor")
    equal(shortcuts.combo(for: .stop), KeyCombo("k"), "DaVinci: K stops")
    equal(shortcuts.combo(for: .zoomFit)?.text ?? "", "⇧Z", "DaVinci: fit")
    for preset in ShortcutPreset.allCases {
        shortcuts.apply(preset)
        let clashes = ShortcutAction.allCases.filter { action in
            shortcuts.combo(for: action).map { !shortcuts.conflicts(with: $0, for: action).isEmpty } ?? false
        }
        equal(clashes.map(\.rawValue), [], "\(preset.title): no two commands on one key")
    }

    // changes on top of a preset
    shortcuts.apply(.soundFinder)
    shortcuts.set(KeyCombo("p"), for: .playPause)
    shortcuts.set(nil, for: .star)
    equal(shortcuts.combo(for: .playPause), KeyCombo("p"), "a key changed")
    check(shortcuts.combo(for: .star) == nil, "a key taken away")
    check(shortcuts.isChanged(.star) && !shortcuts.isChanged(.tag), "what was changed is known")
    let again = Shortcuts(defaults: defaults)
    check(again.combo(for: .playPause) == KeyCombo("p") && again.combo(for: .star) == nil, "kept for the next launch, also a key taken away")
    shortcuts.reset(.star)
    equal(shortcuts.combo(for: .star)?.text ?? "", "⌘S", "back to the preset's")
    shortcuts.apply(.ableton)
    equal(shortcuts.combo(for: .playPause), KeyCombo("space"), "choosing a set replaces the changes")

    // where keys clash
    shortcuts.apply(.soundFinder)
    check(shortcuts.conflicts(with: KeyCombo("s"), for: .star).isEmpty, "S on the bench does not clash with the list: never at once")
    equal(shortcuts.conflicts(with: KeyCombo("k"), for: .stop), [.keep], "a key for everywhere clashes with the bench's")
    equal(shortcuts.action(for: KeyCombo("3"), in: .list), .rate3, "a key press finds its command")
    check(shortcuts.action(for: KeyCombo("3"), in: .bench) == nil, "in its own place only")

    // key presses
    equal(KeyCombo(keyCode: 49, characters: " ", flags: []), KeyCombo("space"), "Space by its key")
    equal(KeyCombo(keyCode: 19, characters: "™", flags: .option), KeyCombo("2", option: true), "⌥2 stays a digit whatever character it makes")
    equal(KeyCombo(keyCode: 14, characters: "E", flags: [.command, .shift]), KeyCombo("e", command: true, shift: true), "letters in lower case")
}


private func testCrashReports(_ ctx: Context) async throws {
    let dir = try makeTempDirectory("crashes")
    defer { try? FileManager.default.removeItem(at: dir) }
    let suite = "SoundFinderTests.crashes.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let old = dir.appendingPathComponent("SoundFinder-2026-01-01.ips")
    try Data("old".utf8).write(to: old)
    try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3_600)], ofItemAtPath: old.path)
    try Data("other".utf8).write(to: dir.appendingPathComponent("Logic Pro-2026.ips"))
    try Data("tests".utf8).write(to: dir.appendingPathComponent("SoundFinderTests-2026-01-02.ips"))

    check(CrashReports.unseen(defaults, in: dir) == nil, "the first launch only starts counting")
    equal(CrashReports.newest(in: dir, after: .distantPast)?.lastPathComponent, old.lastPathComponent, "only this application's reports")
    try await Task.sleep(for: .milliseconds(20))
    let new = dir.appendingPathComponent("SoundFinder-2026-02-02.ips")
    try Data("new".utf8).write(to: new)
    equal(CrashReports.unseen(defaults, in: dir)?.lastPathComponent, new.lastPathComponent, "a crash since then is found")
    check(CrashReports.unseen(defaults, in: dir) == nil, "and shown once")
    check(CrashReports.address.isEmpty || CrashReports.address.contains("@"), "the address, when there is one, is an address")
}

let shortcutTests: [TestCase] = [
    ("keyboard shortcuts", testShortcuts),
    ("crash reports", testCrashReports),
]
