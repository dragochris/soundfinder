import AVFoundation
import SwiftUI

/// The album cover of a track, read from its file when the player shows it (it is not kept in the catalogue). Nothing
/// when the file has none; the tooltip has the artist, the album and the year.
struct CoverArt: View {
    let sound: Sound
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 3))
                    .help(Text(caption))
            }
        }
        .task(id: sound.id) { image = await Self.load(sound.url) }
    }

    private var caption: String {
        [sound.artist, sound.album, sound.year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    /// The first picture among the file's tags (ID3 APIC, MP4 covr, FLAC picture).
    static func load(_ url: URL) async -> NSImage? {
        if url.pathExtension.lowercased() == "flac" {
            return await Task.detached(priority: .utility) { MetadataReader.flacPicture(url: url) }.value.flatMap(NSImage.init(data:))
        }
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata),
              let artwork = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
              let data = try? await artwork.load(.dataValue) else { return nil }
        return NSImage(data: data)
    }
}
