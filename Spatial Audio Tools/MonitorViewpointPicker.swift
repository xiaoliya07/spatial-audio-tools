import SwiftUI

/// Keep the camera bar outside the flipping surface, close to the visible room.
struct FullWindowMonitorStage<Scene: View, Controls: View>: View {
    @ViewBuilder var scene: () -> Scene
    @ViewBuilder var controls: () -> Controls
    var controlsHorizontalOffset: CGFloat = 0
    @Environment(\.playbackPresentationAngle) private var presentationAngle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsControls = false

    var body: some View {
        scene()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .offset(y: 24)
            .shadow(color: .black.opacity(0.22), radius: 18, y: 12)
            .modifier(PlaybackFlipSurface())
            .overlay {
                GeometryReader { viewport in
                    controls()
                        .frame(maxWidth: .infinity)
                        .offset(x: controlsHorizontalOffset)
                        .padding(.top, max(8, (viewport.size.height - 34) * 0.09 - 24))
                        .opacity(showsControls ? 1 : 0)
                        .allowsHitTesting(showsControls)
                        .accessibilityHidden(!showsControls)
                        .animation(.easeInOut(duration: 0.2), value: showsControls)
                }
            }
            .task(id: presentationAngle == 0) {
                showsControls = false
                guard presentationAngle == 0 else { return }
                do {
                    try await Task.sleep(for: .seconds(reduceMotion ? 0.18 : 0.64))
                } catch { return }
                guard !Task.isCancelled else { return }
                showsControls = true
            }
    }
}

/// One floating glass surface for the monitor's camera presets.
struct MonitorViewpointPicker: View {
    let titles: [String]
    let selection: String?
    let select: (String) -> Void
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        surface
            .fixedSize()
            .accessibilityElement(children: .contain)
            .accessibilityLabel("空间视图角度")
    }

    @ViewBuilder private var surface: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer {
                segments.glassEffect(.regular, in: Capsule())
            }
        } else if reduceTransparency {
            segments.background(Color(nsColor: .windowBackgroundColor), in: Capsule())
        } else {
            segments.background(.regularMaterial, in: Capsule())
        }
    }

    private var segments: some View {
        HStack(spacing: 0) {
            ForEach(titles, id: \.self) { title in
                Button { select(title) } label: {
                    Text(title)
                        .font(.system(size: 12, weight: selection == title ? .semibold : .medium))
                        .foregroundStyle(selection == title ? .primary : .secondary)
                        .frame(minWidth: 30, minHeight: 28)
                        .padding(.horizontal, 7)
                        .background {
                            if selection == title {
                                Capsule().fill(.primary.opacity(0.14))
                                    .matchedGeometryEffect(id: "viewpoint", in: highlight)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help("切换到\(title)视角")
                .accessibilityLabel(title)
                .accessibilityValue(selection == title ? "已选择" : "未选择")
            }
        }
        .padding(3)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: selection)
    }
}
