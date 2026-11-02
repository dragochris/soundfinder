import SwiftUI

/// A loudness meter for music in a window of its own, opened from the player: the loudness along the whole sound
/// (short-term filled, momentary as a line), the target and the integrated level as lines, the playhead, and the
/// figures (integrated, short-term and momentary now, range, true peak, PLR). Click the graph to move the cursor.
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
            graph
                .frame(minHeight: 220)
        }
        .padding(16)
        .frame(minWidth: 640, minHeight: 420)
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

    // MARK: - Graph

    private static let floor = -60.0

    private var graph: some View {
        GeometryReader { geometry in
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !player.isPlaying)) { _ in
                Canvas { context, size in draw(&context, size: size) }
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
        if let sound, player.currentID == sound.id, let duration = sound.duration, duration > 0 {
            let x = size.width * CGFloat(min(max(player.currentTime / duration, 0), 1))
            context.fill(Path(CGRect(x: x - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(.white))
        }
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
        measured = Measured(soundID: sound.id, result: found.result, momentary: found.momentary, shortTerm: found.shortTerm)
    }
}
