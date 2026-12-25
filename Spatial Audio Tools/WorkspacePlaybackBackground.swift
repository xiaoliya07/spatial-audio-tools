import Combine
import SwiftUI

struct WorkspaceLightContentBackground: View {
    let player: PlaybackModel
    let followsPlayback: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hasTrack = false

    var body: some View {
        Color.white
            .opacity(followsPlayback && hasTrack ? 0 : 1)
            .animation(.easeInOut(duration: reduceMotion ? 0.18 : 0.65), value: followsPlayback && hasTrack)
            .onReceive(player.$file.map { $0 != nil }.removeDuplicates()) { hasTrack = $0 }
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
                    .opacity(contrast == .increased ? 0.10 : (colorScheme == .dark ? 0.32 : 0.20))
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
