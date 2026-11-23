import AVFoundation
import SwiftUI

/// The album cover of a track: the one SoundFinder keeps for it (found online or chosen in Get Info), else the one in
/// its file, read when shown (it is not kept in the catalogue). Nothing when there is neither; the tooltip has the
/// artist, the album and the year.
struct CoverArt: View {
    let sound: Sound
    var size: CGFloat = 20
    @Environment(\.library) private var library
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size > 30 ? 6 : 3))
                    .help(Text(caption))
            }
        }
        .task(id: "\(sound.id)|\(sound.cover)") {
            if let kept = library.coverURL(sound.cover), let picture = NSImage(contentsOf: kept) {
                image = picture
            } else {
                image = await Self.embeddedData(sound.url).flatMap(NSImage.init(data:))
            }
        }
    }

    private var caption: String {
        [sound.artist, sound.album, sound.year.map(String.init) ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
    }

    /// The first picture among the file's tags (ID3 APIC, MP4 covr, FLAC picture).
    nonisolated static func embeddedData(_ url: URL) async -> Data? {
        if url.pathExtension.lowercased() == "flac" {
            return await Task.detached(priority: .utility) { MetadataReader.flacPicture(url: url) }.value
        }
        let asset = AVURLAsset(url: url)
        guard let items = try? await asset.load(.commonMetadata),
              let artwork = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first else { return nil }
        return try? await artwork.load(.dataValue)
    }
}
