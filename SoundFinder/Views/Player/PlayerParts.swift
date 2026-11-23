import AppKit
import SwiftUI

/// Rewind, play/pause, stop and loop.
struct TransportButtons: View {
    let sound: Sound?
    var compact = false
    @Environment(\.player) private var player

    var body: some View {
        @Bindable var player = player
        HStack(spacing: compact ? 4 : 8) {
            Button {
                player.rewind()
            } label: {
                Image(systemName: "backward.end.fill")
            }
            .help(Text("Back to the start"))
            .accessibilityLabel(Text("Back to the start"))
            .disabled(sound == nil || player.currentID != sound?.id)
            .shortcut(.backToStart)

            Button {
                if let sound { player.toggle(sound) }
            } label: {
                Image(systemName: sound.map { player.isPlaying($0) } == true ? "pause.fill" : "play.fill")
                    .font(compact ? .body : .title3)
                    .frame(width: compact ? 22 : 28)
            }
            .help(Text("Play / Pause (Space)"))
            .accessibilityLabel(Text("Play / Pause"))
            .disabled(sound == nil || sound?.missing == true)

            Button {
                player.stop()
            } label: {
                Image(systemName: "stop.fill")
            }
            .help(Text("Stop"))
            .accessibilityLabel(Text("Stop"))
            .disabled(player.currentID == nil)
            .shortcut(.stop)

            Toggle(isOn: $player.isLooping) {
                Image(systemName: "repeat")
            }
            .toggleStyle(.button)
            .help(Text("Loop the sound, or the selected section"))
            .accessibilityLabel(Text("Loop"))
            .shortcut(.loop)
        }
        .buttonStyle(.borderless)
    }
}

/// Playback speed, with the choice of keeping the pitch.
struct SpeedMenu: View {
    @Environment(\.player) private var player
    private let rates: [Double] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2, 4]

    var body: some View {
        @Bindable var player = player
        Menu {
            ForEach(rates, id: \.self) { value in
                Button {
                    player.rate = value
                } label: {
                    if player.rate == value { Image(systemName: "checkmark") }
                    Text(Self.text(value))
                }
            }
            Divider()
            Toggle("Keep Pitch", isOn: $player.keepsPitch)
        } label: {
            Label(Self.text(player.rate), systemImage: "speedometer")
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .help(Text("Playback speed"))
    }

    static func text(_ rate: Double) -> String {
        rate == rate.rounded() ? "\(Int(rate))×" : String(format: "%g×", rate)
    }
}

/// Following the DAW's tempo, from the Bridge plug-in or MIDI clock, and what it is now. The label shows
/// the project's tempo while it is followed.
struct TempoSyncMenu: View {
    let sound: Sound?
    @Environment(\.player) private var player
    @State private var sync = DAWSync.shared

    private var label: String {
        guard player.syncsTempo else { return String(localized: "Sync") }
        guard let bpm = sync.bpm else { return String(localized: "No tempo") }
        return String(format: String(localized: "%g BPM"), bpm)
    }

    var body: some View {
        @Bindable var player = player
        @Bindable var sync = sync
        Menu {
            Toggle("Follow the DAW's Tempo", isOn: $player.syncsTempo)
            Divider()
            Picker("Tempo from", selection: $sync.source) {
                Text("SoundFinder Bridge").tag(DAWSync.Source.bridge)
                Text("MIDI Clock").tag(DAWSync.Source.midiClock)
                Divider()
                Text("Off").tag(DAWSync.Source.off)
            }
            .pickerStyle(.inline)
            Divider()
            Text(status)
            if sync.source == .bridge {
                Text("Put the SoundFinder Bridge plug-in on a track of your DAW.")
            }
            if sync.source == .midiClock {
                Text("Send MIDI clock from the DAW to “SoundFinder” (or to an IAC bus).")
            }
            if let sound, sound.music?.bpm == nil {
                Text("This sound has no known tempo (Full analysis finds it for Music).")
            }
        } label: {
            Label(label, systemImage: "metronome")
        }
        .menuStyle(.button)
        .controlSize(.small)
        .fixedSize()
        .tint(player.syncsTempo && sync.bpm != nil ? .accentColor : nil)
        .help(Text("Preview in time with the DAW: a sound with a known tempo is stretched to the project's, keeping its pitch, and starts on the next bar while the DAW plays"))
    }

