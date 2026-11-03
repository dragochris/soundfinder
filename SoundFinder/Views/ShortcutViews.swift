import AppKit
import SwiftUI

extension KeyCombo {
    /// The same key for SwiftUI's buttons and menus.
    var keyboardShortcut: KeyboardShortcut? {
        var modifiers = EventModifiers()
        if command { modifiers.insert(.command) }
        if option { modifiers.insert(.option) }
        if control { modifiers.insert(.control) }
        if shift { modifiers.insert(.shift) }
        let named: [String: KeyEquivalent] = [
            "space": .space, "return": .return, "delete": .delete, "forwardDelete": .deleteForward, "escape": .escape, "tab": .tab,
            "left": .leftArrow, "right": .rightArrow, "down": .downArrow, "up": .upArrow, "home": .home, "end": .end,
            "pageUp": .pageUp, "pageDown": .pageDown,
        ]
        if let special = named[key] { return KeyboardShortcut(special, modifiers: modifiers) }
        guard let character = key.first else { return nil }
        return KeyboardShortcut(KeyEquivalent(character), modifiers: modifiers)
    }

    /// A key press as SwiftUI reports it.
    init?(_ press: KeyPress) {
        let named: [KeyEquivalent: String] = [
            .space: "space", .return: "return", .delete: "delete", .deleteForward: "forwardDelete", .escape: "escape", .tab: "tab",
            .leftArrow: "left", .rightArrow: "right", .downArrow: "down", .upArrow: "up", .home: "home", .end: "end",
            .pageUp: "pageUp", .pageDown: "pageDown",
        ]
        guard let key = named[press.key] ?? press.characters.lowercased().first.map(String.init) else { return nil }
        self.init(key, command: press.modifiers.contains(.command), option: press.modifiers.contains(.option),
                  control: press.modifiers.contains(.control), shift: press.modifiers.contains(.shift))
    }
}

extension View {
    /// The key of this command, as the Shortcuts settings say (none when it has none).
    func shortcut(_ action: ShortcutAction) -> some View {
        keyboardShortcut(Shortcuts.shared.combo(for: action)?.keyboardShortcut)
    }

    /// Runs `body` on the key of Play / Pause.
    func onPlayPauseKey(_ body: @escaping () -> KeyPress.Result) -> some View {
        onKeyPress(phases: .down) { press in
            guard let combo = KeyCombo(press), combo == Shortcuts.shared.combo(for: .playPause) else { return .ignored }
            return body()
        }
    }
}

/// Settings ▸ Shortcuts: every command and its key, as in the Mac's own keyboard settings. Click a key to change it;
/// the preset at the top puts in the keys of another application at once.
struct ShortcutSettings: View {
    @State private var shortcuts = Shortcuts.shared
    @State private var search = ""
    @State private var recording: ShortcutAction?
    @State private var monitor: Any?
    @State private var warning: String?

    private var groups: [(name: String, actions: [ShortcutAction])] {
        var result: [(name: String, actions: [ShortcutAction])] = []
        let text = search.trimmingCharacters(in: .whitespaces)
        for action in ShortcutAction.allCases where text.isEmpty || action.title.localizedCaseInsensitiveContains(text) {
            if let index = result.firstIndex(where: { $0.name == action.group }) {
                result[index].actions.append(action)
            } else {
                result.append((action.group, [action]))
            }
        }
        return result
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Picker("Shortcuts from", selection: Binding(get: { shortcuts.preset }, set: { shortcuts.apply($0); warning = nil })) {
                    ForEach(ShortcutPreset.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Spacer()
                TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            Text("Choosing a set replaces your changes. The sets use the keys of those applications for the commands SoundFinder shares with them; the others stay as they are.")
                .font(.caption).foregroundStyle(.secondary)
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            List {
                ForEach(groups, id: \.name) { group in
                    Section(group.name) {
                        ForEach(group.actions) { row($0) }
                    }
                }
            }
            .frame(minHeight: 380)
        }
        .padding()
        .onDisappear(perform: stopRecording)
    }

    private func row(_ action: ShortcutAction) -> some View {
        HStack {
            Text(action.title)
            Spacer()
            if shortcuts.isChanged(action) {
                Button("Default") { shortcuts.reset(action) }
                    .buttonStyle(.link).font(.caption)
                    .help(Text("Back to the key of the chosen set"))
            }
            Button {
                record(action)
            } label: {
                Text(recording == action ? String(localized: "Press a key…") : shortcuts.combo(for: action)?.text ?? String(localized: "Add"))
                    .font(.callout.monospaced())
                    .foregroundStyle(shortcuts.combo(for: action) == nil && recording != action ? .secondary : .primary)
                    .frame(minWidth: 96)
            }
            .help(Text("Click, then press the keys. Esc cancels."))
            Button {
                shortcuts.set(nil, for: action)
            } label: {
                Image(systemName: "xmark.circle")
            }
            .buttonStyle(.borderless)
            .disabled(shortcuts.combo(for: action) == nil)
            .help(Text("Take the key away from this command"))
            .accessibilityLabel(Text("Remove the shortcut of \(action.title)"))
        }
    }

    /// The next key press becomes the command's shortcut (Esc cancels). A key another command uses is taken from it.
    private func record(_ action: ShortcutAction) {
        stopRecording()
        recording = action
        warning = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            defer { stopRecording() }
            guard event.keyCode != 53 || !flags.isEmpty,
                  let combo = KeyCombo(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers, flags: flags) else { return nil }
            let taken = shortcuts.conflicts(with: combo, for: action)
            for other in taken { shortcuts.set(nil, for: other) }
            shortcuts.set(combo, for: action)
            warning = taken.isEmpty ? nil : String(localized: "\(combo.text) was on “\(taken.map(\.title).joined(separator: ", "))”, which now has no key.")
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
    }
}
