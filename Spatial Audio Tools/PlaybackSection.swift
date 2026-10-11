import SwiftUI

/// Shared section geometry: labels, controls and surfaces use the same edge.
struct PlaybackSection<Content: View>: View {
    let title: String
    @Binding var expanded: Bool
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { expanded.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold)).frame(width: 10)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                    Text(title).font(.callout.weight(.medium))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            // Keep the native SceneKit host mounted while collapsing. Reusing
            // the same NSView avoids a Metal drawable teardown flash each time
            // the disclosure is toggled.
            content()
                .opacity(expanded ? 1 : 0)
                .frame(height: expanded ? nil : 0, alignment: .top)
                .clipped()
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
        }
    }
}
