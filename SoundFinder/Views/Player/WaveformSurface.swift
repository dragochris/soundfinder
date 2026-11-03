import AppKit
import Observation
import QuartzCore
import SwiftUI

/// The player's display: a time ruler, one waveform (a stereo sound's left channel above the centre line,
/// its right below; more channels drawn together) and/or the spectrogram, mixed by the slider, and, when zoomed
/// in, an overview strip of the whole sound. Zoomed in vertically, each channel gets a lane of its own, named on
/// the left (L, R, C, LFE, Ls…). All the reading of the mouse and trackpad lives here:
///
/// - click: move the cursor there (and play on from there if it was playing) · drag: select a section and
///   play it (looped with Loop on) · drag a selection's edge: adjust it · double-click: play everything
/// - drag on the ruler: scrub the playhead · drag on the overview strip: move the visible window
/// - pinch, or ⌥ + scroll: horizontal zoom · scroll: move along the sound · ⌥⇧ + scroll: vertical zoom
struct WaveformSurface: NSViewRepresentable {
    let display: PlayerDisplay
    let player: AudioPlayer
    let sound: Sound?
    /// Shown instead of the waveform when there is nothing to draw.
    let placeholder: String

    func makeNSView(context: Context) -> WaveformSurfaceView {
        WaveformSurfaceView(display: display, player: player)
    }

    func updateNSView(_ view: WaveformSurfaceView, context: Context) {
        view.sound = sound
        view.placeholder = placeholder
    }
}

final class WaveformSurfaceView: NSView {
    private let display: PlayerDisplay
    private let player: AudioPlayer

    var sound: Sound? { didSet { needsDisplay = true } }
    var placeholder = "" { didSet { needsDisplay = true } }

    private let rulerHeight: CGFloat = 20
    private let overviewHeight: CGFloat = 30

    private var link: CADisplayLink?
    private var trackingArea: NSTrackingArea?
    private var mainCache: (key: CacheKey, image: CGImage)?
    private var overviewCache: (key: CacheKey, image: CGImage)?
    private var drag: Drag?
    private var dragStartX: CGFloat = 0
    private var liveSelection: ClosedRange<Double>?

    private enum Drag {
        case scrub
        case overview
        /// Dragging out a new selection from `anchor` (seconds).
        case select(anchor: Double)
        /// Moving one edge of the selection; `fixed` is the other edge.
        case edge(fixed: Double)
    }

    private struct CacheKey: Equatable {
        var width: Int
        var height: Int
        var scale: CGFloat
        var viewStart: Double
        var viewLength: Double
        var amplitude: Double
        var gain: Double
        var mix: Double
        var channels: [Int]
        var version: Int
        var dark: Bool
    }

