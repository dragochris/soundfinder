import AppKit
import MapKit
import SwiftUI
import UniformTypeIdentifiers

/// Get Info (⌘I), as Apple Music has it: the details of one sound or of several at once. Details (title, artist,
/// album, genre, year, tempo, key), Description (designer, keywords, description), and for one sound its source and
/// licence, how it was recorded and its file. Several sounds: a field that differs between them shows "Mixed" and
/// only the fields changed are written, to all of them. Stored in the library only: the audio file is never modified,
/// and a rescan keeps what was set here.
struct SoundInfoView: View {
    let sounds: [Sound]
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss

    /// Each text field's value when the sheet opened: the shared value, or "" when the sounds differ.
    private let start: [Field: String]
    private let mixed: Set<Field>
    @State private var values: [Field: String]
    @State private var info: RecordingInfo
    @State private var hasExpiry: Bool
    @State private var hasRecordingDate: Bool
    @State private var latitude: String
    @State private var longitude: String
    @State private var tab: Tab
    @State private var cover = CoverEdit.unchanged

    enum Field: CaseIterable { case title, artist, album, genre, year, bpm, key, designer, keywords, description }
    enum Tab { case details, description, source, recording, file }
    /// A picture chosen or dropped (kept by SoundFinder when saved), or back to the files' own cover.
    enum CoverEdit { case unchanged, chosen(NSImage), removed }

    init(sounds: [Sound]) {
        self.sounds = sounds
        func value(_ field: Field, of sound: Sound) -> String {
            switch field {
            case .title: return sound.title
            case .artist: return sound.artist
            case .album: return sound.album
            case .genre: return sound.genre
            case .year: return sound.year.map(String.init) ?? ""
            case .bpm: return sound.music?.bpm.map { String(format: "%g", ($0 * 10).rounded() / 10) } ?? ""
            case .key: return sound.music?.key ?? ""
            case .designer: return sound.designer
            case .keywords: return sound.keywords
            case .description: return sound.description
            }
        }
        var start: [Field: String] = [:], mixed: Set<Field> = []
        for field in Field.allCases {
            let all = Set(sounds.map { value(field, of: $0) })
            if all.count > 1 { mixed.insert(field) }
            start[field] = all.count == 1 ? all.first! : ""
        }
        self.start = start
        self.mixed = mixed
        _values = State(initialValue: start)
        let first = sounds.first
        _info = State(initialValue: first?.info ?? RecordingInfo())
        _hasExpiry = State(initialValue: first?.info.licenceExpires != nil)
        _hasRecordingDate = State(initialValue: first?.info.recordedAt != nil)
        _latitude = State(initialValue: first?.info.latitude.map { String(format: "%.5f", $0) } ?? "")
        _longitude = State(initialValue: first?.info.longitude.map { String(format: "%.5f", $0) } ?? "")
        _tab = State(initialValue: sounds.contains { $0.kind == .music } ? .details : .description)
    }

