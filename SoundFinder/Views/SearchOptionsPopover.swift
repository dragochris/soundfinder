import SwiftUI

/// Opened from the button at the right of the search field: syntax help and the thesaurus switch.
struct SearchOptionsPopover: View {
    @AppStorage(Prefs.useThesaurus) private var useThesaurus = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Search Options").font(.headline)

            Toggle("Use thesaurus", isOn: $useThesaurus)
            Text("Also finds sounds named with similar words, e.g. “blast” for “explosion”.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            Text("The ✨ button switches to natural language: describe the sound (“heavy wooden door slam”) and sounds with similar-meaning words are ranked by closeness. It understands the words attached to a sound, not the audio itself.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            Text("Search syntax").font(.subheadline).foregroundStyle(.secondary)
            syntaxRow("door slam", "All words, in any order")
            syntaxRow("-metal", "Leave out sounds containing “metal”")
            syntaxRow("\"door slam\"", "Exact phrase")
            syntaxRow("anno 1: door", "Search only inside one library")
            syntaxRow("anno 1:", "Everything in that library")
        }
        .padding()
        .frame(width: 340)
    }

    private func syntaxRow(_ example: String, _ meaning: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(example).font(.body.monospaced()).frame(width: 120, alignment: .leading)
            Text(meaning).foregroundStyle(.secondary)
        }
    }
}