    init(display: PlayerDisplay, player: AudioPlayer) {
        self.display = display
        self.player = player
        super.init(frame: .zero)
        wantsLayer = true
        observe()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    // for VoiceOver: what it is and how far the sound has played
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { String(localized: "Waveform of \(sound?.displayName ?? "")") }
    override func accessibilityValue() -> Any? { TimeText.clock(player.currentID == sound?.id ? player.currentTime : 0) }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: - Observation and animation

    /// Redraws when anything the drawing reads changes. `withObservationTracking` fires once, so it is re-armed each time.
    private func observe() {
        withObservationTracking {
            _ = display.zoom
            _ = display.viewStart
            _ = display.amplitude
            _ = display.displayGain
            _ = display.mix
            _ = display.hiddenChannels
            _ = display.dataVersion
            _ = display.isLoading
            _ = player.selection
            _ = player.isPlaying
            _ = player.currentID
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                self.needsDisplay = true
                self.updateLink()
                self.observe()
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateLink()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil {
            link?.invalidate()
            link = nil
        }
    }

    /// The playhead moves with the screen refresh while the sound plays; otherwise nothing runs.
    private func updateLink() {
        guard window != nil else { return }
        if link == nil {
            let newLink = displayLink(target: self, selector: #selector(tick(_:)))
            newLink.add(to: .main, forMode: .common)
            link = newLink
        }
        link?.isPaused = !(player.isPlaying && player.currentID == sound?.id)
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard player.isPlaying, player.currentID == sound?.id else {
            link.isPaused = true
            needsDisplay = true
            return
        }
        display.follow(player.currentTime)
        needsDisplay = true
    }

    // MARK: - Geometry

    private var mainRect: CGRect {
        let overview = showsOverview ? overviewHeight : 0
        return CGRect(x: 0, y: rulerHeight, width: bounds.width, height: max(bounds.height - rulerHeight - overview, 1))
    }

    private var overviewRect: CGRect {
        CGRect(x: 0, y: bounds.height - overviewHeight, width: bounds.width, height: overviewHeight)
    }

    /// Only while zoomed in, when there is something to find your way in.
    private var showsOverview: Bool { display.zoom > 1.001 && bounds.height >= 90 }

    /// How strongly each layer shows for the mix slider: both fully in the middle, one alone at each end.
    private var spectrogramAlpha: CGFloat { display.mode == .waveform ? 0 : CGFloat(min(display.mix * 2, 1)) }
    private var waveformAlpha: CGFloat { display.mode == .spectrogram ? 0 : CGFloat(min((1 - display.mix) * 2, 1)) }

    private func x(for time: Double) -> CGFloat {
        guard display.viewLength > 0 else { return 0 }
        return CGFloat((time - display.viewStart) / display.viewLength) * bounds.width
    }

    private func time(atX x: CGFloat) -> Double {
        display.viewStart + Double(min(max(x / max(bounds.width, 1), 0), 1)) * display.viewLength
    }

    private func overviewX(for time: Double) -> CGFloat {
        display.duration > 0 ? CGFloat(time / display.duration) * bounds.width : 0
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override func layout() {
        super.layout()
        if abs(display.surfaceWidth - bounds.width) > 0.5 { display.surfaceWidth = bounds.width }
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let dark = isDark
        (dark ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.97, alpha: 1)).setFill()
        bounds.fill()

        guard display.waveform != nil, display.duration > 0, sound != nil else {
            drawPlaceholder(dark: dark)
            return
        }

        drawRuler(dark: dark)
        let scale = window?.backingScaleFactor ?? 2
        let main = mainRect
        let key = CacheKey(
            width: Int(main.width), height: Int(main.height), scale: scale, viewStart: display.viewStart,
            viewLength: display.viewLength, amplitude: display.amplitude, gain: display.displayGain, mix: display.mix,
            channels: display.visibleChannels, version: display.dataVersion, dark: dark)
        if mainCache?.key != key, let image = renderMain(size: main.size, scale: scale, dark: dark) {
            mainCache = (key, image)
        }
        if let image = mainCache?.image { drawUpright(image, in: main, context: context) }
        if spectrogramAlpha >= 0.5 { drawFrequencyLabels(in: main) }
        if waveformAlpha > 0, display.channelCount > 1 { drawChannelLabels(in: main) }

        drawSelection(in: main, dark: dark)
        drawPlayhead(context: context, dark: dark)
        if showsOverview { drawOverview(context: context, dark: dark) }
    }

    private func drawPlaceholder(dark: Bool) {
        let text = display.isLoading ? "Loading…" : placeholder
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(
            at: CGPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2), withAttributes: attributes)
    }

    /// Draws a bitmap that was made upright (y up) into this flipped view.
    private func drawUpright(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()
    }

    /// The waveform and spectrogram, cached as a bitmap until the data, zoom or size change.
    private func renderMain(size: CGSize, scale: CGFloat, dark: Bool) -> CGImage? {
        guard size.width >= 1, size.height >= 1,
              let context = CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        // Work in top-left coordinates like the view; images are flipped back where they are drawn.
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)

        let spectrogramAlpha = self.spectrogramAlpha, waveformAlpha = self.waveformAlpha
        context.setFillColor((dark ? NSColor(white: 0.14, alpha: 1) : NSColor(white: 1, alpha: 1)).cgColor)
        context.fill(CGRect(origin: .zero, size: size))

        if spectrogramAlpha > 0, let spectrogram = display.spectrogram {
            let data = spectrogram.data
            let length = display.viewLength
            let left = CGFloat((data.startTime - display.viewStart) / length) * size.width
            let right = CGFloat((data.endTime - display.viewStart) / length) * size.width
            context.saveGState()
            context.clip(to: CGRect(origin: .zero, size: size))
            context.translateBy(x: left, y: size.height)
            context.scaleBy(x: 1, y: -1)
            context.interpolationQuality = .medium
            context.setAlpha(spectrogramAlpha)
            context.setFillColor(NSColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
            context.draw(spectrogram.image, in: CGRect(x: 0, y: 0, width: max(right - left, 1), height: size.height))
            context.restoreGState()
        }

        if waveformAlpha > 0, let waveform = display.waveform {
            context.saveGState()
            context.setAlpha(waveformAlpha)
            drawWaveform(waveform, into: context, size: size, overSpectrogram: spectrogramAlpha >= 0.5, dark: dark)
            context.restoreGState()
        }
        return context.makeImage()
    }

    private func drawWaveform(_ overview: WaveformData, into context: CGContext, size: CGSize, overSpectrogram: Bool, dark: Bool) {
        var source = overview
        let columns = max(Int(size.width), 1)
        if let detail = display.detail, detail.serves(start: display.viewStart, end: display.viewEnd, pixels: columns) {
            source = detail
        }
        let channels = display.visibleChannels
        guard !channels.isEmpty else { return }
        let color: CGColor = overSpectrogram
            ? NSColor(white: 1, alpha: 0.92).cgColor
            : NSColor.controlAccentColor.cgColor
        let lanes = laneChannels
        if !display.separatesChannels, channels.count == 2 {
            drawStereo(source, channels: channels, into: context, size: size, color: color, overSpectrogram: overSpectrogram)
            return
        }
        // One lane for everything until the vertical zoom separates the channels.
        let laneHeight = size.height / CGFloat(lanes.count)

        for (lane, channel) in lanes.enumerated() {
            let top = CGFloat(lane) * laneHeight
            let middle = top + laneHeight / 2
            let half = laneHeight / 2 - 1

            context.setStrokeColor((overSpectrogram ? NSColor(white: 1, alpha: 0.25) : NSColor.secondaryLabelColor.withAlphaComponent(0.35)).cgColor)
            context.setLineWidth(0.5)
            context.move(to: CGPoint(x: 0, y: middle))
            context.addLine(to: CGPoint(x: size.width, y: middle))
            context.strokePath()
            if lane > 0 {
                context.setStrokeColor(NSColor.separatorColor.cgColor)
                context.move(to: CGPoint(x: 0, y: top))
                context.addLine(to: CGPoint(x: size.width, y: top))
                context.strokePath()
            }

            let peaks = source.columns(start: display.viewStart, end: display.viewEnd, count: columns, channel: channel)
            let amplitude = CGFloat(display.amplitude * display.displayGain)
            context.setStrokeColor(color)
            context.setLineWidth(1)
            context.beginPath()
            for column in 0..<columns {
                let low = peaks.minimums[column], high = peaks.maximums[column]
                guard !low.isNaN else { continue }
                let upper = middle - CGFloat(min(max(high, -1), 1)) * half * amplitude
                var lower = middle - CGFloat(min(max(low, -1), 1)) * half * amplitude
                let clampedUpper = min(max(upper, top), top + laneHeight)
                lower = min(max(lower, top), top + laneHeight)
                if lower - clampedUpper < 1 { lower = clampedUpper + 1 }   // keep silence visible as a thin line
                let xPosition = CGFloat(column) * size.width / CGFloat(columns) + 0.5
                context.move(to: CGPoint(x: xPosition, y: clampedUpper))
                context.addLine(to: CGPoint(x: xPosition, y: lower))
            }
            context.strokePath()
        }
    }

    /// Left above the centre line, right below it, each from the line outwards.
    private func drawStereo(_ source: WaveformData, channels: [Int], into context: CGContext, size: CGSize, color: CGColor, overSpectrogram: Bool) {
        let columns = max(Int(size.width), 1)
        let middle = size.height / 2
        let half = middle - 1
        let amplitude = CGFloat(display.amplitude * display.displayGain)
        context.setStrokeColor((overSpectrogram ? NSColor(white: 1, alpha: 0.25) : NSColor.secondaryLabelColor.withAlphaComponent(0.35)).cgColor)
        context.setLineWidth(0.5)
        context.move(to: CGPoint(x: 0, y: middle))
        context.addLine(to: CGPoint(x: size.width, y: middle))
        context.strokePath()

        context.setStrokeColor(color)
        context.setLineWidth(1)
        context.beginPath()
        for (side, channel) in channels.enumerated() {
            let peaks = source.columns(start: display.viewStart, end: display.viewEnd, count: columns, channel: channel)
            let direction: CGFloat = side == 0 ? -1 : 1
            for column in 0..<columns {
                let low = peaks.minimums[column], high = peaks.maximums[column]
                guard !low.isNaN else { continue }
                let level = CGFloat(min(max(abs(low), abs(high)), 1)) * half * amplitude
                let xPosition = CGFloat(column) * size.width / CGFloat(columns) + 0.5
                context.move(to: CGPoint(x: xPosition, y: middle))
                context.addLine(to: CGPoint(x: xPosition, y: middle + direction * max(min(level, half), 0.5)))
            }
        }
        context.strokePath()
    }

    /// The channel of each lane; nil is all of them drawn together.
    private var laneChannels: [Int?] {
        let channels = display.visibleChannels
        if display.separatesChannels || channels.count == 1 || channels.count < display.channelCount { return channels }
        return [nil]
    }

    /// Channel names on the left: L above and R below for a stereo sound, the name of each lane once they are apart.
    private func drawChannelLabels(in rect: CGRect) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: spectrogramAlpha >= 0.5 ? NSColor(white: 1, alpha: 0.75) : NSColor.secondaryLabelColor,
        ]
        let count = display.channelCount
        let x = rect.minX + (spectrogramAlpha >= 0.5 ? 30 : 4)
        let channels = display.visibleChannels
        if !display.separatesChannels, channels.count == 2 {
            (Mixdown.label(channels[0], of: count) as NSString).draw(at: CGPoint(x: x, y: rect.minY + 2), withAttributes: attributes)
            (Mixdown.label(channels[1], of: count) as NSString).draw(at: CGPoint(x: x, y: rect.maxY - 13), withAttributes: attributes)
            return
        }
        let lanes = laneChannels
        let laneHeight = rect.height / CGFloat(lanes.count)
        for (lane, channel) in lanes.enumerated() {
            let name = channel.map { Mixdown.label($0, of: count) } ?? channels.map { Mixdown.label($0, of: count) }.joined(separator: " ")
            (name as NSString).draw(at: CGPoint(x: x, y: rect.minY + CGFloat(lane) * laneHeight + 2), withAttributes: attributes)
        }
    }

