import SwiftUI

/// Edit one sound's categories and tags.
struct SoundDetailPopover: View {
    let sound: Sound
    @Environment(\.library) private var library
    @State private var newTag = ""

    private var tags: [Tag] { library.tagsBySound[sound.id] ?? [] }
    private var assigned: [SoundCategory] { library.categoriesBySound[sound.id] ?? [] }
    private var available: [SoundCategory] {
        let used = Set(assigned.map(\.id))
        return library.categories.filter { !used.contains($0.id) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(sound.fileName).font(.headline).lineLimit(1)

            VStack(alignment: .leading, spacing: 6) {
                Text("Categories").font(.subheadline).foregroundStyle(.secondary)
                if assigned.isEmpty {
                    Text("No category").foregroundStyle(.secondary)
                }
                ForEach(assigned) { category in
                    HStack {
                        Text(category.code).font(.body.monospaced())
                        Text(category.label).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button {
                            library.unassign(category, from: sound)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(Text("Remove category"))
                    }
                }
                Menu("Add category") {
                    ForEach(available) { category in
                        Button("\(category.code) – \(category.label)") {
                            library.assign(category, to: sound)
                        }
                    }
                }
                .disabled(available.isEmpty)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Tags").font(.subheadline).foregroundStyle(.secondary)
                if tags.isEmpty {
                    Text("No tags yet").foregroundStyle(.secondary)
                }
                ForEach(tags) { tag in
                    HStack {
                        Text(tag.name)
                        Spacer()
                        Button {
                            library.removeTag(tag, from: sound)
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help(Text("Remove tag"))
                    }
                }
            }

            let pending = library.pendingSuggestions(for: sound)
            if !pending.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Suggestions").font(.subheadline).foregroundStyle(.secondary)
                    ForEach(pending, id: \.id) { item in
                        HStack {
                            Image(systemName: "sparkles").foregroundStyle(.purple)
                            Text("\(item.field.title): \(item.field == .kind ? (SoundKind(rawValue: item.value)?.title ?? item.value) : item.value)")
                                .foregroundStyle(.secondary)
                            Text("\(Int(item.confidence * 100))%").font(.caption).foregroundStyle(.tertiary)
                            Spacer()
                            Button { library.decide(suggestionIDs: [item.id], accept: false) } label: { Image(systemName: "xmark") }
                                .help(Text("Reject"))
                            Button { library.decide(suggestionIDs: [item.id], accept: true) } label: { Image(systemName: "checkmark") }
                                .help(Text("Accept"))
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            TextField("Add tag", text: $newTag)
                .onSubmit {
                    library.addTag(newTag, to: sound)
                    newTag = ""
                }
        }
        .padding()
        .frame(width: 300)
    }
}
