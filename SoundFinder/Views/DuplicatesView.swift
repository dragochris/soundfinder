import SwiftUI

/// The same Music track in several files (another format, another quality), found by the music analysis. The best
/// copy of each is chosen to keep (lossless with content up to the top, then higher resolution, then higher
/// bitrate); you can choose another. The others are only taken out of the library: files stay on disk, and Hidden
/// Clips gives them back.
struct DuplicatesView: View {
    let groups: [[Sound]]
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    /// The copy to keep in each group, by the group's first sound.
    @State private var keep: [Int64: Int64] = [:]

    private func keeper(_ group: [Sound]) -> Sound { group.first { $0.id == keep[group[0].id] } ?? group[0] }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(groups.isEmpty ? "No duplicates" : "\(ListText.count(groups.count)) Music tracks are in more than one file")
                .font(.headline)
            Text("Found by how they sound, so a WAV and an MP3 of the same track are a pair. Only sounds of type Music that the music analysis has seen (Full analysis) are compared. Taking copies out of the library does not touch the files.")
                .font(.callout)
                .foregroundStyle(.secondary)
            if groups.isEmpty {
                ContentUnavailableView("Nothing found", systemImage: "checkmark.circle")
                    .frame(maxWidth: .infinity, minHeight: 200)
            } else {
                List {
                    ForEach(groups, id: \.first?.id) { group in
                        Section {
                            ForEach(group) { sound in
                                row(sound, in: group)
                            }
                        } header: {
                            HStack {
                                Text(group[0].displayName).lineLimit(1)
                                Spacer()
                                Button("Keep Only the Chosen One") { library.keepOnly([keeper(group)], of: [group]) }
                                    .buttonStyle(.link)
                            }
                        }
                    }
                }
                .frame(minHeight: 320)
            }
            HStack {
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Keep Only the Chosen Ones") { library.keepOnly(groups.map(keeper), of: groups) }
                    .disabled(groups.isEmpty)
                    .help(Text("Takes every other copy out of the library (Hidden Clips gives them back)"))
            }
        }
        .padding()
        .frame(width: 760)
    }

    private func row(_ sound: Sound, in group: [Sound]) -> some View {
        let chosen = keeper(group).id == sound.id
        return HStack(spacing: 8) {
            Button {
                keep[group[0].id] = sound.id
            } label: {
                Image(systemName: chosen ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(chosen ? Color.accentColor : .secondary)
            }
            .buttonStyle(.plain)
            .help(Text("Keep this one"))
            Text(sound.fileName).lineLimit(1).truncationMode(.middle)
            Spacer()
            Text(sound.format.uppercased()).font(.caption.monospaced())
            Text(AudioFormatText.compact(sampleRate: sound.sampleRate, bitDepth: sound.bitDepth)).font(.caption.monospacedDigit())
            Text(sound.sizeText).font(.caption).foregroundStyle(.secondary)
            Text(sound.qualityText).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Button { library.reveal([sound]) } label: { Image(systemName: "folder") }
                .buttonStyle(.borderless)
                .help(Text("Show in Finder"))
        }
        .opacity(chosen ? 1 : 0.75)
    }
}
