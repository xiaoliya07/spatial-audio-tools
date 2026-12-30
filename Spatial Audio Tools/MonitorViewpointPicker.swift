import AppKit
import SwiftUI

/// SwiftUI writes its environment control size after updating a representable.
/// Keep sizing owned by this native control throughout event tracking and redraws.
final class StableSegmentedControl: NSSegmentedControl {
    var fixedControlSize: NSControl.ControlSize = .large {
        didSet {
            super.controlSize = fixedControlSize
            invalidateIntrinsicContentSize()
        }
    }

    override var controlSize: NSControl.ControlSize {
        get { super.controlSize }
        set { super.controlSize = fixedControlSize }
    }
}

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
            .shadow(color: .black.opacity(MonitorSurfaceShadowStyle.opacity),
                    radius: MonitorSurfaceShadowStyle.radius,
                    y: MonitorSurfaceShadowStyle.verticalOffset)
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

/// Use the system segmented control for camera view switching, including its glass.
struct MonitorViewpointPicker: NSViewRepresentable {
    let titles: [String]
    let selection: String?
    var accessibilityTitle = "空间视图角度"
    var identifier = "monitorViewpointPicker"
    var toolTipKey = "切换到%@视角"
    let select: (String) -> Void
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> StableSegmentedControl {
        let control = StableSegmentedControl(labels: titles, trackingMode: .selectOne,
                                         target: context.coordinator,
                                         action: #selector(Coordinator.selectViewpoint(_:)))
        control.font = .systemFont(ofSize: 12, weight: .medium)
        control.segmentStyle = .rounded
        control.segmentDistribution = .fillEqually
        control.fixedControlSize = .large
        control.isContinuous = true
        if #available(macOS 26.0, *) {
            control.borderShape = .capsule
        }
        if #available(macOS 27.0, *) {
            control.role = .tabs
        }
        control.setAccessibilityLabel(WorkspaceLanguage.text(accessibilityTitle, locale: context.environment.locale))
        control.setAccessibilityIdentifier(identifier)
        return control
    }

    func updateNSView(_ control: StableSegmentedControl, context: Context) {
        let locale = context.environment.locale
        control.setAccessibilityLabel(WorkspaceLanguage.text(accessibilityTitle, locale: locale))
        context.coordinator.titles = titles
        context.coordinator.select = select
        context.coordinator.selection = selection
        if control.segmentCount != titles.count {
            control.segmentCount = titles.count
        }
        for (index, key) in titles.enumerated() {
            let title = WorkspaceLanguage.text(key, locale: locale)
            if control.label(forSegment: index) != title {
                control.setLabel(title, forSegment: index)
            }
            let help = String(format: WorkspaceLanguage.text(toolTipKey, locale: locale), title)
            if control.toolTip(forSegment: index) != help {
                control.setToolTip(help, forSegment: index)
            }
        }
        let selectedSegment = selection.flatMap { titles.firstIndex(of: $0) } ?? -1
        if control.selectedSegment != selectedSegment {
            // Dragging the scene also changes the selection. Give those updates
            // the same native glass motion as clicks on the segmented control.
            let animate = !reduceMotion && control.window != nil
                && control.selectedSegment >= 0 && selectedSegment >= 0
            NSAnimationContext.runAnimationGroup({ animation in
                animation.duration = animate ? 0.24 : 0
                animation.allowsImplicitAnimation = animate
                if animate { control.animator().selectedSegment = selectedSegment }
                else { control.selectedSegment = selectedSegment }
            }, completionHandler: nil)
        }
        control.isEnabled = isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StableSegmentedControl,
                      context: Context) -> CGSize? {
        // Give each camera choice more horizontal room while keeping the compact height.
        let font = nsView.font ?? .systemFont(ofSize: 12, weight: .medium)
        let width = titles.reduce(CGFloat(6)) { total, title in
            let label = WorkspaceLanguage.text(title, locale: context.environment.locale)
            return total + max(30, (label as NSString).size(withAttributes: [.font: font]).width) + 24
        }
        return CGSize(width: ceil(width), height: 34)
    }

    @MainActor final class Coordinator: NSObject {
        var titles: [String] = []
        var select: (String) -> Void = { _ in }
        var selection: String?

        @objc func selectViewpoint(_ sender: NSSegmentedControl) {
            guard sender.isEnabled, titles.indices.contains(sender.selectedSegment) else { return }
            let title = titles[sender.selectedSegment]
            guard title != selection else { return }
            selection = title
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            select(title)
        }
    }
}
