import SwiftUI

/// The mini player grown large, full screen: the sound's name, a big waveform or spectrogram (drawn as finely as
/// the screen allows), big transport and time, the mix and the master. Everything else stays in the main window.
struct LargePlayerView: View {
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @State private var display = PlayerDisplay(persists: false, highResolution: true)

    /// The sound selected in the main window, else the one loaded in the player.
    private var sound: Sound? {
        library.focusedSoundID.flatMap { library.sound(withID: $0) } ?? player.currentID.flatMap { library.sound(withID: $0) }
    }

    private struct LoadKey: Hashable { var soundID: Int64?; var edit: Int }
    private struct DetailKey: Hashable { var url: URL?; var zoom: Double; var start: Double; var width: Double; var version: Int }
    private struct SpectrogramKey: Hashable {
        var url: URL?; var mode: DisplayMode; var zoom: Double; var start: Double; var width: Double; var channels: [Int]
        var settings: SpectrogramSettings
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text(sound?.displayName ?? String(localized: "No sound selected"))
                    .font(.system(size: 30, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if let sound { Text(sound.kindTitle).font(.title3).foregroundStyle(.secondary) }
            }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    WaveformSurface(display: display, player: player, sound: sound, placeholder: placeholder)
                    HorizontalZoomBar()
                }
                Divider()
                VerticalZoomBar()
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.25)))
            controls
        }
        .padding(28)
        .frame(minWidth: 800, minHeight: 500)
        .environment(\.display, display)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) {
            guard let sound else { return .ignored }
            player.toggle(sound)
            return .handled
        }
        .task {
            // the finest analysis to begin with; it can be changed in the spectrogram settings
            display.spectrogramSettings.fftSize = 4096
            if display.mix == 0 { display.mix = 0.5 }
        }
        .task(id: LoadKey(soundID: sound?.id, edit: library.editRevision)) { await reload() }
        .task(id: DetailKey(
            url: display.signalURL, zoom: display.zoom, start: display.viewStart,
            width: display.surfaceWidth, version: display.waveform == nil ? 0 : 1)) { await display.loadDetailIfNeeded() }
        .task(id: SpectrogramKey(
            url: display.signalURL, mode: display.mode, zoom: display.zoom, start: display.viewStart,
            width: display.surfaceWidth, channels: display.visibleChannels, settings: display.spectrogramSettings)) {
            await display.loadSpectrogramIfNeeded()
        }
    }

    private var placeholder: String {
        guard let sound else { return String(localized: "Select a sound to see its waveform") }
        if sound.missing { return String(localized: "File missing") }
        return display.isLoading ? String(localized: "Loading…") : String(localized: "Waveform not available")
    }

    private var controls: some View {
        HStack(spacing: 22) {
            HStack(spacing: 18) {
                Button { step(-1) } label: { Image(systemName: "backward.fill") }
                    .help(Text("Previous sound in the list"))
                Button {
                    if let sound { player.toggle(sound) }
                } label: {
                    Image(systemName: sound.map { player.isPlaying($0) } == true ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 52))
                }
                .help(Text("Play / Pause (Space)"))
                .disabled(sound == nil || sound?.missing == true)
                Button { step(1) } label: { Image(systemName: "forward.fill") }
                    .help(Text("Next sound in the list"))
                Button { player.stop() } label: { Image(systemName: "stop.fill") }
                    .help(Text("Stop"))
                    .disabled(player.currentID == nil)
                Toggle(isOn: Binding(get: { player.isLooping }, set: { player.isLooping = $0 })) {
                    Image(systemName: "repeat")
                }
                .toggleStyle(.button)
                .help(Text("Loop the sound, or the selected section"))
            }
            .font(.title)
            .buttonStyle(.borderless)

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying)) { _ in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(TimeText.clock(sound.map { player.currentID == $0.id ? player.currentTime : 0 } ?? 0))
                        .font(.system(size: 34, weight: .semibold, design: .monospaced))
                    Text(TimeText.clock(sound?.duration ?? 0))
                        .font(.system(size: 20, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                }
            }
            Spacer()
            MixControl(width: 110)
            MasterStrip()
            Button {
                MiniPlayer.shared.shrink()
            } label: {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
            }
            .buttonStyle(.borderless)
            .help(Text("Back to the mini player"))
        }
    }

    /// The previous or next sound of the main window's list: selected there, and played if something was playing.
    private func step(_ offset: Int) {
        let wasPlaying = player.isPlaying
        guard let next = library.stepSelection?(sound?.id, offset) else { return }
        if wasPlaying { player.play(next) }
    }

    private func reload() async {
        guard let sound, !sound.missing else {
            display.clear()
            return
        }
        var url = sound.url
        if let recipe = player.edits[sound.id], let edited = try? await SpatialRenderer.renderEdit(source: sound.url, recipe: recipe) {
            url = edited
        }
        guard !Task.isCancelled else { return }
        display.prepare(soundID: sound.id, url: url)
        _ = await display.loadWaveform(url: url, previewKey: url == sound.url ? PreviewCache.key(for: sound) : nil)
    }
}
