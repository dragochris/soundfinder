import AppKit
import SwiftUI

// The AppKit pieces of the sound list: the table, its rows (gray under the mouse, blue only for the
// track that plays or is shown in the player) and its cells.

/// The table itself: knows which row the mouse is over, forwards Space and the editing keys, builds the
/// context menu.
final class SoundNSTableView: NSTableView {
    var onSpace: (() -> Void)?
    /// `0`–`5`: rating of the selected sounds.
    var onRating: ((Int) -> Void)?
    /// `⌥0`–`⌥7`: colour label (0 none).
    var onLabel: ((Int) -> Void)?
    /// `⌘S` star, `⌘T` tag, `⌘⌫` remove from the library.
    var onStar: (() -> Void)?
    var onTag: (() -> Void)?
    var onRemove: (() -> Void)?
    var menuForRow: ((Int) -> NSMenu?)?
    private(set) var hoveredRow = -1
    private var hoverArea: NSTrackingArea?

    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        setHovered(row(at: convert(event.locationInWindow, from: nil)))
    }

    override func mouseExited(with event: NSEvent) { setHovered(-1) }

    /// The content moved under a mouse that did not (scrolling).
    func refreshHover() {
        guard let window else { return }
        let point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        setHovered(visibleRect.contains(point) ? row(at: point) : -1)
    }

    private func setHovered(_ row: Int) {
        guard row != hoveredRow else { return }
        let previous = hoveredRow
        hoveredRow = row
        // the list may have just become shorter (or empty) than where the mouse was
        for candidate in [previous, row] where candidate >= 0 && candidate < numberOfRows {
            (rowView(atRow: candidate, makeIfNecessary: false) as? SoundRowView)?.isHovered = candidate == row
        }
    }

    /// Key codes, not characters, so the digits work on every keyboard layout.
    private static let digitKeyCodes: [UInt16: Int] = [29: 0, 18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        // Space plays or pauses the selected sound, as in Quick Look.
        if event.keyCode == 49, flags.subtracting(.shift).isEmpty, let onSpace {
            onSpace()
            return
        }
        // 0–5 rate, ⌥0–⌥7 label (digits, so typing letters still jumps to a name).
        if let digit = Self.digitKeyCodes[event.keyCode], !selectedRowIndexes.isEmpty {
            if flags.isEmpty, digit <= 5, let onRating {
                onRating(digit)
                return
            }
            if flags == .option, digit <= 7, let onLabel {
                onLabel(digit)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, !selectedRowIndexes.isEmpty,
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .command else {
            return super.performKeyEquivalent(with: event)
        }
        if event.keyCode == 51 {   // ⌫
            onRemove?()
            return true
        }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "s": onStar?()
        case "t": onTag?()
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0 else { return nil }
        // As in the Finder: a right-click on a row outside the selection selects that row first.
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        return menuForRow?(row)
    }
}

/// A row. Gray under the mouse; a rounded gray block when selected; accent blue only for "the" track:
/// the one playing or the one shown in the player.
final class SoundRowView: NSTableRowView {
    var isHovered = false {
        didSet { if oldValue != isHovered { needsDisplay = true } }
    }

    var isCurrent = false {
        didSet {
            guard oldValue != isCurrent else { return }
            needsDisplay = true
            passBackgroundStyleToCells()
        }
    }

    private var pill: NSRect { bounds.insetBy(dx: 4, dy: 1) }

    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)   // the alternating stripes
        guard !isSelected else { return }
        let color: NSColor?
        if isCurrent {
            color = .selectedContentBackgroundColor
        } else if isHovered {
            color = NSColor.labelColor.withAlphaComponent(0.08)
        } else {
            color = nil
        }
        guard let color else { return }
        color.setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
    }

    override func drawSelection(in dirtyRect: NSRect) {
        (isCurrent ? NSColor.selectedContentBackgroundColor : NSColor.unemphasizedSelectedContentBackgroundColor).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
    }

    /// White text on the blue row; every other row, selected or not, keeps its normal text.
    override var interiorBackgroundStyle: NSView.BackgroundStyle { isCurrent ? .emphasized : .normal }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        passBackgroundStyleToCells()
    }

    private func passBackgroundStyleToCells() {
        for case let cell as NSTableCellView in subviews { cell.backgroundStyle = interiorBackgroundStyle }
    }
}

// MARK: - Cells

