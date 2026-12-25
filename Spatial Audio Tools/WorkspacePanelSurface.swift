import SwiftUI

/// Match the quiet translucent settings groups when artwork fills the window.
struct WorkspacePanelSurface: View {
    var fallback: Color
    var cornerRadius: CGFloat
    @AppStorage(WorkspacePlaybackBackground.storageKey) private var followsPlaybackBackground = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(followsPlaybackBackground && !reduceTransparency
                ? Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.035)
                : fallback)
    }
}
