import SwiftUI

/// Shared section geometry: labels, controls and surfaces use the same edge.
struct PlaybackSection<Content: View>: View {
    let title: String
    @Binding var expanded: Bool
    var fullscreen = false
    var toggleFullscreen: (() -> Void)?
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button {
                    guard !fullscreen else { return }
                    withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold)).frame(width: 10)
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .opacity(fullscreen ? 0 : 1)
                        Text(title).font(.callout.weight(.medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title)
                .accessibilityValue(expanded ? "已展开" : "已折叠")
                if let toggleFullscreen {
                    if fullscreen {
                        Button(action: toggleFullscreen) {
                            Image(systemName: "arrow.down.right.and.arrow.up.left")
                                .frame(width: 28, height: 24)
                        }
                        .buttonStyle(.plain)
                        .help("退出全窗口 3D 监视器（Esc）")
                        .accessibilityLabel("退出全窗口 3D 监视器")
                        .keyboardShortcut(.escape, modifiers: [])
                    } else {
                        Button(action: toggleFullscreen) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .frame(width: 28, height: 24)
                        }
                        .buttonStyle(.plain)
                        .help("全窗口 3D 监视器")
                        .accessibilityLabel("全窗口 3D 监视器")
                    }
                }
            }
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
