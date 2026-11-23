import SwiftUI

/// The app has one library and one player. Views reach them through these keys rather than through
/// `@Environment(Type.self)`: that form traps ("No Observable object of type … found") whenever SwiftUI
/// builds a view in a hosting view that did not inherit the environment (table cells, menus, popovers,
/// drag previews). With a shared default value a view always finds the right object.
extension LibraryViewModel {
    static let shared = LibraryViewModel()
}

extension AudioPlayer {
    static let shared = AudioPlayer()
}

extension PlayerDisplay {
    static let shared = PlayerDisplay()
}

extension EnvironmentValues {
    @Entry var library: LibraryViewModel = .shared
    @Entry var player: AudioPlayer = .shared
    @Entry var display: PlayerDisplay = .shared
}

/// What the menu bar needs from the window in front: Show in Finder (⌘R) for the selected sounds.
struct RevealSelectionKey: FocusedValueKey {
    typealias Value = () -> Void
}

/// And Get Info (⌘I) for them.
struct InfoSelectionKey: FocusedValueKey {
    typealias Value = () -> Void
}

extension FocusedValues {
    var revealSelection: (() -> Void)? {
        get { self[RevealSelectionKey.self] }
        set { self[RevealSelectionKey.self] = newValue }
    }

    var infoSelection: (() -> Void)? {
        get { self[InfoSelectionKey.self] }
        set { self[InfoSelectionKey.self] = newValue }
    }
}
