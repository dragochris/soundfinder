import AppKit

/// Finder's View Options for the list: the text size (10–16 pt, 13 by default) and small or large icons.
/// The rows grow with them.
nonisolated struct ListAppearance: Equatable, Sendable {
    var textSize: CGFloat
    var largeIcons: Bool

    static let textSizes: [CGFloat] = [10, 11, 12, 13, 14, 15, 16]

    init(textSize: CGFloat, largeIcons: Bool) {
        self.textSize = Self.textSizes.contains(textSize) ? textSize : 13
        self.largeIcons = largeIcons
    }

    /// What the user chose in Settings.
    static var current: ListAppearance {
        let defaults = UserDefaults.standard
        return ListAppearance(
            textSize: CGFloat(defaults.object(forKey: Prefs.listTextSize) as? Double ?? 13),
            largeIcons: defaults.bool(forKey: Prefs.listLargeIcons))
    }

    var rowHeight: CGFloat { textSize + 9 + (largeIcons ? 6 : 0) }
    var iconSize: CGFloat { largeIcons ? textSize + 4 : textSize - 1 }
    var font: NSFont { .systemFont(ofSize: textSize) }
    var digitsFont: NSFont { .monospacedDigitSystemFont(ofSize: textSize, weight: .regular) }
}
