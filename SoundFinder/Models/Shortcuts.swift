import AppKit
import Foundation
import Observation

/// A key with its modifiers. `key` is a lowercased character, or a name for keys without one (`KeyCombo.names`).
nonisolated struct KeyCombo: Codable, Hashable, Sendable {
    var key: String
    var command = false
    var option = false
    var control = false
    var shift = false

    static let names: [UInt16: String] = [
        49: "space", 36: "return", 51: "delete", 117: "forwardDelete", 53: "escape", 48: "tab",
        123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end", 116: "pageUp", 121: "pageDown",
    ]
    private static let symbols = [
        "space": "Space", "return": "↩", "delete": "⌫", "forwardDelete": "⌦", "escape": "⎋", "tab": "⇥",
        "left": "←", "right": "→", "down": "↓", "up": "↑", "home": "↖", "end": "↘", "pageUp": "⇞", "pageDown": "⇟",
    ]

    init(_ key: String, command: Bool = false, option: Bool = false, control: Bool = false, shift: Bool = false) {
        self.key = key
        self.command = command
        self.option = option
        self.control = control
        self.shift = shift
    }

    /// What a key press says; nil for a press of a modifier alone.
    init?(keyCode: UInt16, characters: String?, flags: NSEvent.ModifierFlags) {
        if let name = Self.names[keyCode] {
            key = name
        } else if let digit = Self.digits[keyCode] {
            key = digit   // the digit itself on every keyboard layout
        } else if let first = characters?.lowercased().first {
            key = String(first)
        } else {
            return nil
        }
        command = flags.contains(.command)
        option = flags.contains(.option)
        control = flags.contains(.control)
        shift = flags.contains(.shift)
    }

    private static let digits: [UInt16: String] = [
        29: "0", 18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9",
    ]

    /// "⌥⌘K", in the order the Mac writes them.
    var text: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (Self.symbols[key] ?? key.uppercased())
    }
}

/// Where a command works: two commands can share a key when they never work at the same time.
nonisolated enum ShortcutScope: String, Sendable {
    case everywhere, list, bench
}

/// The commands that can have a shortcut.
nonisolated enum ShortcutAction: String, CaseIterable, Identifiable, Sendable {
    case playPause, stop, backToStart, loop
    case zoomIn, zoomOut, zoomFit
    case miniPlayer, undo, openCatalogue, log, showInFinder, getInfo
    case star, tag, remove
    case rate0, rate1, rate2, rate3, rate4, rate5
    case label0, label1, label2, label3, label4, label5, label6, label7
    case keep, discard, undecided, cut, takes, region

    var id: String { rawValue }

    var group: String {
        switch self {
        case .playPause, .stop, .backToStart, .loop: return String(localized: "Playback")
        case .zoomIn, .zoomOut, .zoomFit: return String(localized: "Waveform")
        case .miniPlayer, .undo, .openCatalogue, .log, .showInFinder, .getInfo: return String(localized: "Application")
        case .keep, .discard, .undecided, .cut, .takes, .region: return String(localized: "Bench")
        default: return String(localized: "Sound List")
        }
    }

    var scope: ShortcutScope {
        switch self {
        case .keep, .discard, .undecided, .cut, .takes, .region: return .bench
        case .star, .tag, .remove, .rate0, .rate1, .rate2, .rate3, .rate4, .rate5,
             .label0, .label1, .label2, .label3, .label4, .label5, .label6, .label7: return .list
        default: return .everywhere
        }
    }

    var title: String {
        switch self {
        case .playPause: return String(localized: "Play / Pause")
        case .stop: return String(localized: "Stop")
        case .backToStart: return String(localized: "Back to the Start")
        case .loop: return String(localized: "Loop")
        case .zoomIn: return String(localized: "Zoom In")
        case .zoomOut: return String(localized: "Zoom Out")
        case .zoomFit: return String(localized: "Fit to Window")
        case .miniPlayer: return String(localized: "Mini Player")
        case .undo: return String(localized: "Undo Library Change")
        case .openCatalogue: return String(localized: "Open Catalogue…")
        case .log: return String(localized: "Log")
        case .showInFinder: return String(localized: "Show in Finder")
        case .getInfo: return String(localized: "Get Info")
        case .star: return String(localized: "Star")
        case .tag: return String(localized: "Add a Tag")
        case .remove: return String(localized: "Remove from Library")
        case .rate0: return String(localized: "No Rating")
        case .rate1, .rate2, .rate3, .rate4, .rate5: return String(repeating: "★", count: ratingValue ?? 0)
        case .label0: return String(localized: "No Label")
        case .label1, .label2, .label3, .label4, .label5, .label6, .label7:
            return ColorLabel(rawValue: labelValue ?? 0)?.title ?? ""
        case .keep: return String(localized: "Keep")
        case .discard: return String(localized: "Discard")
        case .undecided: return String(localized: "Undecided")
        case .cut: return String(localized: "Cut at Cursor")
        case .takes: return String(localized: "Takes from Silence")
        case .region: return String(localized: "Region from Selection")
        }
    }

    /// The rating this command gives (0–5), nil for other commands.
    var ratingValue: Int? {
        rawValue.hasPrefix("rate") ? Int(rawValue.dropFirst(4)) : nil
    }

    /// The label this command gives (0 none, 1–7), nil for other commands.
    var labelValue: Int? {
        rawValue.hasPrefix("label") ? Int(rawValue.dropFirst(5)) : nil
    }
}