    private var single: Sound? { sounds.count == 1 ? sounds.first : nil }
    private var hasMusic: Bool { sounds.contains { $0.kind == .music } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            Picker("", selection: $tab) {
                if hasMusic { Text("Details").tag(Tab.details) }
                Text("Description").tag(Tab.description)
                if single != nil {
                    Text("Source & Licence").tag(Tab.source)
                    Text("Recording").tag(Tab.recording)
                    Text("File").tag(Tab.file)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch tab {
                case .details: details
                case .description: describing
                case .source: sourceAndLicence
                case .recording: recording
                case .file: file
                }
            }
            .frame(minHeight: 280, alignment: .top)

            Text(sounds.count == 1 ? "Saved in the library; the audio file is not changed. A rescan keeps what you set here."
                 : "Only the fields you change are written, to all \(sounds.count) sounds. The audio files are not changed.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                if let single {
                    Button("Revert to File Metadata") {
                        library.revertMetadata(for: single)
                        dismiss()
                    }
                    // Reverting re-reads the file, which a missing sound does not have.
                    .disabled(!single.metadataEdited || single.missing)
                    .help(Text("Go back to what the file says. The licence is kept."))
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 560)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 12) {
            ZStack {
                Image(systemName: sounds.count > 1 ? "square.stack" : hasMusic ? "music.note" : "waveform")
                    .font(.system(size: 30)).foregroundStyle(.secondary)
                    .frame(width: 64, height: 64)
                    .background(RoundedRectangle(cornerRadius: 6).fill(.quaternary))
                // the album cover over it, when there is one
                switch cover {
                case .chosen(let picture):
                    Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: 64, height: 64).clipShape(RoundedRectangle(cornerRadius: 6))
                case .removed:
                    if let single, single.kind == .music { CoverArt(sound: withoutKeptCover(single), size: 64) }
                case .unchanged:
                    if let single, single.kind == .music { CoverArt(sound: single, size: 64) }
                }
            }
            .dropDestination(for: URL.self) { urls, _ in
                guard hasMusic, let picture = urls.first.flatMap(NSImage.init(contentsOf:)) else { return false }
                cover = .chosen(picture)
                return true
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(single?.displayName ?? String(localized: "\(sounds.count) Sounds")).font(.headline).lineLimit(1)
                let subtitle = [values[.artist] ?? "", values[.album] ?? ""].filter { !$0.isEmpty }.joined(separator: " — ")
                if !subtitle.isEmpty { Text(subtitle).foregroundStyle(.secondary).lineLimit(1) }
                if let single { Text(single.fileName).font(.caption).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle) }
            }
            if hasMusic {
                Spacer()
                Menu("Cover") {
                    Button("Choose Image…", action: chooseCover)
                    Button("Use the File’s Own") { cover = .removed }
                        .disabled(!sounds.contains { !$0.cover.isEmpty } && !isChosen)
                }
                .fixedSize()
                .help(Text("A cover SoundFinder keeps for these tracks (or drop a picture on the square). The audio files are not changed."))
            }
        }
    }

    private func withoutKeptCover(_ sound: Sound) -> Sound {
        var plain = sound
        plain.cover = ""
        return plain
    }

    private var isChosen: Bool {
        if case .chosen = cover { return true }
        return false
    }

    private func chooseCover() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK, let picture = panel.url.flatMap(NSImage.init(contentsOf:)) { cover = .chosen(picture) }
    }

    // MARK: - Tabs

    private var details: some View {
        Form {
            if let single { TextField("Title", text: binding(.title), prompt: Text(single.fileName)) }
            field("Artist", .artist)
            field("Album", .album)
            HStack {
                field("Genre", .genre)
                Menu {
                    ForEach(knownGenres, id: \.self) { genre in Button(genre) { values[.genre] = genre } }
                } label: { Image(systemName: "chevron.up.chevron.down") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(knownGenres.isEmpty)
                .help(Text("The genres already in the library"))
            }
            field("Year", .year).frame(maxWidth: 200)
            field("BPM", .bpm).frame(maxWidth: 200)
            Picker("Key", selection: binding(.key)) {
                Text(mixed.contains(.key) ? String(localized: "Mixed") : "–").tag("")
                ForEach(TempoKeyEditor.keys, id: \.self) { name in
                    let key = MusicInfo(key: name)
                    Text("\(key.keyName ?? name) · \(key.camelot ?? "")").tag(name)
                }
            }
            .fixedSize()
            Text("Tempo and key set here win over the analysis and the file name; Tempo & Key in the player can give them back to the analysis.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var describing: some View {
        Form {
            if let single, !hasMusic { TextField("Title", text: binding(.title), prompt: Text(single.fileName)) }
            field("Designer", .designer)
            field("Keywords", .keywords, prompt: "door, wood, heavy")
            VStack(alignment: .leading, spacing: 4) {
                Text("Description")
                TextEditor(text: binding(.description))
                    .font(.body)
                    .frame(minHeight: 110)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
                    .overlay(alignment: .topLeading) {
                        if mixed.contains(.description), values[.description, default: ""].isEmpty {
                            Text("Mixed").foregroundStyle(.tertiary).padding(6).allowsHitTesting(false)
                        }
                    }
            }
        }
    }

    private var sourceAndLicence: some View {
        Form {
            TextField("Source", text: $info.source, prompt: Text("Library, vendor or person"))
            TextField("Licence", text: $info.licence, prompt: Text("Royalty-free, CC-BY, project only…"))
            Toggle("The licence expires", isOn: $hasExpiry)
            if hasExpiry {
                DatePicker("Expires on", selection: Binding(
                    get: { info.licenceExpires ?? Date().addingTimeInterval(365 * 86_400) },
                    set: { info.licenceExpires = $0 }), displayedComponents: .date)
                if info.licenceExpired() {
                    Label("Expired", systemImage: "exclamationmark.circle").foregroundStyle(.orange)
                }
            }
        }
    }

    private var recording: some View {
        Form {
            TextField("Microphone", text: $info.microphone)
            TextField("Recorder and gear", text: $info.gear)
            Toggle("Recording date", isOn: $hasRecordingDate)
            if hasRecordingDate {
                DatePicker("Recorded on", selection: Binding(
                    get: { info.recordedAt ?? Date() }, set: { info.recordedAt = $0 }))
            }
            TextField("Location", text: $info.location, prompt: Text("Place name"))
            HStack {
                TextField("Latitude", text: $latitude, prompt: Text("46.64"))
                TextField("Longitude", text: $longitude, prompt: Text("11.69"))
            }
            if let coordinate {
                Map(initialPosition: .region(MKCoordinateRegion(
                    center: coordinate, span: MKCoordinateSpan(latitudeDelta: 0.2, longitudeDelta: 0.2)))) {
                    Marker(info.location.isEmpty ? (single?.displayName ?? "") : info.location, coordinate: coordinate)
                }
                .id("\(coordinate.latitude),\(coordinate.longitude)")
                .frame(height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    @ViewBuilder private var file: some View {
        if let single {
            Form {
                LabeledContent("Where") {
                    HStack(alignment: .top) {
                        Text(single.path).textSelection(.enabled).lineLimit(3).truncationMode(.middle)
                        Button { library.reveal([single]) } label: { Image(systemName: "magnifyingglass") }
                            .buttonStyle(.borderless)
                            .help(Text("Show in Finder"))
                    }
                }
                LabeledContent("Format", value: [single.format.uppercased(), single.sampleFormat, single.channelLabel]
                    .filter { !$0.isEmpty }.joined(separator: " · "))
                LabeledContent("Duration", value: single.duration.map { TimeText.clock($0) } ?? "–")
                LabeledContent("Size", value: ByteCountFormatter.string(fromByteCount: single.fileSize, countStyle: .file))
                LabeledContent("Added", value: single.addedAt.formatted(date: .abbreviated, time: .shortened))
                LabeledContent("Modified", value: single.modified.formatted(date: .abbreviated, time: .shortened))
                if single.missing { Label("Missing: the file is not where it was last seen", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
            }
        }
    }

    // MARK: - Fields

    private func binding(_ field: Field) -> Binding<String> {
        Binding(get: { values[field, default: ""] }, set: { values[field] = $0 })
    }

    private func field(_ title: LocalizedStringKey, _ field: Field, prompt: String? = nil) -> some View {
        TextField(title, text: binding(field),
                  prompt: mixed.contains(field) ? Text("Mixed") : prompt.map { Text($0) })
    }

    /// The genres of the sounds listed now, the most used first.
    private var knownGenres: [String] {
        let counts = library.sounds.reduce(into: [String: Int]()) { counts, sound in
            let genre = sound.genre.trimmingCharacters(in: .whitespaces)
            if !genre.isEmpty { counts[genre, default: 0] += 1 }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(40).map(\.key)
    }

    private var coordinate: CLLocationCoordinate2D? {
        guard let lat = CollectionRule.number(latitude), let lon = CollectionRule.number(longitude),
              abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    /// A field counts as changed when it differs from what it showed; a "Mixed" field left empty stays as it is.
    private func changed(_ field: Field) -> String? {
        let now = values[field, default: ""]
        if now == start[field, default: ""] { return nil }
        if mixed.contains(field) && now.isEmpty { return nil }
        return now
    }

    private func save() {
        var change = SoundRepository.InfoChange()
        change.title = single == nil ? nil : changed(.title)
        change.artist = changed(.artist)
        change.album = changed(.album)
        change.genre = changed(.genre)
        if let year = changed(.year) {
            let number = Int(year.trimmingCharacters(in: .whitespaces))
            change.year = .some(number.flatMap { (1000...2999).contains($0) ? $0 : nil })
        }
        change.designer = changed(.designer)
        change.keywords = changed(.keywords)
        change.description = changed(.description)
        var bpm: Double??
        if let text = changed(.bpm) {
            bpm = .some(CollectionRule.number(text).flatMap { (20...400).contains($0) ? ($0 * 10).rounded() / 10 : nil })
        }
        switch cover {
        case .unchanged: break
        case .chosen(let picture): change.cover = library.storeCover(picture)
        case .removed: change.cover = ""
        }
        let key: String?? = changed(.key).map { $0.isEmpty ? nil : $0 }
        var recording: RecordingInfo?
        if single != nil {
            var edited = info
            if !hasExpiry { edited.licenceExpires = nil }
            if !hasRecordingDate { edited.recordedAt = nil }
            edited.latitude = coordinate?.latitude
            edited.longitude = coordinate?.longitude
            if edited != sounds[0].info { recording = edited }
        }
        library.saveInfo(change, recording: recording, bpm: bpm, key: key, for: sounds)
        dismiss()
    }
}
