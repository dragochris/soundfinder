import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Import's desk, its own place rather than a list: where folders and files are dropped or chosen, the cards and sticks
/// connected with audio the library does not have yet, Import's pages with what waits in each, and the last imports
/// with where their sounds went. Nothing comes in before the preview is confirmed.
struct ImportDesk: View {
    @Environment(\.library) private var library
    @State private var recent: [SoundRepository.ImportRecord] = []
    @State private var isTargeted = false

    var body: some View {
        ScrollView {
            ImportDeskContent(recent: recent, isTargeted: isTargeted)
        }
        .dropDestination(for: URL.self) { urls, _ in
            let files = urls.filter(\.isFileURL)
            guard !files.isEmpty else { return false }
            Task { await library.prepareImport(files) }
            return true
        } isTargeted: { isTargeted = $0 }
        .task(id: library.listRevision) { recent = library.recentImports() }
    }
}

/// What the desk shows, inside its scroll view.
struct ImportDeskContent: View {
    @Environment(\.library) private var library
    let recent: [SoundRepository.ImportRecord]
    let isTargeted: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            dropZone
            if !library.newVolumes.isEmpty { volumes }
            tiles
            if !recent.isEmpty { history }
        }
        .padding(24)
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
    }

    // MARK: - Parts

    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
            Text("Drop folders or audio files here").font(.title3)
            if library.isPreparingImport {
                ProgressView().controlSize(.small)
            } else {
                Button("Choose Folders or Files…", action: choose)
            }
            Text("Nothing comes in before you confirm: first you see what is there, where it goes and what the library already has.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 180)
        .background(RoundedRectangle(cornerRadius: 12).fill(isTargeted ? Color.accentColor.opacity(0.08) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 12)
            .strokeBorder(isTargeted ? Color.accentColor : Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])))
    }

    private var volumes: some View {
        VStack(spacing: 8) {
            ForEach(library.newVolumes) { found in
                HStack(spacing: 12) {
                    Image(systemName: "sdcard").font(.title2).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(found.name).font(.headline)
                        Text(found.files.count == 1 ? String(localized: "1 audio file the library does not have yet")
                             : String(localized: "\(ListText.count(found.files.count)) audio files the library does not have yet"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Ignore") { library.ignoreVolume(found) }
                        .help(Text("Not offered again until it is connected again"))
                    Button("Import…") { Task { await library.importVolume(found) } }
                        .buttonStyle(.borderedProminent)
                        .help(Text("Shows them first, to choose where they are copied"))
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
            }
        }
    }

    private var tiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 12)], spacing: 12) {
            tile(.arrived, value: library.recentCount)
            tile(.toClassify, value: library.kindCounts[""] ?? 0)
            if Prefs.currentLevel != .finderOnly || library.pendingSuggestionCount > 0 {
                tile(.review, value: library.pendingSuggestionCount, tint: .purple)
            }
            tile(.bench, value: library.benchCount)
            Button { library.openImportPage(.health) } label: {
                TileLabel(symbol: ImportPage.health.symbol, title: ImportPage.health.title,
                          value: library.healthIssueCount == 0 ? String(localized: "All good") : ListText.count(library.healthIssueCount),
                          tint: library.healthIssueCount == 0 ? .green : .orange)
            }
            .buttonStyle(.plain)
            .help(Text(ImportPage.health.detail))
            if library.missingCount > 0 { tile(.missing, value: library.missingCount, tint: .orange) }
            if library.hiddenCount > 0 {
                Button { library.toggleShowHidden() } label: {
                    TileLabel(symbol: "eye.slash", title: String(localized: "Hidden Clips"), value: ListText.count(library.hiddenCount), tint: .secondary)
                }
                .buttonStyle(.plain)
                .help(Text("Sounds you hid from the list; their files are where they were"))
            }
        }
    }

    private func tile(_ page: ImportPage, value: Int, tint: Color = .accentColor) -> some View {
        Button { library.openImportPage(page) } label: {
            TileLabel(symbol: page.symbol, title: page.title, value: ListText.count(value), tint: tint)
        }
        .buttonStyle(.plain)
        .help(Text(page.detail))
    }

    private var history: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Recent Imports").font(.headline)
            ForEach(recent) { record in
                Button { library.showImport(record) } label: {
                    HStack(spacing: 12) {
                        Text(record.date.formatted(date: .abbreviated, time: .shortened))
                            .foregroundStyle(.secondary)
                            .frame(width: 150, alignment: .leading)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(record.title).lineLimit(1)
                            Text(record.source).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Text(rooms(of: record)).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(Text("Lists the sounds of this import"))
                Divider()
            }
        }
    }

    /// Where the sounds went: "Studio 100 · Club 20 · To Classify 3".
    private func rooms(of record: SoundRepository.ImportRecord) -> String {
        [("club", Room.club.title), ("studio", Room.studio.title), ("cinema", Room.cinema.title), ("", ImportPage.toClassify.title)]
            .compactMap { key, title in record.rooms[key].map { "\(title) \(ListText.count($0))" } }
            .joined(separator: " · ")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        if panel.runModal() == .OK, !panel.urls.isEmpty {
            let urls = panel.urls
            Task { await library.prepareImport(urls) }
        }
    }
}

/// A tile of the desk: the page's symbol, how many wait there, its name.
private struct TileLabel: View {
    let symbol: String
    let title: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: symbol).font(.title3).foregroundStyle(tint).frame(height: 22)
            Text(value).font(.system(size: 24, weight: .semibold)).monospacedDigit().lineLimit(1)
            Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(.quaternary.opacity(0.5)))
        .contentShape(RoundedRectangle(cornerRadius: 10))
    }
}