/// A line of text.
final class TextCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private var normalColor = NSColor.secondaryLabelColor

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.cell?.usesSingleLineMode = true
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { label.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : normalColor }
    }

    func configure(_ text: String, column: ListColumn, dimmed: Bool, tooltip: String?) {
        label.stringValue = text
        label.alignment = column.alignment
        label.lineBreakMode = column.truncation
        let appearance = ListAppearance.current
        label.font = column.monospacedDigits ? appearance.digitsFont : appearance.font
        normalColor = column.primaryText ? .labelColor : .secondaryLabelColor
        label.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : normalColor
        alphaValue = dimmed ? 0.45 : 1
        toolTip = tooltip
    }
}

/// The type's icon in its colour (a grey waveform when not classified), the name, and a "Missing" marker
/// when the file is gone.
final class NameCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "Missing")
    /// The file's audio is still in the cloud (iCloud Drive, Google Drive…).
    private let cloud = NSImageView(image: NSImage(systemSymbolName: "icloud", accessibilityDescription: "Online only") ?? NSImage())
    private var kind: SoundKind?
    private var iconWidth: NSLayoutConstraint!
    private var listAppearance: ListAppearance?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.symbolConfiguration = .init(pointSize: 12, weight: .regular)
        icon.contentTintColor = .secondaryLabelColor
        label.cell?.usesSingleLineMode = true
        label.lineBreakMode = .byTruncatingTail
        label.font = .systemFont(ofSize: 13)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.font = .systemFont(ofSize: 10, weight: .semibold)
        badge.textColor = .systemOrange
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 7
        badge.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.15).cgColor
        badge.toolTip = "The file is not where it was. Relocate it, or remove the missing files."
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        cloud.contentTintColor = .tertiaryLabelColor
        cloud.toolTip = String(localized: "Online only: its audio is in the cloud. It is listed and found by name; it is analysed once it is on the Mac (listening downloads it).")
        cloud.setContentCompressionResistancePriority(.required, for: .horizontal)
        let stack = NSStackView(views: [icon, label, cloud, badge])
        stack.orientation = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        textField = label
        iconWidth = icon.widthAnchor.constraint(equalToConstant: 16)
        NSLayoutConstraint.activate([
            iconWidth,
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -2),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet {
            label.textColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor : .labelColor
            tintIcon()
        }
    }

    private func tintIcon() {
        icon.contentTintColor = backgroundStyle == .emphasized ? .alternateSelectedControlTextColor
            : kind.map { NSColor($0.color) } ?? .secondaryLabelColor
    }

    func configure(_ sound: Sound) {
        let current = ListAppearance.current
        if listAppearance != current {
            listAppearance = current
            label.font = current.font
            icon.symbolConfiguration = .init(pointSize: current.iconSize, weight: .regular)
            iconWidth.constant = current.iconSize + 4
        }
        if kind != sound.kind || icon.image == nil {
            kind = sound.kind
            icon.image = NSImage(systemSymbolName: sound.kind?.symbol ?? "waveform", accessibilityDescription: sound.kind?.title)
            icon.toolTip = sound.kind.map { $0.title + (sound.kindInherited ? String(localized: " (from the folder)") : "") } ?? String(localized: "Not classified")
            tintIcon()
        }
        label.stringValue = sound.listName
        badge.isHidden = !sound.missing
        // only sounds not read yet can be online only: no look at the disk for the others
        cloud.isHidden = sound.missing || sound.duration != nil || !CloudFiles.isOnlineOnly(sound.path)
        alphaValue = sound.missing ? 0.45 : 1
    }
}

/// The colour label's dot.
final class LabelCell: NSTableCellView {
    private let dot = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 5
        dot.translatesAutoresizingMaskIntoConstraints = false
        addSubview(dot)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 10),
            dot.heightAnchor.constraint(equalToConstant: 10),
            dot.centerXAnchor.constraint(equalTo: centerXAnchor),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ sound: Sound) {
        dot.isHidden = sound.label == nil
        if let label = sound.label {
            dot.layer?.backgroundColor = NSColor(label.color).cgColor
            toolTip = label.title
        } else {
            toolTip = nil
        }
        alphaValue = sound.missing ? 0.45 : 1
    }
}

/// SwiftUI controls (play and star, rating, tag and menu buttons, mini waveform) inside a cell.
final class HostingCell: NSTableCellView {
    private let hosting = NSHostingView(rootView: AnyView(EmptyView()))

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        hosting.sizingOptions = []
        hosting.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: trailingAnchor),
            hosting.topAnchor.constraint(equalTo: topAnchor),
            hosting.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ view: some View, dimmed: Bool) {
        hosting.rootView = AnyView(view.font(.system(size: ListAppearance.current.textSize)))
        alphaValue = dimmed ? 0.45 : 1
    }
}
