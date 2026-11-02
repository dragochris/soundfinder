import AVFoundation
import CoreGraphics
import Observation

/// What the display draws (from the waveform–spectrogram mix).
enum DisplayMode: String, CaseIterable, Identifiable {
    case waveform, spectrogram, both
    var id: String { rawValue }
}

/// A spectrogram with its picture, made off the main actor.
nonisolated struct RenderedSpectrogram: @unchecked Sendable {
    let data: SpectrogramData
    let image: CGImage
}

extension SpectrogramAnalyzer {
    @concurrent
    static func render(
        url: URL, range: ClosedRange<Double>?, columns: Int, rows: Int, channels: Set<Int>?, settings: SpectrogramSettings
    ) async -> RenderedSpectrogram? {
        guard let data = analyze(url: url, range: range, columns: columns, rows: rows, channels: channels, settings: settings),
              let image = image(from: data, palette: settings.palette) else { return nil }
        return RenderedSpectrogram(data: data, image: image)
    }
}

/// Everything the waveform display shows and how it is zoomed: shared by the player pane, the dock
/// and the display itself. The audio data is loaded here, off the main actor, and replaced
/// whenever the sound, the zoom or the visible part changes.
@Observable
final class PlayerDisplay {
    // MARK: View state

    /// Horizontal zoom: 1 shows the whole sound.
    private(set) var zoom = 1.0
    /// Seconds at the left edge of the display.
    private(set) var viewStart = 0.0
    /// Vertical zoom of the waveform (1 = full scale fits the lane).
    var amplitude = 1.0
    /// Linear gain the waveform is drawn with while Normalize is on, so what you see is what you hear.
    var displayGain = 1.0
    /// 0 shows only the waveform, 1 only the spectrogram; in between both, the spectrogram showing through
    /// more as it grows.
    var mix = 0.0 {
        didSet { if persists { UserDefaults.standard.set(mix, forKey: Prefs.waveformMix) } }
    }
    var mode: DisplayMode { mix <= 0.02 ? .waveform : mix >= 0.98 ? .spectrogram : .both }
    var spectrogramSettings = SpectrogramSettings() {
        didSet {
            guard persists else { return }
            let defaults = UserDefaults.standard
            defaults.set(spectrogramSettings.logarithmic, forKey: Prefs.spectrogramLogarithmic)
            defaults.set(spectrogramSettings.palette.rawValue, forKey: Prefs.spectrogramPalette)
            defaults.set(spectrogramSettings.fftSize, forKey: Prefs.spectrogramFFTSize)
        }
    }
    /// Channels left out of the display (and of the spectrogram).
    var hiddenChannels: Set<Int> = []
    /// Keep the playhead in view while zoomed in.
    var followsPlayhead = true
    /// Width in points of the main display, reported by the view.
    var surfaceWidth = 0.0

    // MARK: Data

    private(set) var soundID: Int64?
    private(set) var signalURL: URL?
    private(set) var waveform: WaveformData?
    private(set) var detail: WaveformData?
    private(set) var spectrogram: RenderedSpectrogram?
    private(set) var isLoading = false
    /// Changes whenever the drawn data changes, so the view knows when to redraw its cache.
    private(set) var dataVersion = 0

    @ObservationIgnored private var cache: [URL: WaveformData] = [:]
    @ObservationIgnored private var cacheOrder: [URL] = []
    @ObservationIgnored private var lastInteraction = Date.distantPast

    /// The player pane's display keeps its mix and spectrogram settings in the preferences; the large player's
    /// has its own, and draws the spectrogram as finely as the screen allows.
    @ObservationIgnored private let persists: Bool
    @ObservationIgnored private let spectrogramRows: Int
    @ObservationIgnored private let maximumColumns: Int

