import Foundation

/// What Print does to files, apart from the catalogue: the kept regions written as new files, an edit written into
/// the file itself. Never over another file; what is replaced goes to the Trash, from where it can be put back.
nonisolated enum BenchPrinter {
    /// Each kept region as a 24-bit WAV next to the recording (named after the region, or "<file> 2"…), with a few
    /// milliseconds of fade at the cuts so they do not click. Returns how many were written and what failed.
    static func writeRegions(_ regions: [SoundRegion], of source: URL, targetLoudness: Double) async -> (written: Int, failed: [String]) {
        let folder = source.deletingLastPathComponent()
        let stem = (source.lastPathComponent as NSString).deletingPathExtension
        var written = 0, failed: [String] = []
        for (index, region) in regions.enumerated() where region.keep {
            do {
                let piece = try await SpatialRenderer.renderEdit(
                    source: source, recipe: EditRecipe(start: region.start, end: region.end, fadeIn: 0.005, fadeOut: 0.005))
                let name = region.name.trimmingCharacters(in: .whitespaces).isEmpty ? "\(stem) \(index + 1)" : region.name
                let summary = await Exporter.export(
                    [Exporter.Item(url: piece, name: name, loudness: nil, truePeak: nil, samplePeak: nil)], to: folder,
                    mode: .asItIs, targetLoudness: targetLoudness, mono: false, format: .wav)
                written += summary.written
                failed += summary.failed
            } catch {
                failed.append("\(stem) \(index + 1)")
            }
        }
        return (written, failed)
    }

    /// The edit written into the file: rendered in its own format family (WAV or AIFF, 24 bit), the original put in
    /// the Trash, the new file in its place. An MP3 or FLAC becomes a WAV beside where it was, never over another
    /// file. Returns where the file is now.
    @discardableResult
    static func replaceWithEdit(_ source: URL, recipe: EditRecipe, targetLoudness: Double,
                                trash: (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) async throws -> URL {
        let edited = try await SpatialRenderer.renderEdit(source: source, recipe: recipe)
        let aiff = ["aif", "aiff"].contains(source.pathExtension.lowercased())
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("SoundFinder-print-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let stem = (source.lastPathComponent as NSString).deletingPathExtension
        let summary = await Exporter.export(
            [Exporter.Item(url: edited, name: stem, loudness: nil, truePeak: nil, samplePeak: nil)], to: temporary,
            mode: .asItIs, targetLoudness: targetLoudness, mono: false, format: aiff ? .aiff : .wav)
        guard summary.written == 1,
              let made = try FileManager.default.contentsOfDirectory(at: temporary, includingPropertiesForKeys: nil).first else {
            throw AudioProcessorError.unreadable
        }
        var destination = source.deletingLastPathComponent().appendingPathComponent(made.lastPathComponent)
        if destination.standardizedFileURL != source.standardizedFileURL, FileManager.default.fileExists(atPath: destination.path) {
            var used = Set<String>()
            destination = Exporter.uniqueURL(in: destination.deletingLastPathComponent(), name: destination.lastPathComponent, used: &used)
        }
        try trash(source)
        try FileManager.default.moveItem(at: made, to: destination)
        return destination
    }
}
