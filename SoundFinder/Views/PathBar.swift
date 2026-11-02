import SwiftUI

/// Finder's path bar for sounds: the folders from the scanned folder down to the selected sound.
/// Click a folder to list the sounds inside it.
struct PathBar: View {
    let sound: Sound?
    @Environment(\.library) private var library

    var body: some View {
        HStack(spacing: 4) {
            if let sound {
                let crumbs = library.crumbs(for: sound)
                ForEach(Array(crumbs.enumerated()), id: \.element.id) { index, crumb in
                    if index > 0 {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    if let folder = crumb.folder {
                        Button {
                            library.browse(folder)
                        } label: {
                            Label(crumb.label, systemImage: "folder.fill")
                                .labelStyle(.titleAndIcon)
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help(Text("Show the sounds in this folder"))
                    } else {
                        Label(crumb.label, systemImage: "waveform")
                            .foregroundStyle(.primary)
                    }
                }
            } else {
                Text(" ")
            }
            Spacer(minLength: 0)
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }
}

/// A small coloured dot for a tag, the same colour every time (Finder's tag dots).
struct TagDot: View {
    let name: String

    var body: some View {
        Circle()
            .fill(Self.color(for: name))
            .frame(width: 9, height: 9)
    }

    /// A pleasant hue picked from the name, stable between launches.
    static func color(for name: String) -> Color {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in name.lowercased().utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
        return Color(hue: Double(hash % 360) / 360, saturation: 0.55, brightness: 0.9)
    }
}
