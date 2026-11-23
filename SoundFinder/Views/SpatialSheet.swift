import AVFoundation
import SwiftUI

/// A sound's mixdown (how its channels fold down to stereo or mono) and its binaural listening (each channel a
/// virtual speaker around you, for headphones). Nothing changes the file: the mixdown is kept as an instruction,
/// the results are rendered copies to listen to and export.
struct SpatialSheet: View {
    let sound: Sound
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var mixdown: Mixdown
    @State private var layout: BinauralLayout
    @State private var check: SpatialRenderer.Check?
    @State private var isChecking = false

    init(sound: Sound) {
        self.sound = sound
        let channels = max(sound.channels ?? 2, 1)
        _mixdown = State(initialValue: AudioPlayer.shared.mixdowns[sound.id].flatMap { $0.channels.count == channels ? $0 : nil }
            ?? .standard(channels: channels))
        _layout = State(initialValue: AudioPlayer.binauralLayout(channels: channels))
    }

    private var channelCount: Int { mixdown.channels.count }

    var body: some View {
        @Bindable var player = player
        VStack(alignment: .leading, spacing: 14) {
            Text("Mixdown and Binaural · \(sound.displayName)").font(.headline).lineLimit(1)

            GroupBox("Mixdown") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Picker("To", selection: $mixdown.target) {
                            Text("Stereo").tag(Mixdown.Target.stereo)
                            Text("Mono").tag(Mixdown.Target.mono)
                        }
                        .pickerStyle(.segmented)
                        .fixedSize()
                        Spacer()
                        Text("Trim").foregroundStyle(.secondary)
                        Stepper(String(format: "%+.1f dB", mixdown.trimDB), value: $mixdown.trimDB, in: -24...12, step: 0.5)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        GridRow {
                            Text("Channel"); Text("Gain"); Text("Mute"); Text("Solo"); Text("Phase"); Text("Goes to")
                        }
                        .font(.caption).foregroundStyle(.secondary)
                        ForEach(0..<channelCount, id: \.self) { index in
                            channelRow(index)
                        }
                    }
                    if mixdown.channels.indices.contains(where: { Mixdown.label($0, of: channelCount) == "LFE" }) {
                        HStack {
                            Toggle("Include the LFE", isOn: $mixdown.includeLFE)
                            Stepper(String(format: "LFE %+.1f dB", mixdown.lfeGainDB), value: $mixdown.lfeGainDB, in: -24...12, step: 0.5)
                                .disabled(!mixdown.includeLFE)
                        }
                    }
                    HStack(spacing: 10) {
                        Button("Check") { runCheck() }
                            .disabled(isChecking)
                        if isChecking { ProgressView().controlSize(.small) }
                        if let check { checkText(check) }
                        Spacer()
                        Button("Standard") {
                            mixdown = .standard(channels: channelCount)
                            check = nil
                        }
                        .help(Text("Back to the usual fold-down (ITU): centre at −3 dB to both sides, surrounds to their side, no LFE"))
                    }
                }
                .padding(6)
            }

            GroupBox("Binaural (for headphones)") {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle("Listen in binaural", isOn: $player.isBinaural)
                        .help(Text("Switch it on and off while the sound plays to compare (A/B). Every sound plays this way while it is on."))
                    Text("Each channel is a speaker at its angle around you (0° ahead, negative to the left), rendered with Apple's HRTF. Made for headphones.")
                        .font(.caption).foregroundStyle(.secondary)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        ForEach(0..<min(layout.azimuths.count, channelCount), id: \.self) { index in
                            GridRow {
                                Text(Mixdown.label(index, of: channelCount)).font(.body.monospaced()).frame(width: 36, alignment: .leading)
                                ResettableSlider(value: $layout.azimuths[index], in: -180...180, step: 5,
                                                 reset: BinauralLayout.standard(channels: channelCount).azimuths[index]).frame(width: 220)
                                Text(String(format: "%+.0f°", layout.azimuths[index])).monospacedDigit().frame(width: 50, alignment: .trailing)
                            }
                        }
                    }
                    HStack {
                        if channelCount > 3 { Toggle("Include the LFE", isOn: $layout.includeLFE) }
                        Spacer()
                        Button("Standard Angles") { layout = .standard(channels: channelCount) }
                        Button("Export Binaural…") {
                            let source = sound.url, current = layout
                            AudioPlayer.setBinauralLayout(current)
                            library.exportRendered("Export Binaural", suggestedName: sound.listName + " (binaural).wav") {
                                try await SpatialRenderer.renderBinaural(source: source, layout: current)
                            }
                        }
                    }
                }
                .padding(6)
            }

            HStack {
                Button("Export Mixdown…") {
                    let source = sound.url, current = mixdown
                    library.exportRendered("Export Mixdown", suggestedName: sound.listName + " (mixdown).wav") {
                        try await SpatialRenderer.renderMixdown(source: source, mixdown: current)
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    AudioPlayer.setBinauralLayout(layout)
                    library.setMixdown(mixdown == .standard(channels: channelCount) ? nil : mixdown, for: sound)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .help(Text("Keeps the mixdown for this sound (the player uses it) and the speaker angles for every file with \(channelCount) channels"))
            }
        }
        .padding()
        .frame(width: 640)
        .onChange(of: mixdown) { check = nil }
    }

    private func channelRow(_ index: Int) -> some View {
        GridRow {
            Text(Mixdown.label(index, of: channelCount)).font(.body.monospaced()).frame(width: 36, alignment: .leading)
            Stepper(String(format: "%+.1f dB", mixdown.channels[index].gainDB), value: $mixdown.channels[index].gainDB, in: -48...12, step: 0.5)
                .frame(width: 130, alignment: .leading)
            Toggle("", isOn: $mixdown.channels[index].muted).labelsHidden()
            Toggle("", isOn: $mixdown.channels[index].solo).labelsHidden()
            Toggle("Ø", isOn: $mixdown.channels[index].inverted).toggleStyle(.button).controlSize(.small)
                .help(Text("Invert the phase"))
            Picker("", selection: $mixdown.channels[index].destination) {
                ForEach(Mixdown.Destination.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden()
            .fixedSize()
            .disabled(mixdown.target == .mono)
        }
    }

    private func checkText(_ check: SpatialRenderer.Check) -> some View {
        HStack(spacing: 10) {
            Text(check.loudness.map { String(format: "%.1f LUFS", $0) } ?? "– LUFS")
            Text(String(format: String(localized: "peak %.1f dB"), check.peak)).foregroundStyle(check.peak > -0.1 ? Color.red : Color.primary)
            if mixdown.target == .stereo {
                Text(String(format: String(localized: "correlation %+.2f"), check.correlation)).foregroundStyle(check.correlation < 0 ? Color.orange : Color.primary)
                Text(String(format: String(localized: "in mono %+.1f dB"), check.monoLoss)).foregroundStyle(check.monoLoss < -6 ? Color.orange : Color.primary)
                    .help(Text("How much quieter it gets summed to mono: about −3 dB is normal, much more means the sides cancel each other"))
            }
        }
        .font(.caption.monospacedDigit())
    }

    private func runCheck() {
        isChecking = true
        let source = sound.url, current = mixdown
        Task {
            defer { isChecking = false }
            guard let rendered = try? await SpatialRenderer.renderMixdown(source: source, mixdown: current) else { return }
            check = await SpatialRenderer.check(rendered)
        }
    }
}
