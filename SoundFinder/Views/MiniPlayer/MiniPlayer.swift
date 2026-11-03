import AppKit
import Observation
import SwiftUI

/// The mini player: a small window of its own, next to the main one, floating above other windows and on
/// every Space. It plays through the same player as the main window and shows the same sound (the one
/// selected there, or the one playing). It can grow into the large player, full screen, and back. It is not
/// reopened at launch.
@Observable
final class MiniPlayer {
    static let shared = MiniPlayer()
    static let size = NSSize(width: 460, height: 132)

    /// Small or large, it is open.
    var isOpen: Bool { isSmallOpen || isLarge }
    private(set) var isSmallOpen = false
    private(set) var isLarge = false
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var largeWindow: NSWindow?
    @ObservationIgnored private var closeObserver: NSObjectProtocol?
    @ObservationIgnored private var largeCloseObserver: NSObjectProtocol?

    func toggle() {
        if isOpen { close() } else { open() }
    }

    func open() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        isSmallOpen = true
    }

    func close() {
        panel?.close()
        largeWindow?.close()
    }

    /// From the small window to the large player, full screen.
    func expand() {
        panel?.close()
        let window = largeWindow ?? makeLargeWindow()
        largeWindow = window
        window.makeKeyAndOrderFront(nil)
        isLarge = true
        if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
    }

    /// Back to the small window.
    func shrink() {
        guard let window = largeWindow else { return open() }
        if window.styleMask.contains(.fullScreen) {
            // leave full screen first, then swap windows
            var observer: NSObjectProtocol?
            observer = NotificationCenter.default.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if let observer { NotificationCenter.default.removeObserver(observer) }
                    window.close()
                    self?.open()
                }
            }
            window.toggleFullScreen(nil)
        } else {
            window.close()
            open()
        }
    }

    /// The library window (not the large player).
    var mainWindow: NSWindow? {
        NSApp.windows.first { $0.canBecomeMain && !($0 is NSPanel) && $0 !== largeWindow }
    }

    private func makeLargeWindow() -> NSWindow {
        let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let window = NSWindow(
            contentRect: visible.insetBy(dx: visible.width * 0.08, dy: visible.height * 0.08),
            styleMask: [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.title = String(localized: "Player")
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.contentView = NSHostingView(rootView: LargePlayerView())
        largeCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isLarge = false }
        }
        return window
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "Mini Player"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: MiniPlayerView())
        // Where it was left; the first time, at the bottom right of the screen.
        if !panel.setFrameUsingName("MiniPlayer") {
            let visible = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            panel.setFrameOrigin(NSPoint(x: visible.maxX - Self.size.width - 24, y: visible.minY + 24))
        }
        panel.setFrameAutosaveName("MiniPlayer")
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isSmallOpen = false }
        }
        return panel
    }
}

/// Title, previous / play / next, a small waveform to see and set the position, the time, and the master.
struct MiniPlayerView: View {
    @Environment(\.library) private var library
    @Environment(\.player) private var player

