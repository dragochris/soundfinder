import SwiftUI

extension ColorLabel {
    var color: Color {
        switch self {
        case .red: return .red
        case .orange: return .orange
        case .yellow: return .yellow
        case .green: return .green
        case .blue: return .blue
        case .purple: return .purple
        case .gray: return .gray
        }
    }
}

extension SoundKind {
    /// Each type its own colour from Finder's label palette.
    var color: Color {
        switch self {
        case .foley: return .green
        case .design: return .purple
        case .processed: return .orange
        case .music: return .blue
        }
    }
}

/// Finder's coloured dot.
struct LabelDot: View {
    let label: ColorLabel?
    var size: CGFloat = 9

    var body: some View {
        if let label {
            Circle()
                .fill(label.color.gradient)
                .frame(width: size, height: size)
                .help(Text(label.title))
        }
    }
}

/// Five small stars; clicking the current rating clears it.
struct RatingView: View {
    let rating: Int
    var onSet: ((Int) -> Void)?

    var body: some View {
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { value in
                Image(systemName: value <= rating ? "star.fill" : "star")
                    .font(.system(size: 9))
                    .foregroundStyle(value <= rating ? Color.orange : Color.secondary.opacity(0.35))
                    .contentShape(Rectangle())
                    .onTapGesture { onSet?(value == rating ? 0 : value) }
            }
        }
        .accessibilityElement()
        .accessibilityLabel(Text(rating == 0 ? "Not rated" : "\(rating) of 5 stars"))
    }
}

/// Rating ▸ and Label ▸ for context menus.
struct RatingAndLabelMenus: View {
    let sounds: [Sound]
    @Environment(\.library) private var library

    var body: some View {
        Menu("Rating") {
            ForEach(0...5, id: \.self) { value in
                Button {
                    library.setRating(value, for: sounds)
                } label: {
                    if sounds.allSatisfy({ $0.rating == value }) { Image(systemName: "checkmark") }
                    Text(value == 0 ? String(localized: "None") : String(repeating: "★", count: value))
                }
            }
        }
        Menu("Label") {
            ForEach(ColorLabel.allCases) { label in
                Button {
                    library.setLabel(label, for: sounds)
                } label: {
                    if sounds.allSatisfy({ $0.label == label }) { Image(systemName: "checkmark") }
                    Text(label.title)
                }
            }
            Divider()
            Button("None") { library.setLabel(nil, for: sounds) }
        }
    }
}

// MARK: - Waveform thumbnail

/// Small previews read from the disk cache, kept in memory for the rows on screen.
@MainActor
final class ThumbnailStore {
    static let shared = ThumbnailStore()
    private let cache = NSCache<NSString, Box>()
    private var loading: Set<String> = []

    final class Box {
        let peaks: PreviewPeaks?
        init(_ peaks: PreviewPeaks?) { self.peaks = peaks }
    }

    init() { cache.countLimit = 2_000 }

    /// Nil while not known; `.some(nil)` when there is no preview yet (the sound was never analysed or played).
    func peaks(for key: String) -> PreviewPeaks?? {
        cache.object(forKey: key as NSString).map { $0.peaks }
    }

    func load(_ key: String) async -> PreviewPeaks? {
        if let known = peaks(for: key) { return known }
        let peaks = await Task.detached(priority: .utility) { PreviewCache.load(key: key) }.value
        cache.setObject(Box(peaks), forKey: key as NSString)
        return peaks
    }

    func forget(_ key: String) { cache.removeObject(forKey: key as NSString) }
}

/// A mini waveform for the table, drawn from the preview cache (nothing is read from the audio file).
struct WaveformThumbnail: View {
    let sound: Sound
    @State private var peaks: PreviewPeaks?

    var body: some View {
        Canvas { context, size in
            guard let peaks, peaks.bucketCount > 0, size.width > 1 else { return }
            let columns = Int(size.width)
            let middle = size.height / 2
            var path = Path()
            for column in 0..<columns {
                let first = column * peaks.bucketCount / columns
                let last = max(first + 1, (column + 1) * peaks.bucketCount / columns)
                var low: Float = 0, high: Float = 0
                for channel in 0..<peaks.channelCount {
                    for index in first..<min(last, peaks.bucketCount) {
                        low = min(low, peaks.minimums[channel][index])
                        high = max(high, peaks.maximums[channel][index])
                    }
                }
                let x = CGFloat(column) + 0.5
                path.move(to: CGPoint(x: x, y: middle - CGFloat(high) * middle))
                path.addLine(to: CGPoint(x: x, y: middle - CGFloat(low) * middle + 0.5))
            }
            context.stroke(path, with: .color(.accentColor.opacity(0.85)), lineWidth: 1)
        }
        .frame(height: 16)
        .task(id: PreviewCache.key(for: sound)) {
            peaks = await ThumbnailStore.shared.load(PreviewCache.key(for: sound))
        }
    }
}

/// "Duration is more than 10 s and Type is Foley/Field", for the smart list banner.
enum RuleSummary {
    static func text(_ rules: CollectionRules) -> String {
        let parts = rules.rules.map { text($0) }
        guard !parts.isEmpty else { return String(localized: "no rules") }
        return parts.joined(separator: rules.matchAll ? String(localized: " and ") : String(localized: " or "))
    }

    static func text(_ rule: CollectionRule) -> String {
        let field = rule.field
        switch field.valueType {
        case .flag:
            return field.title + (rule.op == .isTrue ? "" : String(localized: ": no"))
        case .choice:
            let value = field.choices.first { $0.value == rule.value }?.title ?? rule.value
            return String(localized: "\(field.title) \(rule.op.title(for: field)) \(value)")
        case .number:
            let unit = field.unit.isEmpty ? "" : " " + field.unit
            if field == .addedWithin { return String(localized: "\(field.title) \(rule.value)\(unit)") }
            if rule.op == .between { return String(localized: "\(field.title) between \(rule.value) and \(rule.value2)\(unit)") }
            return String(localized: "\(field.title) \(rule.op.title(for: field)) \(rule.value)\(unit)")
        case .text:
            return String(localized: "\(field.title) \(rule.op.title(for: field)) “\(rule.value)”")
        }
    }
}