    private var status: String {
        switch sync.source {
        case .off: return String(localized: "No tempo source")
        case .bridge: return sync.bpm.map { String(format: String(localized: "Bridge at %.1f BPM%@"), $0, sync.isPlaying ? String(localized: ", playing") : "") } ?? String(localized: "No Bridge plug-in playing")
        case .midiClock: return sync.bpm.map { String(format: String(localized: "Clock at %.1f BPM%@"), $0, sync.isPlaying ? String(localized: ", playing") : "") } ?? String(localized: "No clock coming in")
        }
    }
}

/// Normalize, Match Loudness and Mono: they act on what you hear and on what you send out.
struct ListeningToggles: View {
    var iconOnly = false
    @Environment(\.player) private var player

    var body: some View {
        @Bindable var player = player
        HStack(spacing: 6) {
            Toggle(isOn: $player.normalizes) {
                Label("Normalize", systemImage: "waveform.path.ecg")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: iconOnly))
            }
            .help(Text("Play every sound at the same peak level (−1 dBFS)"))
            Toggle(isOn: $player.matchesLoudness) {
                Label(matchTitle, systemImage: "speaker.wave.2.bubble")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: iconOnly))
            }
            .help(Text("Play every sound at the same loudness (\(Int(player.loudnessTarget)) LUFS, true peaks under −1 dBTP). The level is set in Settings."))
            Toggle(isOn: $player.isMono) {
                Label("Mono", systemImage: "circle.lefthalf.filled")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: iconOnly))
            }
            .help(Text("Listen to left and right mixed together"))
        }
        .toggleStyle(.button)
        .controlSize(.small)
    }
}

extension ListeningToggles {
    /// "Match", or the gain applied while it is on ("Match +4.2 dB", "Match…" while measuring).
    fileprivate var matchTitle: String {
        guard player.matchesLoudness, player.currentID != nil else { return "Match" }
        guard let gain = player.listeningGain else { return "Match…" }
        return String(format: "Match %+.1f dB", gain)
    }
}

/// A label that can drop its title (for the dock strip).
struct OptionalTitleLabelStyle: LabelStyle {
    let iconOnly: Bool

    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            Label(configuration)
        }
    }
}

/// The waveform–spectrogram mix: only the waveform at the left end, only the spectrogram at the right,
/// both in the middle; and the spectrogram's settings in a popup.
struct MixControl: View {
    var width: CGFloat = 70
    @Environment(\.display) private var display
    @State private var isShowingSettings = false

