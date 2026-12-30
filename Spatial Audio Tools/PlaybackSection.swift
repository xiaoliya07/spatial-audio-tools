import SwiftUI

/// Shared section geometry: labels, controls and surfaces use the same edge.
struct PlaybackSection<Content: View>: View {
    let title: String
    @Binding var expanded: Bool
    var fullscreen = false
    var toggleFullscreen: (() -> Void)?
    var reorderGesture: AnyGesture<DragGesture.Value>?
    var moduleVerticalInset: CGFloat = 10
    var headerAccessory: AnyView?
    var trailingAccessory: AnyView?
    var contentTopOverflow: CGFloat = 0
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.zIndex(1)
            // Keep the native SceneKit host mounted while collapsing. Reusing
            // the same NSView avoids a Metal drawable teardown flash each time
            // the disclosure is toggled.
            content()
                .padding(.horizontal, reorderGesture == nil ? 0 : 12)
                .padding(.bottom, reorderGesture == nil ? 0 : moduleVerticalInset)
                .opacity(expanded ? 1 : 0)
                .frame(height: expanded ? nil : 0, alignment: .top)
                .mask {
                    Rectangle().padding(.top, expanded ? -contentTopOverflow : 0)
                }
                .allowsHitTesting(expanded)
                .accessibilityHidden(!expanded)
        }
    }

    @ViewBuilder private var header: some View {
        if expanded, let headerAccessory {
            ViewThatFits(in: .horizontal) {
                ZStack {
                    disclosureRow
                    headerAccessory.padding(.horizontal, 148)
                }
                VStack(spacing: 0) {
                    disclosureRow
                    headerAccessory.padding(.bottom, moduleVerticalInset)
                }
            }
        } else {
            disclosureRow
        }
    }

    private var disclosureRow: some View {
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
                Text(LocalizedStringKey(title)).font(.callout.weight(.medium))
                Spacer(minLength: 0)
                if expanded && trailingAccessory != nil && toggleFullscreen != nil {
                    Color.clear.frame(width: 132, height: 1)
                } else if toggleFullscreen != nil || trailingAccessory != nil {
                    Color.clear.frame(width: 36, height: 1)
                }
                if reorderGesture != nil {
                    headerIcon("line.3.horizontal")
                        .opacity(fullscreen ? 0.35 : 1)
                }
            }
            .frame(minHeight: expanded && headerAccessory != nil ? 28 : (reorderGesture == nil ? nil : 18))
            .padding(.horizontal, reorderGesture == nil ? 0 : 12)
            .padding(.top, reorderGesture == nil ? 0 : moduleVerticalInset)
            .padding(.bottom, reorderGesture == nil ? 0 : moduleVerticalInset)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .highPriorityGesture(reorderGesture ?? AnyGesture(DragGesture()),
                             including: fullscreen || reorderGesture == nil ? .none : .all)
        .accessibilityLabel(Text(LocalizedStringKey(title)))
        .accessibilityValue(fullscreen || expanded ? "已展开" : "已折叠")
        .overlay(alignment: .trailing) {
            HStack(spacing: 12) {
                if expanded, let trailingAccessory {
                    trailingAccessory
                }
                if let toggleFullscreen {
                    let label = fullscreen ? "退出全屏 3D 监视器" : "全屏 3D 监视器"
                    Button(action: toggleFullscreen) {
                        headerIcon(fullscreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(Text(LocalizedStringKey(label)))
                    .accessibilityLabel(Text(LocalizedStringKey(label)))
                    .keyboardShortcut(fullscreen ? KeyboardShortcut(.escape, modifiers: []) : nil)
                }
            }
            .padding(.trailing, reorderGesture == nil ? 0 : 40)
        }
    }

    private func headerIcon(_ symbol: String) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 18)
    }
}

struct PlaybackMonitorEdgeFade: ViewModifier {
    func body(content: Content) -> some View {
        content
            .mask {
                GeometryReader { geometry in
                    let fade = min(0.25, 18 / max(1, geometry.size.width))
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: fade),
                        .init(color: .black, location: 1 - fade),
                        .init(color: .clear, location: 1)
                    ], startPoint: .leading, endPoint: .trailing)
                }
            }
            .mask {
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 18)
                }
            }
    }
}
