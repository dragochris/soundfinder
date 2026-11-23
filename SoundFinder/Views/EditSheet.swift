import SwiftUI

/// A sound's edit: where it starts and ends (or the selection on the waveform), fades, gain and normalizing. Kept
/// as an instruction in the catalogue: the file is never changed. Earlier edits stay in the history, to go back to.
struct EditSheet: View {
    let sound: Sound
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var recipe: EditRecipe
    @State private var startText: String
    @State private var endText: String
    @State private var history: [EditVersion] = []

    init(sound: Sound) {
        self.sound = sound
        let recipe = AudioPlayer.shared.edits[sound.id] ?? EditRecipe()
        _recipe = State(initialValue: recipe)
        _startText = State(initialValue: recipe.start.map { String(format: "%.3f", $0) } ?? "")
        _endText = State(initialValue: recipe.end.map { String(format: "%.3f", $0) } ?? "")
    }

    private var duration: Double { sound.duration ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit · \(sound.displayName)").font(.headline).lineLimit(1)
            Text("Kept as an edit: you hear it, Open in and exports use it, the file is not changed.")
                .font(.caption).foregroundStyle(.secondary)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                GridRow {
                    Text("Start")
                    TextField("0", text: $startText).frame(width: 90).multilineTextAlignment(.trailing)
                    Text("s")
                    Text("End")
                    TextField(String(format: "%.3f", duration), text: $endText).frame(width: 90).multilineTextAlignment(.trailing)
                    Text("s")
                }
                GridRow {
                    Text("Fade in")
                    ResettableSlider(value: $recipe.fadeIn, in: 0...min(max(duration / 2, 0.01), 10), reset: 0).frame(width: 140).gridCellColumns(2)
                    Text(String(format: "%.2f s", recipe.fadeIn)).monospacedDigit()
                    Text("Fade out")
                    ResettableSlider(value: $recipe.fadeOut, in: 0...min(max(duration / 2, 0.01), 10), reset: 0).frame(width: 140)
                    Text(String(format: "%.2f s", recipe.fadeOut)).monospacedDigit()
                }
            }
            HStack {
                Button("Use the Selection") {
                    guard player.currentID == sound.id, let selection = player.selection else { return }
                    // the selection is on what plays now: an edited sound starts later than its file
                    let offset = AudioPlayer.shared.edits[sound.id]?.start ?? 0
                    startText = String(format: "%.3f", selection.lowerBound + offset)
                    endText = String(format: "%.3f", selection.upperBound + offset)
                }
                .disabled(player.currentID != sound.id || player.selection == nil)
                .help(Text("Start and end from the section selected on the waveform"))
                Spacer()
                Toggle("Normalize to −1 dBFS", isOn: $recipe.normalize)
                Stepper(String(format: "Gain %+.1f dB", recipe.gainDB), value: $recipe.gainDB, in: -24...24, step: 0.5)
            }
            if !history.isEmpty {
                GroupBox("Earlier edits") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(history.reversed(), id: \.self) { version in
                            HStack {
                                Text(version.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                                Text(EditRecipe(json: version.recipe)?.summary ?? String(localized: "Original")).lineLimit(1)
                                Spacer()
                                Button("Use This") { load(EditRecipe(json: version.recipe) ?? EditRecipe()) }
                                    .buttonStyle(.link)
                            }
                            .font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            HStack {
                Button("Back to the Original") {
                    library.setEdit(nil, for: sound)
                    dismiss()
                }
                .disabled(AudioPlayer.shared.edits[sound.id] == nil)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    var final = recipe
                    final.start = CollectionRule.number(startText).flatMap { $0 > 0 ? min($0, duration) : nil }
                    final.end = CollectionRule.number(endText).flatMap { $0 < duration ? max($0, (final.start ?? 0) + 0.01) : nil }
                    library.setEdit(final, for: sound)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 600)
        .onAppear { history = library.editHistory(of: sound) }
    }

    private func load(_ earlier: EditRecipe) {
        recipe = earlier
        startText = earlier.start.map { String(format: "%.3f", $0) } ?? ""
        endText = earlier.end.map { String(format: "%.3f", $0) } ?? ""
    }
}
