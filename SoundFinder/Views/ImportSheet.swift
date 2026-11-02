import AppKit
import SwiftUI

/// Shown before anything is imported (a folder, or files chosen or dropped): what it holds, where it goes, what is
/// already in the library or looks wrong, the type of each part, and tags and recording details for all of it.
/// Everything can be left as it is ("Decide later" keeps proposals waiting in Review).
struct ImportSheet: View {
    @State var plan: ImportPlan
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var showsProblems = false

    private enum Placement: Hashable { case inPlace, copy, move }

    private var placement: Binding<Placement> {
        Binding(
            get: {
                switch plan.destination {
                case .inPlace: return .inPlace
                case .copy: return .copy
                case .move: return .move
                }
            },
            set: { value in
                let folder = plan.destination.folder ?? defaultTarget
                switch value {
                case .inPlace: plan.destination = .inPlace
                case .copy: plan.destination = .copy(folder)
                case .move: plan.destination = .move(folder)
                }
            })
    }

    /// The first library folder, or the Music folder when there is none yet.
    private var defaultTarget: URL {
        library.rootPaths.values.sorted().first.map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.urls(for: .musicDirectory, in: .userDomainMask)[0]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if plan.totalFiles == 0 {
                Text("No audio files were found here.").foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        findings
                        destination
                        types
                        common
                        options
                    }
                    .padding(.trailing, 6)
                }
                .frame(minHeight: 360, maxHeight: 560)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    library.importPlan = nil
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                Button("Import and Review") {
                    var chosen = plan
                    chosen.review = true
                    Task { await library.performImport(chosen) }
                    dismiss()
                }
                .disabled(plan.totalFiles == 0 || (plan.destination == .inPlace && !plan.canStayInPlace))
                .help(Text("Then look at them one by one on the bench: keep, discard, cut into takes, before they are part of the library"))
                Button(importTitle) {
                    let chosen = plan
                    Task { await library.performImport(chosen) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(plan.totalFiles == 0 || (plan.destination == .inPlace && !plan.canStayInPlace))
            }
        }
        .padding()
        .frame(width: 680)
    }

    private var importTitle: LocalizedStringKey {
        switch plan.destination {
        case .inPlace: return "Import"
        case .copy: return "Copy and Import"
        case .move: return "Move and Import"
        }
    }

    // MARK: - Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Import “\(plan.title)”").font(.headline)
            Text(summary).font(.callout).foregroundStyle(.secondary)
        }
    }

    /// "312 files · 4.2 GB · 3 h 12 min · WAV 300, MP3 12".
    private var summary: String {
        var parts = [String(localized: "\(plan.totalFiles) audio files"),
                     ByteCountFormatter.string(fromByteCount: plan.totalSize, countStyle: .file)]
        if plan.totalDuration > 0 { parts.append(ListText.duration(plan.totalDuration)) }
        parts.append(plan.formats.sorted { $0.value > $1.value }.map { "\($0.key.uppercased()) \($0.value)" }.joined(separator: ", "))
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var findings: some View {
        if !plan.duplicates.isEmpty || !plan.problems.isEmpty || plan.onlineOnly > 0 {
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    if !plan.duplicates.isEmpty {
                        Toggle("Leave out the \(plan.duplicates.count) files already in the library (same content)", isOn: $plan.skipDuplicates)
                    }
                    if !plan.problems.isEmpty {
                        DisclosureGroup("\(plan.problems.count) files look wrong", isExpanded: $showsProblems) {
                            ForEach(plan.problems.prefix(200)) { problem in
                                HStack {
                                    Text(problem.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                                    Spacer()
                                    Text(problem.reason).foregroundStyle(.orange)
                                }
                                .font(.caption)
                            }
                        }
                        Text("They are imported all the same: look at them in the list, or leave them out by hand.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if plan.onlineOnly > 0 {
                        Label("\(plan.onlineOnly) files are online only (in the cloud): they are listed by name and analysed once they are on the Mac.",
                              systemImage: "icloud")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Where").font(.subheadline.weight(.semibold))
            Picker("Where", selection: placement) {
                Text("Catalogue them where they are").tag(Placement.inPlace).disabled(!plan.canStayInPlace)
                Text("Copy them into a library folder").tag(Placement.copy)
                Text("Move them into a library folder").tag(Placement.move)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            if let folder = plan.destination.folder {
                HStack {
                    Image(systemName: "folder").foregroundStyle(Color.accentColor)
                    Text(plan.importedFolder.path).lineLimit(1).truncationMode(.middle).font(.callout)
                    Spacer()
                    Menu("Library Folder") {
                        ForEach(library.rootPaths.values.sorted(), id: \.self) { path in
                            Button((path as NSString).lastPathComponent) { setTarget(URL(fileURLWithPath: path)) }
                        }
                        Divider()
                        Button("Choose…") { chooseTarget(from: folder) }
                    }
                    .fixedSize()
                }
                Text(placementNote).font(.caption).foregroundStyle(.secondary)
            } else if let root = plan.insideRoot {
                Text("Already inside the library folder “\((root as NSString).lastPathComponent)”: it is checked again, not added twice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var placementNote: String {
        if case .move = plan.destination {
            return String(localized: "The files keep their subfolders and are never written over. Moved to another disk, they are copied and the originals go to the Trash, from where they can be put back.")
        }
        return String(localized: "The files keep their subfolders and are never written over; the originals stay where they are.")
    }

    private func setTarget(_ url: URL) {
        if case .move = plan.destination { plan.destination = .move(url) } else { plan.destination = .copy(url) }
    }

    private func chooseTarget(from folder: URL) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = String(localized: "Choose")
        if panel.runModal() == .OK, let url = panel.url { setTarget(url) }
    }

    private var types: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Type").font(.subheadline.weight(.semibold))
                Spacer()
                Button("Use All Proposals") {
                    for index in plan.folders.indices {
                        if let proposal = plan.folders[index].proposal { plan.folders[index].choice = .kind(proposal) }
                    }
                }
                .disabled(!plan.folders.contains { $0.proposal != nil })
                Menu("Set All To") {
                    ForEach(SoundKind.allCases) { kind in
                        Button(kind.title) { setAll(.kind(kind)) }
                    }
                    Divider()
                    Button("Decide later") { setAll(.later) }
                    Button("Not classified") { setAll(.none) }
                }
                .fixedSize()
            }
            .controlSize(.small)
            ForEach($plan.folders) { $folder in
                HStack(spacing: 10) {
                    Image(systemName: folder.path.isEmpty ? "doc.on.doc" : "folder").foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(plan.files == nil ? folder.name : plan.title).lineLimit(1)
                        Text("\(folder.fileCount) files").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let proposal = folder.proposal {
                        Text("Looks like \(proposal.title) (\(Int(folder.confidence * 100))%)").font(.caption).foregroundStyle(.purple)
                    }
                    Picker("Type", selection: $folder.choice) {
                        Text("Decide later").tag(ImportChoice.later)
                        Text("Not classified").tag(ImportChoice.none)
                        Divider()
                        ForEach(SoundKind.allCases) { kind in
                            Text(kind.title).tag(ImportChoice.kind(kind))
                        }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
            }
        }
    }

    private var common: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("For all of them").font(.subheadline.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                GridRow {
                    Text("Tags")
                    TextField("rain, roof, night", text: $plan.tags).gridCellColumns(3)
                }
                GridRow {
                    Text("Source")
                    TextField("Own recording, a library…", text: $plan.source)
                    Text("Licence")
                    TextField("", text: $plan.licence)
                }
                GridRow {
                    Text("Microphone")
                    TextField("", text: $plan.microphone)
                    Text("Location")
                    TextField("", text: $plan.location)
                }
            }
            Text("Tags are added; the other details fill in only what the files do not say already.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Analyze audio now", isOn: $plan.analyze)
                .help(Text("Off: the files are listed and searchable right away; choose Analyze Now later, for a selection or the whole folder"))
            if plan.files == nil, plan.insideRoot == nil {
                Toggle("Watch this folder and import new files by themselves", isOn: $plan.watch)
            }
            Text("Proposals for tags and categories follow Settings ▸ Automation; they wait in Review until you decide.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func setAll(_ choice: ImportChoice) {
        for index in plan.folders.indices { plan.folders[index].choice = choice }
    }
}
