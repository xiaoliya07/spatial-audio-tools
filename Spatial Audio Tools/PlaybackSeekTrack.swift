import AppKit
import SwiftUI

/// A thin progress line with a handle only while scrubbing. The decoder receives
/// one seek on release; keyboard and accessibility adjustments commit immediately.
struct PlaybackSeekTrack: View {
    @Binding var value: Double
    let maximum: Double
    var trackHeight: CGFloat = 3
    var onEditingChanged: (Bool) -> Void
    var onHoverPositionChanged: (Double?) -> Void = { _ in }
    @Environment(\.isEnabled) private var isEnabled
    @State private var editing = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fraction = min(1, max(0, value / max(1, maximum)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.18)).frame(height: trackHeight)
                Capsule().fill(Color.primary.opacity(isEnabled ? 0.8 : 0.3))
                    .frame(width: width * fraction, height: trackHeight)
                if editing {
                    Circle().fill(Color.primary)
                        .frame(width: 8, height: 8)
                        .offset(x: min(max(0, width * fraction - 4), max(0, width - 8)))
                }
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let location):
                    onHoverPositionChanged(isEnabled ? position(location.x, width: width) : nil)
                case .ended:
                    onHoverPositionChanged(nil)
                }
            }
            .overlay {
                PlaybackSeekPointerSurface(enabled: isEnabled,
                    begin: {
                        editing = true
                        onEditingChanged(true)
                    }, move: { fraction in
                        value = fraction * max(0, maximum)
                    }, end: {
                        editing = false
                        onEditingChanged(false)
                    }, cancel: { editing = false }, adjust: adjust)
            }
        }
        .frame(height: 20)
        .onDisappear { onHoverPositionChanged(nil) }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { onHoverPositionChanged(nil) }
        }
        .focusable(isEnabled)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { adjust(-5); return .handled }
        .onKeyPress(.rightArrow) { adjust(5); return .handled }
        .accessibilityElement(children: .ignore)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: adjust(5)
            case .decrement: adjust(-5)
            @unknown default: break
            }
        }
    }

    private func position(_ x: CGFloat, width: CGFloat) -> Double {
        PlaybackSliderValues.seekPosition(x: Double(x), width: Double(width), duration: maximum)
    }

    private func adjust(_ seconds: Double) {
        guard isEnabled else { return }
        onEditingChanged(true)
        value = min(maximum, max(0, value + seconds))
        onEditingChanged(false)
    }
}


/// Track only events delivered to this progress line. Native responder tracking
/// survives SwiftUI focus changes and parent refreshes during a pointer drag.
private struct PlaybackSeekPointerSurface: NSViewRepresentable {
    var enabled: Bool
    var begin: () -> Void
    var move: (Double) -> Void
    var end: () -> Void
    var cancel: () -> Void
    var adjust: (Double) -> Void

    func makeNSView(context: Context) -> PlaybackSeekPointerView { PlaybackSeekPointerView() }
    func updateNSView(_ view: PlaybackSeekPointerView, context: Context) {
        view.begin = begin; view.move = move; view.end = end
        view.cancel = cancel; view.adjust = adjust
        view.enabled = enabled
        if !enabled { view.cancelTracking() }
    }
    static func dismantleNSView(_ view: PlaybackSeekPointerView, coordinator: ()) { view.cancelTracking() }
}

private final class PlaybackSeekPointerView: NSView {
    var enabled = true
    var begin: () -> Void = {}
    var move: (Double) -> Void = { _ in }
    var end: () -> Void = {}
    var cancel: () -> Void = {}
    var adjust: (Double) -> Void = { _ in }
    private var tracking = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }
    override var mouseDownCanMoveWindow: Bool { false }
    override var acceptsFirstResponder: Bool { enabled }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { enabled }

    override func mouseDown(with event: NSEvent) {
        guard enabled else { return }
        window?.makeFirstResponder(self)
        tracking = true
        begin()
        updatePosition(event)
    }
    override func mouseDragged(with event: NSEvent) {
        guard tracking else { return }
        updatePosition(event)
    }
    override func mouseUp(with event: NSEvent) {
        guard tracking else { return }
        updatePosition(event)
        tracking = false
        end()
    }
    override func keyDown(with event: NSEvent) {
        guard enabled else { super.keyDown(with: event); return }
        switch event.keyCode {
        case 123: adjust(-5)
        case 124: adjust(5)
        default: super.keyDown(with: event)
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { cancelTracking() }
    }
    func cancelTracking() {
        guard tracking else { return }
        tracking = false
        cancel()
    }
    private func updatePosition(_ event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        move(min(1, max(0, (point.x - bounds.minX) / max(1, bounds.width))))
    }
}
