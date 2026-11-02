import SwiftUI

/// Renames the selected sounds with a pattern ("{category}_{name}_{n}"), with a preview of every new name and
/// what stands in the way. In SoundFinder only (the name shown) or the files on disk: only the names change, never
/// the audio, and Edit ▸ Undo puts them back.
struct RenameSheet: View {
    let sounds: [Sound]
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var pattern = RenamePattern()
    @State private var onDisk = false
    @State private var isConfirming = false

    private var items: [RenameItem] { library.renamePlan(sounds, pattern: pattern, onDisk: onDisk) }

    var body: some View {
        let items = self.items
        let ready = items.filter(\.changes).count
        VStack(alignment: .leading, spacing: 12) {
            Text(sounds.count == 1 ? "Rename “\(sounds[0].listName)”" : "Rename \(ListText.count(sounds.count)) Sounds").font(.headline)
            HStack {
                TextField("Pattern", text: $pattern.template)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                Menu("Insert") {
                    ForEach(RenamePattern.fields, id: \.token) { field in
                        Button("\(field.title)  \(field.token)") { pattern.template += field.token }
                    }
                }
                .fixedSize()
            }
            HStack(spacing: 16) {
                Stepper("Numbers from \(pattern.start)", value: $pattern.start, in: 0...9_999)
                Stepper("\(pattern.digits) digits", value: $pattern.digits, in: 1...6)
                Spacer()
                Picker("", selection: $onDisk) {
                    Text("Name in SoundFinder").tag(false)
                    Text("File on disk").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            .font(.callout)
            Text(onDisk ? "The files get the new names in their folders; their audio is not touched. Undo gives them their names back."
                        : "Only the name SoundFinder shows changes; the files keep theirs. Undo puts the old names back.")
                .font(.caption)
                .foregroundStyle(.secondary)

            List(items) { item in
                HStack {
                    Text(onDisk ? item.sound.fileName : item.sound.listName).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary)
                    Image(systemName: "arrow.right").foregroundStyle(.tertiary)
                    Text(onDisk ? item.newFileName : item.newName).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    if let problem = item.problem {
                        Text(problem).font(.caption).foregroundStyle(problem == String(localized: "Unchanged") ? Color.secondary : Color.orange)
                    }
                }
            }
            .frame(minHeight: 260)

            HStack {
                Text(ready == items.count ? "\(ListText.count(ready)) to rename" : "\(ListText.count(ready)) to rename, \(ListText.count(items.count - ready)) left as they are")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(onDisk ? "Rename Files…" : "Rename") {
                    if onDisk { isConfirming = true } else { library.rename(items, onDisk: false) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(ready == 0)
            }
        }
        .padding()
        .frame(width: 720)
        .alert("Rename \(ListText.count(ready)) files on disk?", isPresented: $isConfirming) {
            Button("Rename") { library.rename(items, onDisk: true) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Only their names change, in the folders they are in. Edit ▸ Undo, or the Log, gives them their names back.")
        }
    }
}
