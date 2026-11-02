import MapKit
import SwiftUI

/// Edit what describes one sound: title, description, designer, keywords; where it comes from and its
/// licence; how and where it was recorded. Stored in the library only: the audio file is never modified.
struct MetadataEditorView: View {
    let sound: Sound
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var description: String
    @State private var designer: String
    @State private var keywords: String
    @State private var info: RecordingInfo
    @State private var hasExpiry: Bool
    @State private var hasRecordingDate: Bool
    @State private var latitude: String
    @State private var longitude: String
    @State private var tab = 0

    init(sound: Sound) {
        self.sound = sound
        _title = State(initialValue: sound.title)
        _description = State(initialValue: sound.description)
        _designer = State(initialValue: sound.designer)
        _keywords = State(initialValue: sound.keywords)
        _info = State(initialValue: sound.info)
        _hasExpiry = State(initialValue: sound.info.licenceExpires != nil)
        _hasRecordingDate = State(initialValue: sound.info.recordedAt != nil)
        _latitude = State(initialValue: sound.info.latitude.map { String(format: "%.5f", $0) } ?? "")
        _longitude = State(initialValue: sound.info.longitude.map { String(format: "%.5f", $0) } ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Edit Metadata").font(.headline)
                Text(sound.fileName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }

            Picker("", selection: $tab) {
                Text("Description").tag(0)
                Text("Source & Licence").tag(1)
                Text("Recording").tag(2)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch tab {
                case 0: describing
                case 1: sourceAndLicence
                default: recording
                }
            }
            .frame(minHeight: 260, alignment: .top)

            Text("Saved in the library; the audio file is not changed. Searches also look in these fields.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Revert to File Metadata") {
                    library.revertMetadata(for: sound)
                    dismiss()
                }
                // Reverting re-reads the file, which a missing sound does not have.
                .disabled(!sound.metadataEdited || sound.missing)
                .help(Text("Go back to what the file says. The licence is kept."))
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Save") { save() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 520)
    }

    private var describing: some View {
        Form {
            TextField("Title", text: $title, prompt: Text(sound.fileName))
            TextField("Designer", text: $designer)
            TextField("Keywords", text: $keywords, prompt: Text("door, wood, heavy"))
            VStack(alignment: .leading, spacing: 4) {
                Text("Description")
                TextEditor(text: $description)
                    .font(.body)
                    .frame(minHeight: 110)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(.separator))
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
                    Marker(info.location.isEmpty ? sound.displayName : info.location, coordinate: coordinate)
                }
                .id("\(coordinate.latitude),\(coordinate.longitude)")
                .frame(height: 140)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    private var coordinate: CLLocationCoordinate2D? {
        guard let lat = CollectionRule.number(latitude), let lon = CollectionRule.number(longitude),
              abs(lat) <= 90, abs(lon) <= 180 else { return nil }
        return CLLocationCoordinate2D(latitude: lat, longitude: lon)
    }

    private func save() {
        var info = info
        if !hasExpiry { info.licenceExpires = nil }
        if !hasRecordingDate { info.recordedAt = nil }
        info.latitude = coordinate?.latitude
        info.longitude = coordinate?.longitude
        var metadata = EmbeddedMetadata(title: title, description: description, designer: designer, keywords: keywords)
        metadata.info = info
        library.saveMetadata(metadata, for: sound)
        dismiss()
    }
}
