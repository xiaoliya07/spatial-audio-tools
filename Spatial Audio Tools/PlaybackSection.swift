import SwiftUI

/// Shared section geometry: labels, controls and surfaces use the same edge.
struct PlaybackSection<Content: View>: View {
    let title: String
    @Binding var expanded: Bool
    var fullscreen = false
    var toggleFullscreen: (() -> Void)?
    var reorderGesture: AnyGesture<DragGesture.Value>?
    var moduleVerticalInset: CGFloat = 10
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            // Keep the native SceneKit host mounted while collapsing. Reusing
            // the same NSView avoids a Metal drawable teardown flash each time
            // the disclosure is toggled.
            content()
                .padding(.horizontal, reorderGesture == nil ? 0 : 12)
                .padding(.bottom, reorderGesture == nil ? 0 : moduleVerticalInset)
                .opacity(expanded ? 1 : 0)
                .frame(height: expanded ? nil : 0, alignment: .top)
                .clipped()
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
        }
    }

    private var header: some View {
        Button {
            guard !fullscreen else { return }
            withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) { expanded.toggle() }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 10)
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .opacity(fullscreen ? 0 : 1)
                Text(title).font(.callout.weight(.medium))
                Spacer(minLength: toggleFullscreen == nil ? 0 : 36)
                if reorderGesture != nil {
                    Image(systemName: "line.3.horizontal")
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                        .opacity(fullscreen ? 0.35 : 1)
                }
            }
            .frame(minHeight: reorderGesture == nil ? nil : 18)
            .padding(.horizontal, reorderGesture == nil ? 0 : 12)
            .padding(.top, reorderGesture == nil ? 0 : moduleVerticalInset)
            .padding(.bottom, reorderGesture == nil ? 0 : (expanded ? 4 : moduleVerticalInset))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .highPriorityGesture(reorderGesture ?? AnyGesture(DragGesture()),
                             including: fullscreen || reorderGesture == nil ? .none : .all)
        .accessibilityLabel(title)
        .accessibilityValue(fullscreen || expanded ? "已展开" : "已折叠")
        .overlay(alignment: .trailing) {
            if let toggleFullscreen {
                let label = fullscreen ? "退出全屏 3D 监视器" : "全屏 3D 监视器"
                Button(action: toggleFullscreen) {
                    Image(systemName: fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                        .frame(width: 28, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(label)
                .accessibilityLabel(label)
                .keyboardShortcut(fullscreen ? KeyboardShortcut(.escape, modifiers: []) : nil)
                .padding(.trailing, reorderGesture == nil ? 0 : 40)
            }
        }
    }
}
