import SwiftUI

/// A loudness meter for music in a window of its own, opened from the player: the loudness along the whole sound
/// (short-term filled, momentary as a line), the target and the integrated level as lines, the playhead, the
/// figures (integrated, short-term and momentary now, range, true peak, PLR), and the statistics of each channel as
/// a waveform-statistics window has them, with a button to take the cursor where each value is. Click the graph to
/// move the cursor.
struct LoudnessWindow: View {
    @Environment(\.library) private var library
    @Environment(\.player) private var player
    @AppStorage("loudnessTarget") private var target = -14.0
    @State private var measured: Measured?
    @State private var isMeasuring = false

    struct Measured {
        let soundID: Int64
        let result: LoudnessResult
        let momentary: [Double]
        let shortTerm: [Double]
        let channels: [WaveformStatistics.Channel]
    }

    private static let targets: [(Double, LocalizedStringKey)] = [
        (-14, "−14 LUFS · Streaming"), (-16, "−16 LUFS · Apple Music, podcasts"),
        (-23, "−23 LUFS · EBU R128 broadcast"), (-24, "−24 LUFS · ATSC A/85"),
    ]

    /// The sound selected in the main window, else the one playing.
    private var sound: Sound? {
        library.focusedSoundID.flatMap { library.sound(withID: $0) } ?? player.currentID.flatMap { library.sound(withID: $0) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(sound?.displayName ?? String(localized: "No sound selected"))
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Spacer()
                Picker("Target", selection: $target) {
                    ForEach(Self.targets, id: \.0) { Text($0.1).tag($0.0) }
                }
                .fixedSize()
            }
            figures
            HStack(alignment: .top, spacing: 16) {
                graph
                    .frame(minHeight: 220)
                statistics
            }
        }
        .padding(16)
        .frame(minWidth: 900, minHeight: 420)
        .task(id: sound?.id) { await measure() }
    }

    // MARK: - Figures

    private var figures: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 10.0, paused: !player.isPlaying)) { _ in
            let live = player.isPlaying ? player.meter.reading() : .silent
            HStack(spacing: 0) {
                figure("Integrated", measured?.result.integrated, unit: "LUFS", big: true, highlight: integratedColor)
                figure("Short-term", live.shortTerm, unit: "LUFS")
                figure("Momentary", live.momentary, unit: "LUFS")
                figure("Range", measured?.result.range, unit: "LU")
                figure("True Peak", measured.map(\.result.truePeak).flatMap { $0 > LoudnessMeter.silence ? $0 : nil }, unit: "dBTP",
                       highlight: (measured?.result.truePeak ?? -100) > -1 ? .red : nil)
                figure("PLR", measured.flatMap { m in m.result.integrated.map { m.result.truePeak - $0 } }, unit: "LU")
            }
        }
    }

    private var integratedColor: Color? {
        guard let value = measured?.result.integrated else { return nil }
        return abs(value - target) <= 1 ? .green : value > target ? .orange : nil
    }

    private func figure(_ title: LocalizedStringKey, _ value: Double?, unit: String, big: Bool = false, highlight: Color? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.map { String(format: "%.1f", $0).replacingOccurrences(of: "-", with: "−") } ?? "–")
                    .font(.system(size: big ? 30 : 20, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(highlight ?? .primary)
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Statistics

    private var statistics: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Statistics").font(.headline)
            if let sound, let measured, measured.soundID == sound.id {
                ScrollView(.horizontal) {
                    LoudnessStatistics(channels: measured.channels, result: measured.result, momentary: measured.momentary,
                                       shortTerm: measured.shortTerm) { player.cue(sound, at: $0) }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                Text(isMeasuring ? "Measuring…" : "–").foregroundStyle(.secondary)
            }
        }
        .frame(minWidth: 300, alignment: .leading)
    }

    // MARK: - Graph

    private static let floor = -60.0

    private var graph: some View {
        GeometryReader { geometry in
            Canvas { context, size in draw(&context, size: size) }
            // the playhead apart, as a position SwiftUI can see change: a Canvas inside the timeline was not redrawn
            // while playing; and the parked position is not observed, so it is looked at now and then when stopped
            // (a click here or in the player moves it)
            .overlay(alignment: .leading) {
                TimelineView(.animation(minimumInterval: player.isPlaying ? 1.0 / 30.0 : 0.25)) { _ in
                    if let x = playheadX(width: geometry.size.width) {
                        Rectangle().fill(.white).frame(width: 1.5).offset(x: x - 0.75)
                    }
                }
                .allowsHitTesting(false)
            }
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.85)))
            .overlay {
                if isMeasuring { ProgressView().controlSize(.small) }
            }
            .contentShape(Rectangle())
            .onTapGesture { location in
                guard let sound, let duration = sound.duration, duration > 0, geometry.size.width > 0 else { return }
                player.cue(sound, at: Double(location.x / geometry.size.width) * duration)
            }
        }
    }

    private func y(_ lufs: Double, _ height: CGFloat) -> CGFloat {
        let clamped = min(max(lufs, Self.floor), 0)
        return height * CGFloat(-clamped / -Self.floor)
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        // scale: a line every 6 LU
        for level in stride(from: -54.0, through: -6, by: 6) {
            let lineY = y(level, size.height)
            context.stroke(Path { $0.move(to: CGPoint(x: 0, y: lineY)); $0.addLine(to: CGPoint(x: size.width, y: lineY)) },
                           with: .color(.white.opacity(0.08)), lineWidth: 0.5)
            context.draw(Text(String(Int(level))).font(.caption2.monospacedDigit()).foregroundStyle(.white.opacity(0.4)),
                         at: CGPoint(x: 4, y: lineY - 7), anchor: .leading)
        }
        if let measured, measured.soundID == sound?.id, !measured.shortTerm.isEmpty {
            let count = measured.shortTerm.count
            let step = size.width / CGFloat(max(count - 1, 1))
            var area = Path()
            area.move(to: CGPoint(x: 0, y: size.height))
            for (index, value) in measured.shortTerm.enumerated() {
                area.addLine(to: CGPoint(x: CGFloat(index) * step, y: y(value, size.height)))
            }
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.closeSubpath()
            context.fill(area, with: .linearGradient(
                Gradient(colors: [.orange.opacity(0.85), .yellow.opacity(0.6), .green.opacity(0.45)]),
                startPoint: CGPoint(x: 0, y: y(target + 6, size.height)), endPoint: CGPoint(x: 0, y: size.height)))
            var line = Path()
            for (index, value) in measured.momentary.enumerated() {
                let point = CGPoint(x: CGFloat(index) * step, y: y(value, size.height))
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            context.stroke(line, with: .color(.white.opacity(0.55)), lineWidth: 0.8)
            if let integrated = measured.result.integrated {
                let lineY = y(integrated, size.height)
                context.stroke(Path { $0.move(to: CGPoint(x: 0, y: lineY)); $0.addLine(to: CGPoint(x: size.width, y: lineY)) },
                               with: .color(.cyan), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
        }
        let targetY = y(target, size.height)
        context.stroke(Path { $0.move(to: CGPoint(x: 0, y: targetY)); $0.addLine(to: CGPoint(x: size.width, y: targetY)) },
                       with: .color(.green), lineWidth: 1.2)
        context.draw(Text("Target").font(.caption2).foregroundStyle(.green), at: CGPoint(x: size.width - 4, y: targetY - 7), anchor: .trailing)
    }

    /// Where the playhead is, when this sound is the player's.
    private func playheadX(width: CGFloat) -> CGFloat? {
        guard let sound, player.currentID == sound.id, let duration = sound.duration, duration > 0 else { return nil }
        return width * CGFloat(min(max(player.currentTime / duration, 0), 1))
    }

    // MARK: - Measuring

    private func measure() async {
        guard let sound, !sound.missing else {
            measured = nil
            return
        }
        if measured?.soundID == sound.id { return }
        isMeasuring = true
        defer { isMeasuring = false }
        // what is heard: the edited copy when the sound has an edit and it is made
        let edited = player.baseURL(for: sound)
        let url = FileManager.default.fileExists(atPath: edited.path) ? edited : sound.url
        guard let found = await LoudnessAnalyzer.measureWithCurves(url: url), !Task.isCancelled else { return }
        measured = Measured(soundID: sound.id, result: found.result, momentary: found.momentary, shortTerm: found.shortTerm,
                            channels: found.channels)
    }
}

/// The statistics table: a column per channel for the levels, one value for the loudness of the whole sound, and a bulb
/// that takes the cursor where a value is.
struct LoudnessStatistics: View {
    let channels: [WaveformStatistics.Channel]
    let result: LoudnessResult
    let momentary: [Double]
    let shortTerm: [Double]
    let locate: (Double) -> Void

    var body: some View {
        let names = channels.indices.map { channels.count == 1 ? String(localized: "Mono") : Mixdown.label($0, of: channels.count) }
        let momentaryPeak = Self.loudest(momentary, window: 0.4)
        let shortTermPeak = Self.loudest(shortTerm, window: 3)
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 5) {
            GridRow {
                Text("")
                ForEach(names.indices, id: \.self) { Text(names[$0]).font(.caption.weight(.semibold)) }
            }
            row("True peak level", { Self.level($0.truePeak) }, at: { $0.truePeakTime })
            row("Sample peak level", { Self.level($0.samplePeak) }, at: { $0.samplePeakTime })
            row("Max. RMS level", { Self.level($0.maxRMS) }, at: { $0.maxRMSTime })
            row("Min. RMS level", { Self.level($0.minRMS) }, at: { $0.minRMSTime })
            row("Total RMS level", { Self.level($0.totalRMS) })
            row("Possibly clipped samples", { ListText.count($0.clipped) }, at: { $0.firstClipTime })
            row("DC offset", { ($0.dcOffset / 100).formatted(.percent.precision(.fractionLength(3)).sign(strategy: .always(includingZero: false))) })
            Divider().gridCellUnsizedAxes(.horizontal)
            whole("Max. momentary loudness", momentaryPeak.map { Self.level($0.value, unit: "LUFS") } ?? "–", at: momentaryPeak?.time)
            whole("Max. short-term loudness", shortTermPeak.map { Self.level($0.value, unit: "LUFS") } ?? "–", at: shortTermPeak?.time)
            whole("Integrated loudness", result.integrated.map { Self.level($0, unit: "LUFS") } ?? "–")
            whole("Loudness range (LRA)", result.range.map { $0.formatted(.number.precision(.fractionLength(1))) + " LU" } ?? "–")
        }
        .font(.callout)
    }

    private func row(_ title: LocalizedStringKey, _ value: @escaping (WaveformStatistics.Channel) -> String,
                     at time: ((WaveformStatistics.Channel) -> Double?)? = nil) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).fixedSize().gridColumnAlignment(.trailing)
            ForEach(channels.indices, id: \.self) { index in
                cell(value(channels[index]), at: time?(channels[index]))
            }
        }
    }

    private func whole(_ title: LocalizedStringKey, _ value: String, at time: Double? = nil) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).fixedSize()
            cell(value, at: time).gridCellColumns(max(channels.count, 1)).gridCellAnchor(.leading)
        }
    }

    /// A value, and when it has a place in the sound, a button that takes the cursor there.
    private func cell(_ value: String, at time: Double?) -> some View {
        HStack(spacing: 4) {
            Text(value)
                .monospacedDigit()
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
            if let time {
                Button { locate(time) } label: {
                    Image(systemName: "lightbulb.fill").foregroundStyle(.yellow)
                }
                .buttonStyle(.borderless)
                .help(Text("Move the cursor here (\(TimeText.clock(time)))"))
            } else {
                Image(systemName: "lightbulb.fill").hidden()
            }
        }
    }

    static func level(_ value: Double, unit: String = "dB") -> String {
        value <= LoudnessMeter.silence ? "−∞ \(unit)"
            : value.formatted(.number.precision(.fractionLength(2)).sign(strategy: .always(includingZero: false))) + " " + unit
    }

    /// The loudest value of a curve (one every 100 ms, each the window ending there) and where its window starts.
    static func loudest(_ curve: [Double], window: Double) -> (value: Double, time: Double)? {
        guard let index = curve.indices.max(by: { curve[$0] < curve[$1] }), curve[index] > LoudnessMeter.silence else { return nil }
        return (curve[index], max(Double(index + 1) * 0.1 - window, 0))
    }
}