    var body: some View {
        @Bindable var display = display
        HStack(spacing: 4) {
            Button { display.mix = 0 } label: { Image(systemName: "waveform") }
                .help(Text("Waveform only"))
                .accessibilityLabel(Text("Waveform only"))
            ResettableSlider(value: Binding(get: { display.mix }, set: { display.mix = MixControl.snapped($0) }), in: 0...1, reset: 0)
                .frame(width: width)
                .help(Text("Waveform and spectrogram: both in the middle, one alone at each end"))
            Button { display.mix = 1 } label: { Image(systemName: "chart.bar.xaxis") }
                .help(Text("Spectrogram only"))
                .accessibilityLabel(Text("Spectrogram only"))
            Button { isShowingSettings.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                .help(Text("Spectrogram settings"))
                .accessibilityLabel(Text("Spectrogram settings"))
                .popover(isPresented: $isShowingSettings, arrowEdge: .bottom) { SpectrogramSettingsView() }
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .fixedSize()
    }
}

extension MixControl {
    /// The middle (both at once) holds the slider when it passes close by.
    static func snapped(_ value: Double) -> Double { abs(value - 0.5) < 0.05 ? 0.5 : value }
}

/// Scale, colours and analysis quality of the spectrogram.
struct SpectrogramSettingsView: View {
    @Environment(\.display) private var display

    var body: some View {
        @Bindable var display = display
        Form {
            Picker("Scale", selection: $display.spectrogramSettings.logarithmic) {
                Text("Logarithmic").tag(true)
                Text("Linear").tag(false)
            }
            Picker("Colours", selection: $display.spectrogramSettings.palette) {
                ForEach(SpectrogramPalette.allCases) { Text($0.title).tag($0) }
            }
            Picker("Quality", selection: $display.spectrogramSettings.fftSize) {
                ForEach(SpectrogramSettings.fftSizes, id: \.self) { Text(SpectrogramSettings.qualityTitle($0)).tag($0) }
            }
            .help(Text("A larger analysis window is finer in pitch and coarser in time, and takes longer"))
        }
        .padding(14)
        .frame(width: 260)
    }
}

/// Horizontal zoom, in a strip under the waveform at its right end.
struct HorizontalZoomBar: View {
    @Environment(\.display) private var display

    private var horizontal: Binding<Double> {
        Binding(
            get: { log2(display.zoom) / max(log2(display.maxZoom), 0.001) },
            set: { display.setZoom(pow(2, $0 * log2(display.maxZoom))) })
    }

    var body: some View {
        HStack(spacing: 6) {
            Spacer()
            Button { display.zoomOut() } label: { Image(systemName: "minus.magnifyingglass") }
                .disabled(display.zoom <= 1)
                .shortcut(.zoomOut)
                .help(Text("Zoom out"))
                .accessibilityLabel(Text("Zoom out"))
            ResettableSlider(value: horizontal, in: 0...1, reset: 0)
                .frame(width: 110)
                .disabled(display.duration <= 0)
                .help(Text("Horizontal zoom"))
                .accessibilityLabel(Text("Horizontal zoom"))
            Button { display.zoomIn() } label: { Image(systemName: "plus.magnifyingglass") }
                .disabled(display.zoom >= display.maxZoom)
                .shortcut(.zoomIn)
                .help(Text("Zoom in"))
                .accessibilityLabel(Text("Zoom in"))
            Button("Fit") { display.fit() }
                .disabled(display.zoom <= 1)
                .shortcut(.zoomFit)
        }
        .controlSize(.mini)
        .buttonStyle(.borderless)
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(.background.secondary)
    }
}

/// Vertical zoom, standing along the right side of the waveform. Zoomed in, the channels get a lane each.
struct VerticalZoomBar: View {
    @Environment(\.display) private var display

    private var vertical: Binding<Double> {
        Binding(
            get: { log2(display.amplitude) / 6 },
            set: { display.amplitude = pow(2, $0 * 6) })
    }

    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "arrow.up.and.down").foregroundStyle(.secondary).font(.caption2)
                .padding(.top, 24)
            GeometryReader { geometry in
                ResettableSlider(value: vertical, in: 0...1, reset: 0)
                    .controlSize(.mini)
                    .frame(width: max(geometry.size.height, 10))
                    .rotationEffect(.degrees(-90))
                    .accessibilityLabel(Text("Vertical zoom"))
                    .frame(width: geometry.size.width, height: geometry.size.height)
            }
            .disabled(display.mode == .spectrogram || display.duration <= 0)
            Button { display.amplitude = 1 } label: { Image(systemName: "arrow.counterclockwise") }
                .buttonStyle(.borderless)
                .controlSize(.mini)
                .disabled(display.amplitude <= 1)
                .help(Text("Reset vertical zoom"))
                .accessibilityLabel(Text("Reset vertical zoom"))
                .padding(.bottom, 4)
        }
        .frame(width: 22)
        .help(Text("Vertical zoom: zoomed in, each channel has its own lane"))
        .background(.background.secondary)
    }
}

/// The options for music in the player: Mono, stems, tempo and key, trim.
struct MusicTools: View {
    let sound: Sound
    var iconOnly = false
    @Environment(\.player) private var player
    @Environment(\.library) private var library
    @Environment(\.openWindow) private var openWindow
    @State private var isTrimming = false

    var body: some View {
        @Bindable var player = player
        HStack(spacing: 6) {
            Toggle(isOn: $player.isMono) {
                Label("Mono", systemImage: "circle.lefthalf.filled")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: iconOnly))
            }
            .toggleStyle(.button)
            .help(Text("Listen to left and right mixed together"))
            Button {
                library.stemsSound = sound
            } label: {
                Label("Stems", systemImage: "square.3.layers.3d.down.right")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: iconOnly))
            }
            .disabled(sound.missing)
            .help(Text("Separate the sound into vocals, drums, bass and other"))
            TempoKeyButton(sound: sound, bordered: true)
            Button {
                isTrimming.toggle()
            } label: {
                Label("Trim", systemImage: "timeline.selection")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: iconOnly))
            }
            .disabled(sound.missing)
            .tint(player.edits[sound.id]?.isTrimmed == true ? .accentColor : nil)
            .help(Text("Where the sound starts and ends: kept as an edit, the file is not changed"))
            .popover(isPresented: $isTrimming, arrowEdge: .bottom) { TrimEditor(sound: sound) }
            Button {
                openWindow(id: "loudness")
            } label: {
                Label("Loudness", systemImage: "chart.xyaxis.line")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: iconOnly))
            }
            .help(Text("The loudness along the sound, against a target (a window of its own)"))
        }
        .controlSize(.small)
    }
}

