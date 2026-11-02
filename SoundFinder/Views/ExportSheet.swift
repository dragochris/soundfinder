import SwiftUI

/// Exporting a playlist or a selection: copies of the originals, or new files at matched loudness.
struct ExportSheet: View {
    let request: ExportRequest
    @Environment(\.library) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var mode: ExportMode = .originals
    @State private var mono = false
    @State private var applyMaster = false
    @State private var format: ExportFormat = .wav
    @Environment(\.player) private var player

    private var analysed: Int { request.sounds.filter { $0.analysis != nil }.count }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Export “\(request.title)”").font(.headline)
            Text("\(request.sounds.count) sounds go into a new folder named after the list. The original files are not changed.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("", selection: $mode) {
                ForEach(ExportMode.allCases) { mode in Text(mode.title).tag(mode) }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()

            if mode == .matchLoudness {
                Text("Every sound at \(Int(Prefs.matchLoudnessTarget)) LUFS (set in Settings), true peaks under −1 dBTP. \(request.sounds.count - analysed) sounds not analysed yet are measured while exporting.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if mode != .originals {
                Toggle("Mix to mono", isOn: $mono)
                if player.masterGainDB != 0 {
                    Toggle("Apply the master gain (\(FaderLaw.gainText(player.masterGainDB)))", isOn: $applyMaster)
                }
                Picker("Format", selection: $format) {
                    ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                }
                .fixedSize()
                Text("Rendered files keep the original sample rate and carry each sound's edit, if it has one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Choose Folder…") {
                    let request = request, mode = mode, mono = mono, format = format
                    let master = applyMaster && mode != .originals ? player.masterGainDB : 0
                    Task { await library.export(request, mode: mode, mono: mono && mode != .originals, masterGainDB: master, format: format) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
