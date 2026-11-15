import SwiftUI

/// Library Health: the last check of every folder (at launch, or Rescan), which disks are not connected, and the
/// files that went missing, are new or changed since you last looked, each with what can be done about it. One
/// place for "Review Library Changes": scans apply what they find (new files come in, changed ones are read
/// again, vanished ones are marked missing, never deleted), and this is where you see it.
struct HealthView: View {
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    /// Shown as a page of Import, filling it, with no Close button.
    var embedded = false

    private var folders: [(id: Int64, path: String, volume: VolumeKind)] {
        library.rootPaths.sorted { $0.key < $1.key }.map { ($0.key, $0.value, library.volumes[$0.key] ?? .local) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("Library Health").font(.headline)
                Spacer()
                Text(library.healthIssueCount == 0 ? "All is well" : "\(ListText.count(library.healthIssueCount)) to look at")
                    .foregroundStyle(library.healthIssueCount == 0 ? .green : .orange)
            }

            section("Last check", systemImage: "clock") {
                if let check = library.lastCheck {
                    Text("\(check.date.formatted(date: .abbreviated, time: .shortened)): \(check.scanned.count) folders scanned in \(TimeText.length(check.duration))"
                         + (check.notConnected.isEmpty ? "." : "; \(check.notConnected.count) not connected, left as they were."))
                } else {
                    Text(library.isScanning ? "Checking the folders…" : "Not checked since launch.")
                }
                Spacer()
                Button("Check Now") { Task { await library.rescanAll() } }
                    .disabled(library.isScanning)
            }

            section("Folders", systemImage: "externaldrive") {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(folders, id: \.id) { folder in
                        HStack(spacing: 6) {
                            Image(systemName: folder.volume.symbol)
                                .foregroundStyle(folder.volume == .unavailable ? .orange : .secondary)
                            Text((folder.path as NSString).lastPathComponent).lineLimit(1)
                            Text(folder.volume == .unavailable ? String(localized: "Not connected") : folder.volume.title)
                                .font(.caption)
                                .foregroundStyle(folder.volume == .unavailable ? .orange : .secondary)
                            Spacer()
                            if folder.volume != .unavailable {
                                Button("Show in Finder") { NSWorkspace.shared.open(URL(fileURLWithPath: folder.path)) }
                                    .buttonStyle(.link)
                            }
                        }
                        .help(Text(folder.path))
                    }
                    if folders.contains(where: { $0.volume == .unavailable }) {
                        Text("Sounds on a disk that is not connected stay as they are: nothing is marked missing. Connect it and choose Check Now.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            section("Missing files", systemImage: "exclamationmark.triangle") {
                Text(library.missingCount == 0 ? "None." : "\(ListText.count(library.missingCount)) sounds whose file is not where it was.")
                Spacer()
                if library.missingCount > 0 {
                    Button("Show") {
                        library.isShowingHealth = false
                        if !library.showMissing { library.toggleShowMissing() }
                    }
                    Button("Search a Folder…") { library.searchForMissing() }
                        .help(Text("Looks through a folder and everything inside it for these files, also renamed ones"))
                    Button("Remove…") {
                        library.isShowingHealth = false
                        library.isConfirmingRemoveMissing = true
                    }
                }
            }

            section("Changes since you last looked", systemImage: "arrow.triangle.2.circlepath") {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("\(ListText.count(library.newSinceSeen)) new")
                        Button("Show") { library.show(ChangeFilter(added: Prefs.healthSeenSince)) }
                            .disabled(library.newSinceSeen == 0)
                        Text("·").foregroundStyle(.secondary)
                        Text("\(ListText.count(library.changedSinceSeen)) changed or moved")
                        Button("Show") { library.show(ChangeFilter(changed: Prefs.healthSeenSince)) }
                            .disabled(library.changedSinceSeen == 0)
                    }
                    Text("Since \(Prefs.healthSeenSince.formatted(date: .abbreviated, time: .shortened)). Changed files keep their tags, stars and lists; moved ones were found by their content.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Mark as Seen") { library.markChangesSeen() }
                    .disabled(library.newSinceSeen + library.changedSinceSeen == 0)
            }

            section("Music in more than one file", systemImage: "square.on.square") {
                Text("The same track as WAV and MP3, or in two qualities: found by how it sounds (Full analysis).")
                Spacer()
                if library.isFindingDuplicates { ProgressView().controlSize(.small) }
                Button("Find Duplicates") {
                    library.isShowingHealth = false
                    library.findDuplicates()
                }
                .disabled(library.isFindingDuplicates)
            }

            if !embedded {
                HStack {
                    Spacer()
                    Button("Close") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
        .padding()
        .frame(width: embedded ? nil : 620)
        .frame(maxWidth: embedded ? .infinity : nil, maxHeight: embedded ? .infinity : nil, alignment: .topLeading)
    }

    private func section(_ title: String, systemImage: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: systemImage).font(.subheadline.weight(.semibold))
            HStack(alignment: .firstTextBaseline) { content() }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.secondary.opacity(0.08)))
        }
    }
}

/// What a search for missing files found: relocate them all in one go.
struct MissingSearchSheet: View {
    let search: MissingSearch
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Found \(ListText.count(search.matches.count)) of \(ListText.count(search.wanted)) missing files")
                .font(.headline)
            Text("In “\(search.folder.lastPathComponent)” and the folders inside it."
                 + (search.outside > 0 ? " \(search.outside) more were found outside your library folders: import their folder first." : ""))
                .font(.callout)
                .foregroundStyle(.secondary)
            List(search.matches, id: \.self) { match in
                HStack {
                    Text(match.url.lastPathComponent).lineLimit(1)
                    if match.renamed {
                        Text("renamed").font(.caption).foregroundStyle(.orange)
                            .help(Text("Found by its content under another name"))
                    }
                    Spacer()
                    Text(match.url.deletingLastPathComponent().path)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            .frame(minHeight: 220)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Relocate All") { library.relocateAll(search) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(search.matches.isEmpty)
            }
        }
        .padding()
        .frame(width: 640)
    }
}
