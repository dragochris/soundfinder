import SwiftUI

/// Studio: the key of the project. Samples with a known key are heard moved into it, as Splice does; the file is
/// never changed. "Off" hears them as they are.
struct ProjectKeyMenu: View {
    @Environment(\.player) private var player

    var body: some View {
        Menu {
            Button {
                player.projectKey = nil
            } label: {
                if player.projectKey == nil { Image(systemName: "checkmark") }
                Text("Off: As Recorded")
            }
            Divider()
            Section("Major") { keys(ProjectKey.all.filter { !$0.hasSuffix("m") }) }
            Section("Minor") { keys(ProjectKey.all.filter { $0.hasSuffix("m") }) }
        } label: {
            Label(player.projectKey.map { String(localized: "Key: \(Self.title($0))") } ?? String(localized: "Key"), systemImage: "tuningfork")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundStyle(player.projectKey == nil ? Color.secondary : Color.accentColor)
        .help(Text("Project key: samples with a known key are heard in it (the files are not changed)"))
    }

    @ViewBuilder private func keys(_ keys: [String]) -> some View {
        ForEach(keys, id: \.self) { key in
            Button {
                player.projectKey = key
            } label: {
                if player.projectKey == key { Image(systemName: "checkmark") }
                Text(Self.title(key))
            }
        }
    }

    /// "A minor · 8A".
    static func title(_ key: String) -> String {
        let info = MusicInfo(key: key)
        return [info.keyName, info.camelot].compactMap { $0 }.joined(separator: " · ")
    }
}