    init(persists: Bool = true, highResolution: Bool = false) {
        self.persists = persists
        spectrogramRows = highResolution ? 512 : 128
        maximumColumns = highResolution ? 4_000 : 1_400
        let defaults = UserDefaults.standard
        if let stored = defaults.object(forKey: Prefs.waveformMix) as? Double {
            mix = stored
        } else {
            // the earlier Waveform / Spectrogram / Both choice
            switch DisplayMode(rawValue: defaults.string(forKey: Prefs.waveformMode) ?? "") {
            case .spectrogram: mix = 1
            case .both: mix = 0.5
            default: mix = 0
            }
        }
        var settings = SpectrogramSettings()
        if let logarithmic = defaults.object(forKey: Prefs.spectrogramLogarithmic) as? Bool { settings.logarithmic = logarithmic }
        settings.palette = SpectrogramPalette(rawValue: defaults.string(forKey: Prefs.spectrogramPalette) ?? "") ?? .heat
        if let size = defaults.object(forKey: Prefs.spectrogramFFTSize) as? Int, SpectrogramSettings.fftSizes.contains(size) {
            settings.fftSize = size
        }
        spectrogramSettings = settings
    }

    var duration: Double { waveform?.duration ?? 0 }
    var channelCount: Int { waveform?.channelCount ?? 0 }
    var viewLength: Double { duration > 0 ? duration / zoom : 0 }
    var viewEnd: Double { viewStart + viewLength }
    /// Zoomed in vertically, each channel is drawn in a lane of its own.
    var separatesChannels: Bool { amplitude > 1.001 }
    var visibleChannels: [Int] { (0..<channelCount).filter { !hiddenChannels.contains($0) } }
    var maxZoom: Double { duration > 0 ? max(1, min(2_000, duration / 0.002)) : 1 }

    // MARK: Zoom and pan

    /// Sets the horizontal zoom, keeping the time under `anchor` (0...1 across the display) where it is.
    func setZoom(_ requested: Double, anchor: Double = 0.5) {
        guard duration > 0 else { return }
        let newZoom = min(max(requested, 1), maxZoom)
        let anchorTime = viewStart + viewLength * anchor
        zoom = newZoom
        viewStart = clampedStart(anchorTime - viewLength * anchor)
        touch()
    }

    func zoomIn(anchor: Double = 0.5) { setZoom(zoom * 1.5, anchor: anchor) }
    func zoomOut(anchor: Double = 0.5) { setZoom(zoom / 1.5, anchor: anchor) }
    func fit() { setZoom(1) }

    /// Zooms so that `range` fills the display.
    func zoom(to range: ClosedRange<Double>) {
        guard duration > 0, range.upperBound > range.lowerBound else { return }
        let length = max(range.upperBound - range.lowerBound, duration / maxZoom)
        zoom = min(max(duration / length, 1), maxZoom)
        viewStart = clampedStart(range.lowerBound)
        touch()
    }

    func setViewStart(_ seconds: Double) {
        viewStart = clampedStart(seconds)
        touch()
    }

    /// Moves the view by a fraction of its width.
    func pan(byFraction fraction: Double) {
        setViewStart(viewStart + viewLength * fraction)
    }

    func clampedStart(_ seconds: Double) -> Double {
        min(max(seconds, 0), max(duration - viewLength, 0))
    }

    func zoomAmplitude(by factor: Double) {
        amplitude = min(max(amplitude * factor, 1), 64)
    }

    func toggleChannel(_ channel: Int) {
        if hiddenChannels.contains(channel) {
            hiddenChannels.remove(channel)
        } else if visibleChannels.count > 1 {
            hiddenChannels.insert(channel)
        }
        dataVersion += 1
    }

    /// The user is moving the view by hand: do not scroll it under their fingers.
    func touch() { lastInteraction = Date() }

    /// While the sound plays and the view is zoomed in, page the view along with the playhead.
    func follow(_ time: Double) {
        guard followsPlayhead, zoom > 1, Date().timeIntervalSince(lastInteraction) > 1.5 else { return }
        if time > viewEnd - viewLength * 0.04 || time < viewStart {
            viewStart = clampedStart(time - viewLength * 0.06)
        }
    }

    // MARK: Loading

    func clear() {
        soundID = nil
        signalURL = nil
        waveform = nil
        detail = nil
        spectrogram = nil
        isLoading = false
        zoom = 1
        viewStart = 0
        dataVersion += 1
    }

    /// Prepares for another sound: back to the whole file, all channels, full-scale waveform.
    func prepare(soundID: Int64, url: URL) {
        let changedSound = self.soundID != soundID
        self.soundID = soundID
        if changedSound {
            zoom = 1
            viewStart = 0
            amplitude = 1
            hiddenChannels = []
            detail = nil
            spectrogram = nil
        }
        if signalURL != url || changedSound {
            // The old sound's picture must not stay up while the new one loads.
            waveform = nil
            detail = nil
            spectrogram = nil
            dataVersion += 1
        }
        signalURL = url
    }

