import AppKit
import SwiftUI

enum SpeakerLayoutViewMode { case room, renderer }

/// SwiftUI's segmented Picker doesn't expose AppKit's view-switching role.
/// Let the native control draw its glass and selection rather than stacking materials.
struct SpeakerLayoutModePicker: NSViewRepresentable {
    @Binding var selection: SpeakerLayoutViewMode
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> StableSegmentedControl {
        let control = StableSegmentedControl(labels: ["Room", "Renderer"], trackingMode: .selectOne,
                                         target: context.coordinator,
                                         action: #selector(Coordinator.selectMode(_:)))
        control.segmentStyle = .rounded
        control.segmentDistribution = .fillEqually
        control.isContinuous = true
        if #available(macOS 26.0, *) {
            control.fixedControlSize = .extraLarge
            control.borderShape = .capsule
        }
        control.font = .systemFont(ofSize: 15, weight: .medium)
        if #available(macOS 27.0, *) {
            control.role = .tabs
        }
        control.setToolTip("显示房间扬声器布局", forSegment: 0)
        control.setToolTip("显示 Renderer 监视器", forSegment: 1)
        control.setAccessibilityLabel("扬声器布局视图")
        control.setAccessibilityIdentifier("speakerLayoutModePicker")
        return control
    }

    func updateNSView(_ control: StableSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        let segment = selection == .room ? 0 : 1
        if control.selectedSegment != segment {
            control.selectedSegment = segment
        }
        control.isEnabled = isEnabled
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StableSegmentedControl,
                      context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 244, height: 36)
    }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<SpeakerLayoutViewMode>

        init(selection: Binding<SpeakerLayoutViewMode>) { self.selection = selection }

        @objc func selectMode(_ sender: NSSegmentedControl) {
            guard sender.isEnabled else { return }
            let mode: SpeakerLayoutViewMode
            switch sender.selectedSegment {
            case 0: mode = .room
            case 1: mode = .renderer
            default: return
            }
            guard selection.wrappedValue != mode else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            selection.wrappedValue = mode
        }
    }
}
