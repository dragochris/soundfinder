import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Window ▸ Log: what SoundFinder did (scans, tags, suggestions, errors…), newest first. Changes that
/// can be reversed have an Undo button. The history can be turned off in Settings.
struct LogView: View {
    @Environment(\.library) private var library
    @State private var errorsOnly = false
    @State private var entries: [OperationEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("Show", selection: $errorsOnly) {
                    Text("Everything").tag(false)
                    Text("Errors").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Spacer()
                if !Prefs.keepsHistory {
                    Text("History is off (Settings ▸ History)").font(.caption).foregroundStyle(.secondary)
                }
                Button("Export…", action: export)
                Button("Clear…") { confirmClear() }
            }
            .padding(10)
            Divider()
            Table(entries) {
                TableColumn("Date") { entry in
                    Text(entry.date, format: .dateTime.day().month().hour().minute().second())
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .width(min: 120, ideal: 140)
                TableColumn("What") { entry in
                    HStack(spacing: 6) {
                        if entry.isError { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                        Text(entry.summary).lineLimit(2)
                            .strikethrough(entry.isUndone)
                            .foregroundStyle(entry.isUndone ? .secondary : .primary)
                    }
                }
                TableColumn("") { entry in
                    if entry.canUndo {
                        Button("Undo") { library.undo(entry) }.controlSize(.small)
                    }
                }
                .width(60)
            }
        }
        .frame(minWidth: 560, minHeight: 320)
        .onAppear(perform: reload)
        .onChange(of: errorsOnly) { reload() }
        .onChange(of: library.logVersion) { reload() }
    }

    private func reload() {
        entries = library.operations(errorsOnly: errorsOnly)
    }

    private func export() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SoundFinder log.txt"
        panel.allowedContentTypes = [.plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? library.logText().write(to: url, atomically: true, encoding: .utf8)
    }

    private func confirmClear() {
        let alert = NSAlert()
        alert.messageText = "Clear the log?"
        alert.informativeText = "The list of past operations is deleted. Changes already made stay as they are, but can no longer be undone."
        alert.addButton(withTitle: "Clear")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { library.clearLog() }
    }
}