/// Start and end of a sound, apart from the other edits (fades, gain), which stay as they are.
struct TrimEditor: View {
    let sound: Sound
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var startText: String
    @State private var endText: String

    init(sound: Sound) {
        self.sound = sound
        let recipe = AudioPlayer.shared.edits[sound.id]
        _startText = State(initialValue: recipe?.start.map { String(format: "%.3f", $0) } ?? "")
        _endText = State(initialValue: recipe?.end.map { String(format: "%.3f", $0) } ?? "")
    }

    private var duration: Double { sound.duration ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Trim").font(.headline)
            HStack {
                Text("Start")
                TextField("0", text: $startText).frame(width: 80).multilineTextAlignment(.trailing)
                Text("s")
                Text("End")
                TextField(String(format: "%.3f", duration), text: $endText).frame(width: 80).multilineTextAlignment(.trailing)
                Text("s")
            }
            HStack {
                Button("Use the Selection") {
                    guard player.currentID == sound.id, let selection = player.selection else { return }
                    // the selection is on what plays now: a trimmed sound starts later than its file
                    let offset = AudioPlayer.shared.edits[sound.id]?.start ?? 0
                    startText = String(format: "%.3f", selection.lowerBound + offset)
                    endText = String(format: "%.3f", selection.upperBound + offset)
                }
                .disabled(player.currentID != sound.id || player.selection == nil)
                Button("No Trim") { save(start: nil, end: nil) }
                    .disabled(AudioPlayer.shared.edits[sound.id]?.isTrimmed != true)
                Spacer()
                Button("Trim") {
                    let start = CollectionRule.number(startText).flatMap { $0 > 0 ? min($0, duration) : nil }
                    let end = CollectionRule.number(endText).flatMap { $0 < duration ? max($0, (start ?? 0) + 0.01) : nil }
                    save(start: start, end: end)
                }
                .keyboardShortcut(.defaultAction)
            }
            Text("Fades, gain and normalizing are in Edit.").font(.caption).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 360)
    }

    private func save(start: Double?, end: Double?) {
        var recipe = AudioPlayer.shared.edits[sound.id] ?? EditRecipe()
        recipe.start = start
        recipe.end = end
        library.setEdit(recipe.isEmpty ? nil : recipe, for: sound)
        dismiss()
    }
}

/// Channel on/off chips ("Channel 1", "Channel 2"…). Hidden for mono sounds.
struct ChannelChips: View {
    @Environment(\.display) private var display

    var body: some View {
        if display.channelCount > 1 {
            HStack(spacing: 4) {
                ForEach(0..<display.channelCount, id: \.self) { channel in
                    let isOn = !display.hiddenChannels.contains(channel)
                    Button {
                        display.toggleChannel(channel)
                    } label: {
                        Text(display.channelCount == 2 ? (channel == 0 ? "Left" : "Right") : "Ch \(channel + 1)")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 2)
                            .foregroundStyle(isOn ? Color.white : Color.secondary)
                            .background(Capsule().fill(isOn ? Color.accentColor : Color.secondary.opacity(0.2)))
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help(Text("Show or hide this channel"))
                }
            }
            .fixedSize()
        }
    }
}

/// "Open in" an audio application: the audio as it is heard (listening options and selection applied).
struct ExportControls: View {
    let exportURL: URL?
    let isPreparing: Bool
    /// The sound it is made from, which counts one use when it is opened elsewhere.
    var soundID: Int64?
    @Environment(\.library) private var library

    var body: some View {
        HStack(spacing: 8) {
            // always there, so the row does not move when a copy is being made
            ProgressView().controlSize(.mini).opacity(isPreparing && exportURL == nil ? 1 : 0)
            Menu {
                if library.dawApps.isEmpty {
                    Text("No audio applications found")
                }
                ForEach(library.dawApps) { app in
                    Button(app.name) {
                        if let exportURL { Task { await library.send([exportURL], to: app, soundIDs: soundID.map { [$0] } ?? []) } }
                    }
                }
                Divider()
                Button("Other Application…") {
                    if let exportURL { Task { await library.sendChoosingApplication([exportURL], soundIDs: soundID.map { [$0] } ?? []) } }
                }
            } label: {
                Label("Open in", systemImage: "arrow.up.forward.app")
            }
            .menuIndicator(.visible)
            .fixedSize()
            .disabled(exportURL == nil)
        }
        .controlSize(.small)
        .buttonStyle(.borderless)
    }
}
