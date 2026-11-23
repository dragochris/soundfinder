import AppKit
import SwiftUI

/// A slider that goes back to its starting value on a double click, as the master fader does. The Mac's own slider
/// underneath (SwiftUI's `Slider` keeps its clicks to itself, so a double click cannot be caught on it).
struct ResettableSlider: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double?
    /// Where a double click puts it.
    let reset: Double

    init(value: Binding<Double>, in range: ClosedRange<Double>, step: Double? = nil, reset: Double) {
        _value = value
        self.range = range
        self.step = step
        self.reset = reset
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> DoubleClickSlider {
        let slider = DoubleClickSlider(value: value, minValue: range.lowerBound, maxValue: range.upperBound,
                                       target: context.coordinator, action: #selector(Coordinator.moved(_:)))
        slider.isContinuous = true
        slider.onDoubleClick = { [coordinator = context.coordinator] in coordinator.resetValue() }
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: DoubleClickSlider, context: Context) {
        context.coordinator.parent = self
        slider.minValue = range.lowerBound
        slider.maxValue = range.upperBound
        if slider.doubleValue != value { slider.doubleValue = value }
        slider.isEnabled = context.environment.isEnabled
        slider.controlSize = switch context.environment.controlSize {
        case .mini: .mini
        case .small: .small
        case .large, .extraLarge: .large
        default: .regular
        }
    }

    final class Coordinator: NSObject {
        var parent: ResettableSlider

        init(_ parent: ResettableSlider) { self.parent = parent }

        @objc func moved(_ sender: NSSlider) {
            var newValue = sender.doubleValue
            if let step = parent.step, step > 0 {
                newValue = parent.range.lowerBound + ((newValue - parent.range.lowerBound) / step).rounded() * step
            }
            parent.value = newValue
        }

        func resetValue() { parent.value = parent.reset }
    }
}

final class DoubleClickSlider: NSSlider {
    var onDoubleClick: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, let onDoubleClick {
            onDoubleClick()
            return
        }
        super.mouseDown(with: event)
    }
}
