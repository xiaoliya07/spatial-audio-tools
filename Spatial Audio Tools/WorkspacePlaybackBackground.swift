import SwiftUI

/// Shade the shared window backdrop without restarting its gradient per pane.
struct WorkspaceColumnShade: ViewModifier {
    var sidebar: Bool
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.background {
            Color.black
                .opacity(colorScheme == .dark ? (sidebar ? 0.16 : 0.08) : (sidebar ? 0.055 : 0.025))
                .ignoresSafeArea(.container, edges: .vertical)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

/// Keep playback observation inside the background, away from the workspace's
/// split-column roots and their unrelated controls.
struct WorkspacePlaybackBackground: ViewModifier {
    static let storageKey = "workspaceFollowsPlaybackBackground"
    var player: PlaybackModel
    @AppStorage(Self.storageKey) private var enabled = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.background {
            WorkspaceArtworkTint(player: player, active: enabled)
                .opacity(enabled ? 1 : 0)
                .animation(.easeInOut(duration: reduceMotion ? 0.18 : 0.65), value: enabled)
        }
    }
}

private struct WorkspaceArtworkTint: View {
    @ObservedObject var player: PlaybackModel
    var active: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        ZStack {
            Color(nsColor: .windowBackgroundColor)
            PlaybackArtworkBackground(artwork: player.file.flatMap { player.artwork[$0] }, trackID: player.file,
                    isEmpty: player.file == nil,
                    playing: player.playing && !player.paused, active: active)
                    // A restrained tint leaves the native gray/white surface
                    // dominant in either appearance, including bright covers.
                    .opacity(contrast == .increased ? 0.10 : (colorScheme == .dark ? 0.32 : 0.20))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