/// A set of shortcuts to start from, so someone coming from another application keeps the keys they know. A preset
/// says only what it changes from SoundFinder's own; commands with no match in that application keep theirs.
nonisolated enum ShortcutPreset: String, CaseIterable, Identifiable, Sendable {
    case soundFinder, ableton, davinci

    var id: String { rawValue }

    var title: String {
        switch self {
        case .soundFinder: return "SoundFinder"
        case .ableton: return "Ableton Live"
        case .davinci: return "DaVinci Resolve"
        }
    }

    private static let base: [ShortcutAction: KeyCombo] = {
        var keys: [ShortcutAction: KeyCombo] = [
            .playPause: KeyCombo("space"),
            .zoomIn: KeyCombo("=", command: true, option: true), .zoomOut: KeyCombo("-", command: true, option: true),
            .miniPlayer: KeyCombo("d", command: true, shift: true), .undo: KeyCombo("z", command: true, option: true),
            .openCatalogue: KeyCombo("o", command: true, shift: true), .log: KeyCombo("l", command: true, option: true),
            .showInFinder: KeyCombo("r", command: true), .getInfo: KeyCombo("i", command: true),
            .star: KeyCombo("s", command: true), .tag: KeyCombo("t", command: true), .remove: KeyCombo("delete", command: true),
            .keep: KeyCombo("k"), .discard: KeyCombo("x"), .undecided: KeyCombo("u"), .cut: KeyCombo("s"),
            .takes: KeyCombo("t"), .region: KeyCombo("r"),
        ]
        for action in ShortcutAction.allCases {
            if let rating = action.ratingValue { keys[action] = KeyCombo(String(rating)) }
            if let label = action.labelValue { keys[action] = KeyCombo(String(label), option: true) }
        }
        return keys
    }()

    /// What each command does in this preset; a missing command has no key.
    var keys: [ShortcutAction: KeyCombo] {
        var keys = Self.base
        switch self {
        case .soundFinder:
            break
        case .ableton:
            keys[.loop] = KeyCombo("l", command: true)              // loop selection
            keys[.cut] = KeyCombo("e", command: true)               // split
            keys[.zoomIn] = KeyCombo("=")                           // + and -
            keys[.zoomOut] = KeyCombo("-")
        case .davinci:
            keys[.stop] = KeyCombo("k")                             // J K L: K stops
            keys[.backToStart] = KeyCombo("home")
            keys[.loop] = KeyCombo("/", command: true)
            keys[.cut] = KeyCombo("b", command: true)               // razor at the playhead
            keys[.zoomIn] = KeyCombo("=", command: true)
            keys[.zoomOut] = KeyCombo("-", command: true)
            keys[.zoomFit] = KeyCombo("z", shift: true)
            keys[.keep] = KeyCombo("a")                             // K is taken by Stop
        }
        return keys
    }
}

/// The shortcuts in force: the chosen preset with the user's changes on top. Choosing a preset starts over from it.
@Observable
final class Shortcuts {
    static let shared = Shortcuts()

    private(set) var preset: ShortcutPreset = .soundFinder
    /// Changes to the preset; nil removes a command's key.
    private(set) var changes: [ShortcutAction: KeyCombo?] = [:]
    @ObservationIgnored private let defaults: UserDefaults

    private struct Saved: Codable {
        var preset: String
        var changes: [String: KeyCombo?]
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        guard let data = defaults.data(forKey: Prefs.shortcuts), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        preset = ShortcutPreset(rawValue: saved.preset) ?? .soundFinder
        for (id, combo) in saved.changes {
            if let action = ShortcutAction(rawValue: id) { changes[action] = .some(combo) }
        }
    }

    private func save() {
        var saved = Saved(preset: preset.rawValue, changes: [:])
        for (action, combo) in changes { saved.changes[action.rawValue] = .some(combo) }
        defaults.set(try? JSONEncoder().encode(saved), forKey: Prefs.shortcuts)
    }

    func combo(for action: ShortcutAction) -> KeyCombo? {
        if let changed = changes[action] { return changed }
        return preset.keys[action]
    }

    /// Starts over from a preset: changes made by hand go.
    func apply(_ preset: ShortcutPreset) {
        self.preset = preset
        changes = [:]
        save()
    }

    /// Gives a command a key, or takes its key away (nil).
    func set(_ combo: KeyCombo?, for action: ShortcutAction) {
        changes[action] = .some(combo)
        save()
    }

    /// Back to what the preset says.
    func reset(_ action: ShortcutAction) {
        changes[action] = nil
        save()
    }

    func isChanged(_ action: ShortcutAction) -> Bool { changes[action] != nil }

    /// The commands that already use this key where `action` works.
    func conflicts(with combo: KeyCombo, for action: ShortcutAction) -> [ShortcutAction] {
        ShortcutAction.allCases.filter { other in
            other != action && self.combo(for: other) == combo
                && (other.scope == action.scope || other.scope == .everywhere || action.scope == .everywhere)
        }
    }

    /// The command of this scope this key press belongs to.
    func action(for combo: KeyCombo, in scope: ShortcutScope) -> ShortcutAction? {
        ShortcutAction.allCases.first { $0.scope == scope && self.combo(for: $0) == combo }
    }
}
