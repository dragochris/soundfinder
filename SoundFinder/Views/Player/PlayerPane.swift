import AppKit
import SwiftUI

/// The player under the sound list: waveform/spectrogram with section selection and its zooms beside it
/// (horizontal at the bottom right, vertical on the right), readout, and one row with the transport, speed and
/// options on the left and the master on the right. Effects get the listening options (Normalize, Match, Mono,
/// Reverse, Binaural); music gets Mono, Stems, Tempo & Key, Trim and the loudness window instead.
struct PlayerPane: View {
    let sound: Sound?
    @Environment(\.player) private var player
    @Environment(\.display) private var display
    @Environment(\.library) private var library

    /// Reverse is the one edit that needs a rendered copy; Normalize and Mono are live.
    @State private var reversed = false
    @State private var exportURL: URL?
    @State private var isPreparingExport = false
    @State private var message: String?

    private struct LoadKey: Hashable { var soundID: Int64?; var missing: Bool; var reversed: Bool; var edit: Int }
    private struct DetailKey: Hashable { var url: URL?; var zoom: Double; var start: Double; var width: Double; var version: Int }
    private struct SpectrogramKey: Hashable {
        var url: URL?; var mode: DisplayMode; var zoom: Double; var start: Double; var width: Double; var channels: [Int]
        var settings: SpectrogramSettings
    }
    private struct ExportKey: Hashable {
        var soundID: Int64?; var reversed: Bool; var normalized: Bool; var mono: Bool; var gain: Double
        var selection: ClosedRange<Double>?
        var edit: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    WaveformSurface(display: display, player: player, sound: sound, placeholder: placeholder)
                        .frame(minHeight: 60)
                    HorizontalZoomBar()
                }
                Divider()
                VerticalZoomBar()
            }
            Divider()
            infoRow
            controlsRow
        }
        .background(.background.secondary)
        .onChange(of: sound?.id) {
            reversed = false
            message = nil
            player.clearOverrides()
        }
        .onChange(of: player.normalizes) { updateDisplayGain() }
        .onChange(of: player.listeningGain) { updateDisplayGain() }
        .onChange(of: player.peak) { updateDisplayGain() }
        .task(id: LoadKey(soundID: sound?.id, missing: sound?.missing ?? false, reversed: reversed, edit: library.editRevision)) { await reload() }
        .task(id: DetailKey(
            url: display.signalURL, zoom: display.zoom, start: display.viewStart,
            width: display.surfaceWidth, version: display.waveform == nil ? 0 : 1)) { await display.loadDetailIfNeeded() }
        .task(id: SpectrogramKey(
            url: display.signalURL, mode: display.mode, zoom: display.zoom, start: display.viewStart,
            width: display.surfaceWidth, channels: display.visibleChannels, settings: display.spectrogramSettings)) {
            await display.loadSpectrogramIfNeeded()
        }
        .task(id: ExportKey(
            soundID: sound?.id, reversed: reversed, normalized: player.normalizes, mono: player.isMono,
            gain: player.matchesLoudness && player.currentID == sound?.id ? player.listeningGain ?? 0 : 0,
            selection: player.currentID == sound?.id ? player.selection : nil, edit: library.editRevision)) { await prepareExport() }
    }

    private var isMusic: Bool { sound?.kind == .music }

    private var placeholder: String {
        guard let sound else { return String(localized: "Select a sound to see its waveform") }
        if sound.missing { return String(localized: "File missing") }
        return display.isLoading ? String(localized: "Loading…") : String(localized: "Waveform not available")
    }

    // MARK: - Rows

    private var infoRow: some View {
        HStack(spacing: 12) {
            if let sound {
                TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying)) { _ in
                    HStack(spacing: 10) {
                        Text(TimeText.clock(player.currentID == sound.id ? player.currentTime : 0))
                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                        Text(TimeText.clock(sound.duration ?? display.duration))
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(AudioFormatText.compact(sampleRate: sound.sampleRate, bitDepth: sound.bitDepth))
                    .font(.system(.callout, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .help(Text(sound.sampleFormat))
                Text(sound.channelLabel).font(.callout).foregroundStyle(.secondary)
                    .help(Text(sound.channelDetail))
                if isMusic { CoverArt(sound: sound) }
                Text(sound.displayName).font(.callout).lineLimit(1).truncationMode(.middle)
                if !sound.artist.isEmpty {
                    Text(sound.artist).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                if !isMusic { TempoKeyButton(sound: sound) }
                Button {
                    library.editingSound = sound
                } label: {
                    Label(player.edits[sound.id] == nil ? "Edit" : "Edited", systemImage: "scissors")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
                .foregroundStyle(player.edits[sound.id] == nil ? Color.secondary : Color.accentColor)
                .help(Text(player.edits[sound.id].map { String(localized: "Edited: \($0.summary.lowercased()). Click to change it.") }
                           ?? String(localized: "Trim, fades, gain, normalize: kept as an edit, the file is not changed")))
                if player.isPreparing {
                    ProgressView().controlSize(.mini)
                    Text("Preparing stereo copy…").font(.caption).foregroundStyle(.secondary)
                }
                if let message {
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(1)
                }
                selectionText
            } else {
                Text(" ").font(.callout)
            }
            Spacer(minLength: 8)
            ChannelChips()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    MixControl()
                    ExportControls(exportURL: exportURL, isPreparing: isPreparingExport, soundID: sound?.id)
                }
                HStack(spacing: 8) {
                    MixControl(width: 50)
                    ExportControls(exportURL: exportURL, isPreparing: isPreparingExport, soundID: sound?.id)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    @ViewBuilder private var selectionText: some View {
        if player.currentID == sound?.id, let selection = player.selection {
            Text("\(TimeText.clock(selection.lowerBound)) – \(TimeText.clock(selection.upperBound))  (\(TimeText.length(selection.upperBound - selection.lowerBound)))")
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.accentColor)
        }
    }

    private var controlsRow: some View {
        ViewThatFits(in: .horizontal) {
            controls(full: true)
            controls(full: false)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    /// The control line: transport, speed and listening options on the left, the master on the right. The
    /// narrow variant drops the button titles so it fits a small window.
    private func controls(full: Bool) -> some View {
        HStack(spacing: full ? 12 : 8) {
            TransportButtons(sound: sound, compact: !full)
            SpeedMenu()
            TempoSyncMenu(sound: sound)
            Divider().frame(height: 16)
            if isMusic, let sound {
                MusicTools(sound: sound, iconOnly: !full)
            } else {
                effectOptions(full: full)
            }
            Spacer(minLength: 8)
            MasterStrip()
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func effectOptions(full: Bool) -> some View {
        HStack(spacing: 6) {
            ListeningToggles(iconOnly: !full)
            Toggle(isOn: $reversed) {
                Label("Reverse", systemImage: "arrow.left.arrow.right")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: !full))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .disabled(sound == nil || sound?.missing == true)
            .help(Text("Play and send the sound backwards"))
            Toggle(isOn: Binding(get: { player.isBinaural }, set: { player.isBinaural = $0 })) {
                Label("Binaural", systemImage: "headphones")
                    .labelStyle(OptionalTitleLabelStyle(iconOnly: !full))
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help(Text("Listen in binaural, for headphones (switch to compare). Speaker angles and the mixdown: right-click a sound ▸ Mixdown and Binaural…"))
        }
    }

    // MARK: - Loading

    private func updateDisplayGain() {
        guard AudioPlayer.takesEffectOptions(sound) else {
            display.displayGain = 1
            return
        }
        if player.matchesLoudness {
            let gain = player.currentID == sound?.id ? player.listeningGain ?? 0 : 0
            display.displayGain = pow(10, gain / 20)
            return
        }
        display.displayGain = player.normalizes
            ? Double(pow(10, AudioPlayer.normalizationGain(peak: player.currentID == sound?.id ? player.peak : display.waveform?.peak) / 20))
            : 1
    }

    private func reload() async {
        guard let sound, !sound.missing else {
            display.clear()
            return
        }
        // an edited sound is shown and played as edited
        var url = sound.url
        if let recipe = player.edits[sound.id] {
            do {
                url = try await SpatialRenderer.renderEdit(source: sound.url, recipe: recipe)
            } catch is CancellationError {
                return
            } catch {
                message = error.localizedDescription
            }
            guard !Task.isCancelled else { return }
        }
        if reversed {
            let base = url
            let destination = ProcessedFiles.destination(source: base, options: EditOptions(reversed: true), region: nil)
            do {
                if !FileManager.default.fileExists(atPath: destination.path) {
                    try await AudioProcessor.render(source: base, options: EditOptions(reversed: true), region: nil, to: destination)
                }
                guard !Task.isCancelled else { return }
                url = destination
                player.setOverride(destination, for: sound.id)
            } catch is CancellationError {
                return
            } catch {
                message = error.localizedDescription
                reversed = false
                return
            }
        } else {
            player.setOverride(nil, for: sound.id)
        }
        display.prepare(soundID: sound.id, url: url)
        let original = url == sound.url
        if let data = await display.loadWaveform(url: url, previewKey: original ? PreviewCache.key(for: sound) : nil) {
            player.setPeak(data.peak, for: sound.id)
            updateDisplayGain()
        }
    }

    /// The file that dragging or "Open in" hands over: the original when nothing is edited or
    /// selected, otherwise a rendered copy with the listening options and the selection applied.
    private func prepareExport() async {
        guard let sound, !sound.missing else {
            exportURL = nil
            isPreparingExport = false
            return
        }
        let effects = AudioPlayer.takesEffectOptions(sound)
        var options = EditOptions(reversed: reversed && effects, normalized: player.normalizes && effects, mono: player.isMono)
        if effects, player.matchesLoudness, player.currentID == sound.id { options.gainDB = ((player.listeningGain ?? 0) * 10).rounded() / 10 }
        let selection = player.currentID == sound.id ? player.selection : nil
        // what is sent is the sound as edited, with the listening options on top
        var base = sound.url
        if let recipe = player.edits[sound.id] {
            guard let edited = try? await SpatialRenderer.renderEdit(source: sound.url, recipe: recipe) else { return }
            base = edited
        }
        if options.isDefault && selection == nil {
            exportURL = base
            isPreparingExport = false
            return
        }
        exportURL = nil
        isPreparingExport = true
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled else { return }
        let destination = ProcessedFiles.destination(source: base, options: options, region: selection)
        if FileManager.default.fileExists(atPath: destination.path) {
            exportURL = destination
            isPreparingExport = false
            return
        }
        do {
            try await AudioProcessor.render(source: base, options: options, region: selection, to: destination)
            guard !Task.isCancelled else { return }
            exportURL = destination
            isPreparingExport = false
        } catch is CancellationError {
            return
        } catch {
            message = error.localizedDescription
            isPreparingExport = false
        }
    }
}