    private func drawFrequencyLabels(in rect: CGRect) {
        guard let spectrogram = display.spectrogram else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor(white: 1, alpha: 0.75),
        ]
        let marks: [Double] = spectrogram.data.logarithmic ? [100, 500, 1_000, 5_000, 10_000] : [2_000, 5_000, 10_000, 15_000]
        for hertz in marks where hertz < spectrogram.data.highestHz && hertz > spectrogram.data.lowestHz {
            let y = rect.maxY - CGFloat(spectrogram.data.position(of: hertz)) * rect.height
            let label = hertz >= 1_000 ? "\(Int(hertz / 1_000))k" : "\(Int(hertz))"
            (label as NSString).draw(at: CGPoint(x: rect.minX + 3, y: y - 6), withAttributes: attributes)
        }
    }

    private func drawRuler(dark: Bool) {
        let rect = CGRect(x: 0, y: 0, width: bounds.width, height: rulerHeight)
        (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.92, alpha: 1)).setFill()
        rect.fill()
        NSColor.separatorColor.setFill()
        CGRect(x: 0, y: rulerHeight - 0.5, width: bounds.width, height: 0.5).fill()

        let length = display.viewLength
        guard length > 0, bounds.width > 0 else { return }
        let candidates: [Double] = [0.001, 0.002, 0.005, 0.01, 0.02, 0.05, 0.1, 0.2, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1_800, 3_600]
        let pixelsPerSecond = Double(bounds.width) / length
        let step = candidates.first { $0 * pixelsPerSecond >= 80 } ?? candidates.last!
        let decimals = step < 0.01 ? 3 : step < 0.1 ? 2 : step < 1 ? 1 : 0
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular),
            .foregroundColor: NSColor.secondaryLabelColor,
        ]

        var tick = (display.viewStart / step).rounded(.down) * step
        NSColor.tertiaryLabelColor.setFill()
        while tick <= display.viewEnd + step {
            let position = x(for: tick)
            if position >= -40, position <= bounds.width + 40 {
                CGRect(x: position, y: rulerHeight - 7, width: 1, height: 7).fill()
                (TimeText.clock(tick, decimals: decimals) as NSString).draw(at: CGPoint(x: position + 3, y: 3), withAttributes: attributes)
                for minor in 1..<5 {
                    let minorX = x(for: tick + step * Double(minor) / 5)
                    CGRect(x: minorX, y: rulerHeight - 3, width: 1, height: 3).fill()
                }
            }
            tick += step
        }
    }

    private func drawSelection(in main: CGRect, dark: Bool) {
        let range = liveSelection ?? player.selection
        guard let range, player.currentID == sound?.id || liveSelection != nil else { return }
        let left = max(x(for: range.lowerBound), 0)
        let right = min(x(for: range.upperBound), bounds.width)
        guard right > left else { return }
        let accent = NSColor.controlAccentColor
        accent.withAlphaComponent(dark ? 0.28 : 0.22).setFill()
        CGRect(x: left, y: main.minY, width: right - left, height: main.height).fill()
        accent.withAlphaComponent(0.6).setFill()
        CGRect(x: left, y: 0, width: right - left, height: 3).fill()
        accent.setFill()
        CGRect(x: left, y: main.minY, width: 1.5, height: main.height).fill()
        CGRect(x: right - 1.5, y: main.minY, width: 1.5, height: main.height).fill()
    }

    private func drawPlayhead(context: CGContext, dark: Bool) {
        guard player.currentID == sound?.id else { return }
        let time = player.currentTime
        let position = x(for: time)
        guard position >= -1, position <= bounds.width + 1 else { return }
        let color: NSColor = spectrogramAlpha >= 0.5 ? .white : .labelColor
        color.setFill()
        CGRect(x: position - 0.75, y: 0, width: 1.5, height: mainRect.maxY).fill()
        let marker = NSBezierPath()
        marker.move(to: CGPoint(x: position - 5, y: 0))
        marker.line(to: CGPoint(x: position + 5, y: 0))
        marker.line(to: CGPoint(x: position, y: 8))
        marker.close()
        marker.fill()
    }

    private func drawOverview(context: CGContext, dark: Bool) {
        let rect = overviewRect
        let scale = window?.backingScaleFactor ?? 2
        let key = CacheKey(
            width: Int(rect.width), height: Int(rect.height), scale: scale, viewStart: 0, viewLength: display.duration,
            amplitude: 1, gain: 1, mix: 0, channels: [], version: display.dataVersion, dark: dark)
        if overviewCache?.key != key, let image = renderOverview(size: rect.size, scale: scale, dark: dark) {
            overviewCache = (key, image)
        }
        if let image = overviewCache?.image { drawUpright(image, in: rect, context: context) }

        let accent = NSColor.controlAccentColor
        if let selection = player.selection, player.currentID == sound?.id {
            accent.withAlphaComponent(0.3).setFill()
            let left = overviewX(for: selection.lowerBound), right = overviewX(for: selection.upperBound)
            CGRect(x: left, y: rect.minY, width: max(right - left, 1), height: rect.height).fill()
        }
        if display.zoom > 1.001 {
            let left = overviewX(for: display.viewStart), right = overviewX(for: display.viewEnd)
            let window = CGRect(x: left, y: rect.minY + 0.5, width: max(right - left, 3), height: rect.height - 1)
            NSColor.labelColor.withAlphaComponent(dark ? 0.14 : 0.10).setFill()
            window.fill()
            NSColor.labelColor.withAlphaComponent(0.55).setStroke()
            let outline = NSBezierPath(rect: window)
            outline.lineWidth = 1
            outline.stroke()
        }
        if player.currentID == sound?.id {
            NSColor.labelColor.setFill()
            CGRect(x: overviewX(for: player.currentTime) - 0.5, y: rect.minY, width: 1, height: rect.height).fill()
        }
        NSColor.separatorColor.setFill()
        CGRect(x: 0, y: rect.minY, width: rect.width, height: 0.5).fill()
    }

    private func renderOverview(size: CGSize, scale: CGFloat, dark: Bool) -> CGImage? {
        guard size.width >= 1, size.height >= 1, let waveform = display.waveform,
              let context = CGContext(
                data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor((dark ? NSColor(white: 0.09, alpha: 1) : NSColor(white: 0.93, alpha: 1)).cgColor)
        context.fill(CGRect(origin: .zero, size: size))

        let columns = max(Int(size.width), 1)
        let peaks = waveform.columns(start: 0, end: waveform.duration, count: columns, channel: nil)
        let middle = size.height / 2, half = size.height / 2 - 2
        context.setStrokeColor(NSColor.secondaryLabelColor.withAlphaComponent(0.8).cgColor)
        context.setLineWidth(1)
        context.beginPath()
        for column in 0..<columns where !peaks.minimums[column].isNaN {
            let upper = middle - CGFloat(min(max(peaks.maximums[column], -1), 1)) * half
            var lower = middle - CGFloat(min(max(peaks.minimums[column], -1), 1)) * half
            if lower - upper < 1 { lower = upper + 1 }
            let xPosition = CGFloat(column) * size.width / CGFloat(columns) + 0.5
            context.move(to: CGPoint(x: xPosition, y: upper))
            context.addLine(to: CGPoint(x: xPosition, y: lower))
        }
        context.strokePath()
        return context.makeImage()
    }

    // MARK: - Mouse

    private func point(for event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    /// The selection edge near `x`, if any: the other edge's time.
    private func edgeNear(_ x: CGFloat) -> Double? {
        guard let selection = player.selection, player.currentID == sound?.id else { return nil }
        if abs(x - self.x(for: selection.lowerBound)) <= 6 { return selection.upperBound }
        if abs(x - self.x(for: selection.upperBound)) <= 6 { return selection.lowerBound }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        guard let sound, display.duration > 0 else { return }
        window?.makeFirstResponder(self)
        let location = point(for: event)
        dragStartX = location.x
        liveSelection = nil

        if location.y < rulerHeight {
            drag = .scrub
            if player.currentID != sound.id { player.cue(sound, at: time(atX: location.x)) } else { player.scrub(sound, to: time(atX: location.x)) }
        } else if showsOverview, overviewRect.contains(location) {
            drag = .overview
            panOverview(to: location.x)
        } else if let fixed = edgeNear(location.x) {
            drag = .edge(fixed: fixed)
        } else if event.clickCount == 2 {
            drag = nil
            player.playSelection(sound, 0...display.duration)
        } else {
            drag = .select(anchor: time(atX: location.x))
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let sound, let drag else { return }
        let location = point(for: event)
        let current = time(atX: location.x)
        switch drag {
        case .scrub:
            player.scrub(sound, to: current)
        case .overview:
            panOverview(to: location.x)
        case .select(let anchor):
            guard abs(location.x - dragStartX) >= 3 else { return }
            liveSelection = min(anchor, current)...max(anchor, current)
            display.touch()
            needsDisplay = true
        case .edge(let fixed):
            liveSelection = min(fixed, current)...max(fixed, current)
            display.touch()
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            drag = nil
            liveSelection = nil
            needsDisplay = true
        }
        guard let sound, let drag else { return }
        let location = point(for: event)
        switch drag {
        case .select:
            if let range = liveSelection, range.upperBound - range.lowerBound > 0.005 {
                player.playSelection(sound, range)
            } else if abs(location.x - dragStartX) < 3 {
                player.cue(sound, at: time(atX: location.x))   // a plain click: plays on only if it was playing
            }
        case .edge:
            if let range = liveSelection, range.upperBound - range.lowerBound > 0.005 {
                player.playSelection(sound, range)
            }
        case .scrub, .overview:
            break
        }
    }

    private func panOverview(to x: CGFloat) {
        guard display.duration > 0 else { return }
        let center = Double(min(max(x / max(bounds.width, 1), 0), 1)) * display.duration
        display.setViewStart(center - display.viewLength / 2)
    }

    override func mouseMoved(with event: NSEvent) {
        let location = point(for: event)
        if location.y >= rulerHeight, location.y < mainRect.maxY, edgeNear(location.x) != nil {
            NSCursor.resizeLeftRight.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        trackingArea = area
    }

    // MARK: - Scroll, pinch, keys

    override func scrollWheel(with event: NSEvent) {
        guard display.duration > 0 else { return }
        let precise = event.hasPreciseScrollingDeltas
        let unit: Double = precise ? 1 : 10
        let horizontal = Double(event.scrollingDeltaX), vertical = Double(event.scrollingDeltaY)
        let dominant = abs(horizontal) > abs(vertical) ? horizontal : vertical

        if event.modifierFlags.contains(.option) {
            if event.modifierFlags.contains(.shift) {
                display.zoomAmplitude(by: pow(1.01, vertical * unit))
            } else {
                let anchor = Double(point(for: event).x / max(bounds.width, 1))
                display.setZoom(display.zoom * pow(1.01, dominant * unit), anchor: anchor)
            }
        } else {
            display.pan(byFraction: -dominant * unit / Double(max(bounds.width, 1)))
        }
    }

    override func magnify(with event: NSEvent) {
        let anchor = Double(point(for: event).x / max(bounds.width, 1))
        display.setZoom(display.zoom * (1 + Double(event.magnification)), anchor: anchor)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:   // escape
            player.clearSelection()
        case 123:  // left
            display.pan(byFraction: -0.1)
        case 124:  // right
            display.pan(byFraction: 0.1)
        default:
            super.keyDown(with: event)
        }
    }

    // MARK: - Context menu

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let sound, display.duration > 0 else { return nil }
        let menu = NSMenu()
        func add(_ title: String, enabled: Bool = true, action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, action: action)
            item.isEnabled = enabled
            menu.addItem(item)
        }
        add("Select All") { [player, display] in player.playSelection(sound, 0...display.duration) }
        add("Clear Selection", enabled: player.selection != nil) { [player] in player.clearSelection() }
        menu.addItem(.separator())
        add("Zoom to Selection", enabled: player.selection != nil) { [player, display] in
            if let selection = player.selection { display.zoom(to: selection) }
        }
        add("Fit to Window", enabled: display.zoom > 1) { [display] in display.fit() }
        add("Reset Vertical Zoom", enabled: display.amplitude > 1) { [display] in display.amplitude = 1 }
        return menu
    }
}

/// A menu item that runs a closure.
private final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, action: @escaping () -> Void) {
        handler = action
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}
