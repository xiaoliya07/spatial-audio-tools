import SwiftUI

/// A thin progress line with a handle only while scrubbing. The decoder receives
/// one seek on release; keyboard and accessibility adjustments commit immediately.
struct PlaybackSeekTrack: View {
    @Binding var value: Double
    let maximum: Double
    var onEditingChanged: (Bool) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var editing = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let fraction = min(1, max(0, value / max(1, maximum)))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.18)).frame(height: 3)
                Capsule().fill(Color.primary.opacity(isEnabled ? 0.8 : 0.3))
                    .frame(width: width * fraction, height: 3)
                if editing {
                    Circle().fill(Color.primary)
                        .frame(width: 8, height: 8)
                        .offset(x: min(max(0, width * fraction - 4), max(0, width - 8)))
                }
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { gesture in
                    guard isEnabled else { return }
                    if !editing { editing = true; onEditingChanged(true) }
                    value = position(gesture.location.x, width: width)
                }
                .onEnded { gesture in
                    guard editing else { return }
                    value = position(gesture.location.x, width: width)
                    editing = false
                    onEditingChanged(false)
                })
        }
        .frame(height: 20)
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
        min(maximum, max(0, Double(x / max(1, width)) * maximum))
    }

    private func adjust(_ seconds: Double) {
        guard isEnabled else { return }
        onEditingChanged(true)
        value = min(maximum, max(0, value + seconds))
        onEditingChanged(false)
    }
}
