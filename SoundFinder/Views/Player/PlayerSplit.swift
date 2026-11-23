import AppKit
import SwiftUI

/// The list with the player under it. The player opens when a sound is selected (or starts playing) and
/// closes when nothing is selected, or, with "Hide the player automatically" on, 30 seconds after it last played or
/// was touched. Its height is kept.
struct PlayerSplit<Content: View>: View {
    let sound: Sound?
    @ViewBuilder let content: Content
    @Environment(\.player) private var player
    @State private var isOpen = false
    @State private var clock = ActivityClock()
    @AppStorage(Prefs.playerHeight) private var height = 190.0
    @AppStorage(Prefs.playerAutoHide) private var autoHide = false

    private static var idleLimit: TimeInterval { 30 }

    var body: some View {
        GeometryReader { geometry in
            let maximum = max(geometry.size.height - 120, 150)
            VStack(spacing: 0) {
                content
                    .frame(maxHeight: .infinity)
                if isOpen, sound != nil {
                    SplitHandle(height: $height, range: 150...maximum)
                    PlayerPane(sound: sound)
                        .frame(height: min(max(height, 150), maximum))
                        .onContinuousHover { _ in clock.touch() }
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .clipped()
        }
        .animation(.smooth(duration: 0.28), value: isOpen)
        .onAppear { isOpen = sound != nil }
        .onChange(of: sound?.id) {
            clock.touch()
            isOpen = sound != nil
        }
        .onChange(of: player.isPlaying) {
            clock.touch()
            if player.isPlaying, sound != nil { isOpen = true }
        }
        .task(id: isOpen && autoHide) {
            while isOpen, autoHide, !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                if autoHide, !player.isPlaying, clock.idle > Self.idleLimit { isOpen = false }
            }
        }
        .onChange(of: autoHide) {
            clock.touch()
            if !autoHide, sound != nil { isOpen = true }
        }
    }
}

/// The line between the list and the player: drag it to change the player's height.
private struct SplitHandle: View {
    @Binding var height: Double
    let range: ClosedRange<Double>
    @State private var startHeight: Double?

    var body: some View {
        Divider()
            .frame(height: 1)
            .overlay {
                Color.clear
                    .frame(height: 7)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                    }
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in
                            let start = startHeight ?? min(max(height, range.lowerBound), range.upperBound)
                            startHeight = start
                            height = min(max(start - value.translation.height, range.lowerBound), range.upperBound)
                        }
                        .onEnded { _ in startHeight = nil })
            }
    }
}

/// When the player was last used; not observed, so moving the mouse over it redraws nothing.
private final class ActivityClock {
    private var last = Date()
    func touch() { last = Date() }
    var idle: TimeInterval { Date().timeIntervalSince(last) }
}
