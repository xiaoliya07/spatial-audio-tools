import SwiftUI

private struct PlaybackPresentationAngleKey: EnvironmentKey {
    static let defaultValue = 0.0
}

private struct PlaybackFlipVerticalKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var playbackFlipVertical: Bool {
        get { self[PlaybackFlipVerticalKey.self] }
        set { self[PlaybackFlipVerticalKey.self] = newValue }
    }
    var playbackPresentationAngle: Double {
        get { self[PlaybackPresentationAngleKey.self] }
        set { self[PlaybackPresentationAngleKey.self] = newValue }
    }
}

/// Animate the surface itself; controls read only the destination angle.
private struct PlaybackRotatingFace: ViewModifier, @MainActor Animatable {
    var angle: Double
    var vertical: Bool

    var animatableData: Double {
        get { angle }
        set { angle = newValue }
    }

    func body(content: Content) -> some View {
        content
            .rotation3DEffect(.degrees(angle), axis: (x: vertical ? 1 : 0, y: vertical ? 0 : 1, z: 0), perspective: 0.65)
            .opacity(abs(angle) < 90 ? 1 : 0)
    }
}

/// Each face disappears at the edge of the turn, keeping text from appearing mirrored.
struct PlaybackFlipSurface: ViewModifier {
    @Environment(\.playbackPresentationAngle) private var angle
    @Environment(\.playbackFlipVertical) private var vertical
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if reduceMotion {
            content.opacity(angle == 0 ? 1 : 0)
        } else {
            content.modifier(PlaybackRotatingFace(angle: angle, vertical: vertical))
        }
    }
}