    /// The sound selected in the main window, else the one loaded in the player.
    private var sound: Sound? {
        library.focusedSoundID.flatMap { library.sound(withID: $0) }
            ?? player.currentID.flatMap { library.sound(withID: $0) }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(sound?.displayName ?? String(localized: "No sound selected"))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(sound == nil ? .secondary : .primary)
                Spacer(minLength: 8)
                Button {
                    MiniPlayer.shared.expand()
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.borderless)
                .help(Text("Large player, full screen"))
                .accessibilityLabel(Text("Large player, full screen"))
                Button {
                    NSApp.activate()
                    MiniPlayer.shared.mainWindow?.makeKeyAndOrderFront(nil)
                } label: {
                    Image(systemName: "macwindow")
                }
                .buttonStyle(.borderless)
                .help(Text("Show the main window"))
                .accessibilityLabel(Text("Show the main window"))
            }
            .padding(.leading, 64)   // the window buttons

            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Button { step(-1) } label: { Image(systemName: "backward.fill") }
                        .help(Text("Previous sound in the list"))
                        .accessibilityLabel(Text("Previous sound in the list"))
                    Button {
                        if let sound { player.toggle(sound) }
                    } label: {
                        Image(systemName: sound.map { player.isPlaying($0) } == true ? "pause.fill" : "play.fill")
                            .font(.title2)
                            .frame(width: 26)
                    }
                    .help(Text("Play / Pause (Space)"))
                    .accessibilityLabel(Text("Play / Pause"))
                    .disabled(sound == nil || sound?.missing == true)
                    Button { step(1) } label: { Image(systemName: "forward.fill") }
                        .help(Text("Next sound in the list"))
                        .accessibilityLabel(Text("Next sound in the list"))
                }
                .buttonStyle(.borderless)
                MiniWaveform(sound: sound)
                    .frame(height: 34)
            }

            HStack {
                TimelineView(.animation(minimumInterval: 1.0 / 10.0, paused: !player.isPlaying)) { _ in
                    Text(timeText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer()
                MasterStrip(compact: true)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .padding(.bottom, 10)
        .frame(width: MiniPlayer.size.width, height: MiniPlayer.size.height)
        .focusable()
        .focusEffectDisabled()
        .onPlayPauseKey {
            guard let sound else { return .ignored }
            player.toggle(sound)
            return .handled
        }
    }

    private var timeText: String {
        guard let sound else { return "–" }
        let position = player.currentID == sound.id ? player.currentTime : 0
        return "\(TimeText.clock(position)) / \(TimeText.clock(sound.duration ?? 0))"
    }

    /// The previous or next sound of the main window's list (in the order it shows): selected there, and
    /// played if something was playing.
    private func step(_ offset: Int) {
        let wasPlaying = player.isPlaying
        guard let next = library.stepSelection?(sound?.id, offset) else { return }
        if wasPlaying { player.play(next) }
    }
}

/// The sound's overview (left channel above the line, right below), the part already played in the accent
/// colour. A click moves the cursor there; it plays on from there only if it was playing.
private struct MiniWaveform: View {
    let sound: Sound?
    @Environment(\.player) private var player
    @State private var peaks: PreviewPeaks?

    var body: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying)) { _ in
                Canvas { context, size in draw(in: &context, size: size) }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let sound, let duration = sound.duration, duration > 0, geometry.size.width > 0 else { return }
                player.cue(sound, at: Double(location.x / geometry.size.width) * duration)
            }
        }
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.08)))
        .task(id: sound?.id) { await load() }
    }

    private var fraction: Double {
        guard let sound, player.currentID == sound.id, let duration = sound.duration, duration > 0 else { return 0 }
        return min(max(player.currentTime / duration, 0), 1)
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        guard let peaks, peaks.bucketCount > 0, size.width > 1 else { return }
        let columns = Int(size.width)
        let middle = size.height / 2
        let playedX = size.width * fraction
        var played = Path(), rest = Path()
        let channels = min(peaks.channelCount, 2)
        for column in 0..<columns {
            let first = column * peaks.bucketCount / columns
            let last = max(first + 1, (column + 1) * peaks.bucketCount / columns)
            let x = CGFloat(column) + 0.5
            for channel in 0..<channels {
                var level: Float = 0
                for index in first..<min(last, peaks.bucketCount) {
                    level = max(level, abs(peaks.minimums[channel][index]), abs(peaks.maximums[channel][index]))
                }
                let height = max(CGFloat(level) * (middle - 1), 0.5)
                // Mono: around the line; stereo: left up, right down.
                let top = channels == 1 || channel == 0 ? middle - height : middle
                let bottom = channels == 1 || channel == 1 ? middle + height : middle
                if x <= playedX {
                    played.move(to: CGPoint(x: x, y: top)); played.addLine(to: CGPoint(x: x, y: bottom))
                } else {
                    rest.move(to: CGPoint(x: x, y: top)); rest.addLine(to: CGPoint(x: x, y: bottom))
                }
            }
        }
        context.stroke(rest, with: .color(.secondary.opacity(0.6)), lineWidth: 1)
        context.stroke(played, with: .color(.accentColor), lineWidth: 1)
        if let sound, player.currentID == sound.id {
            context.fill(Path(CGRect(x: playedX - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.primary))
        }
    }

    /// The overview kept on disk; when there is none yet, read from the file and kept for next time.
    private func load() async {
        peaks = nil
        guard let sound, !sound.missing else { return }
        let key = PreviewCache.key(for: sound)
        if let stored = await ThumbnailStore.shared.load(key) {
            peaks = stored
            return
        }
        guard let data = await WaveformLoader.load(url: sound.url), !Task.isCancelled else { return }
        let made = PreviewPeaks(data)
        peaks = made
        ThumbnailStore.shared.forget(key)
        Task.detached(priority: .utility) { PreviewCache.store(made, key: key) }
    }
}

/// The old dock mode turned the main window into a strip along the bottom of the screen and remembered its
/// size before. A window left that way gets its size back once; the keys are then removed.
enum LegacyDockFrame {
    static func restore() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: Prefs.dockMode) != nil || defaults.object(forKey: Prefs.windowFrameBeforeDock) != nil else { return }
        let wasDocked = defaults.bool(forKey: Prefs.dockMode)
        let saved = defaults.string(forKey: Prefs.windowFrameBeforeDock).map(NSRectFromString)
        defaults.removeObject(forKey: Prefs.dockMode)
        defaults.removeObject(forKey: Prefs.windowFrameBeforeDock)
        guard wasDocked, let window = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) else { return }
        window.level = .normal
        window.collectionBehavior.remove(.canJoinAllSpaces)
        let visible = (window.screen ?? NSScreen.main ?? NSScreen.screens[0]).visibleFrame
        let frame = saved.flatMap { $0.width >= 1000 && $0.height >= 640 ? $0 : nil }
            ?? NSRect(x: visible.midX - 640, y: visible.midY - 400, width: min(1280, visible.width), height: min(800, visible.height))
        window.setFrame(frame, display: true)
    }
}
