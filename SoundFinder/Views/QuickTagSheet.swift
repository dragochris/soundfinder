import SwiftUI

/// ⌘T in the list: type a tag and press Return, or pick one of the most used (1–9), for the selected sounds.
struct QuickTagSheet: View {
    let sounds: [Sound]
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @FocusState private var focused: Bool

    /// The most used tags the sounds do not all have yet.
    private var quickTags: [String] {
        var shared: Set<String>?
        for sound in sounds {
            let names = Set((library.tagsBySound[sound.id] ?? []).map { $0.name.lowercased() })
            shared = shared.map { $0.intersection(names) } ?? names
        }
        let all = shared ?? []
        let used = library.tags.sorted { $0.count > $1.count }.map(\.name)
        return Array(used.filter { !all.contains($0.lowercased()) }.prefix(9))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(sounds.count == 1 ? "Tag “\(sounds[0].displayName)”" : "Tag \(sounds.count) sounds").font(.headline)
            TextField("Tag (use “/” for a tag inside another, as in Ambience/Rain)", text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { add(text) }
            if !quickTags.isEmpty {
                Text("Most used").font(.caption).foregroundStyle(.secondary)
                FlowRow(quickTags) { position, name in
                    Button("\(position + 1)  \(name)") { add(name) }
                        .controlSize(.small)
                        .keyboardShortcut(KeyEquivalent(Character(String(position + 1))), modifiers: .command)
                }
            }
            HStack {
                Text("Return adds the typed tag · ⌘1–⌘9 a tag above · Esc closes")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(18)
        .frame(width: 460)
        .onAppear { focused = true }
    }

    private func add(_ name: String) {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        library.addTag(name, to: sounds)
        dismiss()
    }
}

/// Buttons wrapped over as many lines as they need.
private struct FlowRow<Content: View>: View {
    let items: [String]
    let content: (Int, String) -> Content

    init(_ items: [String], @ViewBuilder content: @escaping (Int, String) -> Content) {
        self.items = items
        self.content = content
    }

    var body: some View {
        let rows = stride(from: 0, to: items.count, by: 3).map { Array(items.indices[$0..<min($0 + 3, items.count)]) }
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(row, id: \.self) { index in content(index, items[index]) }
                }
            }
        }
    }
}
