import AppKit
import SwiftUI

/// AppKit owns pointer tracking while the shared player owns the actual gain.
/// Incoming SwiftUI updates must not reset the knob during a mouse drag.
/// Use only this slider's responder events; window-wide monitors steal clicks
/// from sibling SwiftUI controls in the full-window hosting hierarchy.
struct PlaybackVolumeSlider: NSViewRepresentable {
    @Binding var volume: Double
    var reduceMotion = false

    func makeNSView(context: Context) -> PlaybackVolumeSliderControl {
        let slider = PlaybackVolumeSliderControl()
        updateNSView(slider, context: context)
        return slider
    }

    func updateNSView(_ slider: PlaybackVolumeSliderControl, context: Context) {
        slider.onChange = { proposed in
            volume = PlaybackSliderValues.snappedVolume(proposed)
        }
        slider.setVolume(volume, animated: !reduceMotion)
        slider.updateDescription(volume)
    }

    static func dismantleNSView(_ slider: PlaybackVolumeSliderControl, coordinator: ()) {
        slider.detach()
    }
}

final class PlaybackVolumeSliderControl: NSSlider {
    var onChange: (Double) -> Void = { _ in }
    private(set) var trackingPointer = false
    private var pointerOffset: CGFloat = 0
    private var knobTravel: ClosedRange<CGFloat> = 0...1
    private var animationTimer: Timer?
    private var volumeAnimation: (start: Double, target: Double, timestamp: TimeInterval)?
    private var modelVolume: Double?

    init() {
        super.init(frame: .zero)
        minValue = 0
        maxValue = PlaybackSliderValues.maximumVolume
        doubleValue = PlaybackSliderValues.defaultVolume
        controlSize = .small
        trackFillColor = .white.withAlphaComponent(0.8)
        isContinuous = true
        target = self
        action = #selector(changeVolume)
        setAccessibilityLabel("音量")
    }

    required init?(coder: NSCoder) { fatalError("Use init()") }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let sliderCell = cell as? NSSliderCell else { return }
        window?.makeFirstResponder(self)
        animationTimer?.invalidate()
        animationTimer = nil
        volumeAnimation = nil
        let point = convert(event.locationInWindow, from: nil)
        let knob = sliderCell.knobRect(flipped: isFlipped)
        pointerOffset = knob.contains(point) ? point.x - knob.midX : 0
        let halfKnob = knob.width / 2
        knobTravel = (bounds.minX + halfKnob)...max(bounds.minX + halfKnob, bounds.maxX - halfKnob)
        trackingPointer = true
        updateVolume(at: point)
    }

    // Use responder events instead of NSSliderCell's nested tracking loop.
    // The full-window host can keep refreshing without interrupting the drag.
    override func mouseDragged(with event: NSEvent) {
        guard trackingPointer else { return }
        updateVolume(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        guard trackingPointer else { return }
        updateVolume(at: convert(event.locationInWindow, from: nil))
        trackingPointer = false
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        detach()
    }

    func detach() {
        animationTimer?.invalidate()
        animationTimer = nil
        volumeAnimation = nil
        if let modelVolume { doubleValue = modelVolume }
        trackingPointer = false
    }

    func setVolume(_ volume: Double, animated: Bool) {
        let previous = modelVolume
        modelVolume = volume
        guard !trackingPointer, previous != volume else { return }
        animationTimer?.invalidate()
        animationTimer = nil
        guard animated, let previous, (previous == 0) != (volume == 0) else {
            doubleValue = volume
            return
        }
        volumeAnimation = (doubleValue, volume, CACurrentMediaTime())
        let timer = Timer(timeInterval: 1 / 60, target: self, selector: #selector(animateVolume), userInfo: nil, repeats: true)
        animationTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func animateVolume() {
        guard let animation = volumeAnimation else { return }
        let fraction = min(1, (CACurrentMediaTime() - animation.timestamp) / 0.22)
        let blend = fraction * fraction * (3 - 2 * fraction)
        doubleValue = animation.start + (animation.target - animation.start) * blend
        if fraction == 1 {
            animationTimer?.invalidate()
            animationTimer = nil
            volumeAnimation = nil
        }
    }

    private func updateVolume(at point: NSPoint) {
        let travel = max(1, knobTravel.upperBound - knobTravel.lowerBound)
        let fraction = min(1, max(0, (point.x - pointerOffset - knobTravel.lowerBound) / travel))
        doubleValue = minValue + Double(fraction) * (maxValue - minValue)
        sendAction(action, to: target)
    }

    @objc private func changeVolume() {
        let volume = PlaybackSliderValues.snappedVolume(doubleValue)
        doubleValue = volume
        updateDescription(volume)
        onChange(volume)
    }

    func updateDescription(_ volume: Double) {
        let text = "\(Int((volume * 100).rounded()))%"
        toolTip = "音量 \(text)"
        setAccessibilityValueDescription(text)
    }
}