    /// Reads the overview peaks of `url` (from memory when seen recently). Returns the data.
    /// With a `previewKey`, the small preview on disk is drawn at once while the file is read, and
    /// written there afterwards when it was not.
    func loadWaveform(url: URL, previewKey: String? = nil) async -> WaveformData? {
        if let cached = cache[url] {
            waveform = cached
            isLoading = false
            dataVersion += 1
            return cached
        }
        isLoading = true
        var hadPreview = false
        if let previewKey {
            let preview = await Task.detached(priority: .userInitiated) { PreviewCache.load(key: previewKey) }.value
            guard !Task.isCancelled else { return nil }
            if let preview, signalURL == url {
                hadPreview = true
                waveform = preview.waveform
                dataVersion += 1
            }
        }
        let loaded = await WaveformLoader.load(url: url)
        if let loaded, let previewKey, !hadPreview {
            Task.detached(priority: .utility) { PreviewCache.store(PreviewPeaks(loaded), key: previewKey) }
        }
        guard !Task.isCancelled else { return nil }
        isLoading = false
        waveform = loaded
        detail = nil
        if let loaded {
            cache[url] = loaded
            cacheOrder.removeAll { $0 == url }
            cacheOrder.append(url)
            while cacheOrder.count > 12 { cache[cacheOrder.removeFirst()] = nil }
        }
        dataVersion += 1
        return loaded
    }

    /// Finer peaks for the visible part, when the overview is too coarse for the current zoom.
    func loadDetailIfNeeded() async {
        guard let url = signalURL, let waveform, surfaceWidth > 0 else { return }
        let width = Int(surfaceWidth)
        if waveform.serves(start: viewStart, end: viewEnd, pixels: width) {
            if detail != nil { detail = nil; dataVersion += 1 }
            return
        }
        if let detail, detail.serves(start: viewStart, end: viewEnd, pixels: width) { return }
        try? await Task.sleep(for: .milliseconds(90))   // wait for panning and zooming to settle
        guard !Task.isCancelled else { return }
        let margin = viewLength * 0.5
        let range = max(viewStart - margin, 0)...min(viewEnd + margin, duration)
        let loaded = await WaveformLoader.load(url: url, buckets: max(width * 4, 2_000), range: range)
        guard !Task.isCancelled, signalURL == url else { return }
        detail = loaded
        dataVersion += 1
    }

    /// The spectrogram of the visible part (plus a margin so small pans do not recompute).
    func loadSpectrogramIfNeeded() async {
        guard mode != .waveform, let url = signalURL, duration > 0, surfaceWidth > 0 else { return }
        let channels = Set(visibleChannels)
        if let spectrogram,
           spectrogram.data.startTime <= viewStart + 1e-6, spectrogram.data.endTime >= viewEnd - 1e-6,
           spectrogram.data.endTime - spectrogram.data.startTime <= viewLength * 3,
           spectrogramChannels == channels, spectrogramURL == url, spectrogramMadeWith == spectrogramSettings {
            return
        }
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        let margin = viewLength * 0.25
        let range = max(viewStart - margin, 0)...min(viewEnd + margin, duration)
        let density = maximumColumns > 1_400 ? 1.0 : 0.5   // high resolution: a column per point
        let columns = min(max(Int(surfaceWidth * (range.upperBound - range.lowerBound) / max(viewLength, 1e-6) * density), 120), maximumColumns)
        let rendered = await SpectrogramAnalyzer.render(
            url: url, range: range, columns: columns, rows: spectrogramRows, channels: channels.count == channelCount ? nil : channels,
            settings: spectrogramSettings)
        guard !Task.isCancelled, signalURL == url else { return }
        spectrogram = rendered
        spectrogramChannels = channels
        spectrogramURL = url
        spectrogramMadeWith = spectrogramSettings
        dataVersion += 1
    }

    @ObservationIgnored private var spectrogramChannels: Set<Int> = []
    @ObservationIgnored private var spectrogramURL: URL?
    @ObservationIgnored private var spectrogramMadeWith = SpectrogramSettings()
}
