import AppKit
import AVFoundation
import CoreAudioKit
import SwiftUI

/// The window of the master's plug-in, with the plug-in's own interface. Closing it keeps the plug-in's
/// settings for the next launch.
final class PluginWindow: NSObject, NSWindowDelegate {
    static let shared = PluginWindow()
    private var window: NSWindow?
    private weak var player: AudioPlayer?

    func show(_ player: AudioPlayer) {
        if let window {
            window.makeKeyAndOrderFront(nil)
            return
        }
        guard let unit = player.pluginUnit else { return }
        self.player = player
        let title = player.pluginName ?? String(localized: "Plug-in")
        unit.requestViewController { controller in
            let box = ControllerBox(controller)
            DispatchQueue.main.async { self.open(box.controller, title: title) }
        }
    }

    private func open(_ controller: NSViewController?, title: String) {
        let content = controller ?? NSHostingController(rootView:
            Text("“\(title)” has no window of its own.").padding(30))
        let size = controller?.preferredContentSize ?? .zero
        let window = NSPanel(
            contentRect: NSRect(origin: .zero, size: size.width > 0 && size.height > 0 ? size : NSSize(width: 420, height: 240)),
            styleMask: [.titled, .closable, .resizable, .utilityWindow], backing: .buffered, defer: false)
        window.title = title
        window.contentViewController = content
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }

    func close() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        player?.savePluginState()
        window?.delegate = nil
        window = nil
    }
}

/// Carries the plug-in's view controller from the callback's thread to the main one.
private struct ControllerBox: @unchecked Sendable {
    let controller: NSViewController?
    init(_ controller: NSViewController?) { self.controller = controller }
}
