import AppKit
import SwiftUI

enum SpeakerLayoutViewMode { case room, renderer }

/// SwiftUI's segmented Picker doesn't expose AppKit's view-switching role.
/// Let the native control draw its glass and selection rather than stacking materials.
struct SpeakerLayoutModePicker: View {
    @Binding var selection: SpeakerLayoutViewMode

    var body: some View {
        WorkspaceModePicker(selection: Binding(
            get: { selection == .room ? 0 : 1 },
            set: { selection = $0 == 0 ? .room : .renderer }),
            labels: ["Room", "Renderer"],
            toolTips: ["显示房间扬声器布局", "显示 Renderer 监视器"],
            accessibilityLabel: "扬声器布局视图", identifier: "speakerLayoutModePicker")
    }
}

struct WorkspaceModePicker: NSViewRepresentable {
    @Binding var selection: Int
    let labels: [String]
    let toolTips: [String]
    let accessibilityLabel: String
    let identifier: String
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> StableSegmentedControl {
        let control = StableSegmentedControl(labels: labels, trackingMode: .selectOne,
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
        for (index, tip) in toolTips.enumerated() where index < labels.count {
            control.setToolTip(tip, forSegment: index)
        }
        control.setAccessibilityLabel(accessibilityLabel)
        control.setAccessibilityIdentifier(identifier)
        return control
    }

    func updateNSView(_ control: StableSegmentedControl, context: Context) {
        context.coordinator.selection = $selection
        let segment = selection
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
        var selection: Binding<Int>

        init(selection: Binding<Int>) { self.selection = selection }

        @objc func selectMode(_ sender: NSSegmentedControl) {
            guard sender.isEnabled else { return }
            let mode = sender.selectedSegment
            guard mode >= 0 && mode < sender.segmentCount else { return }
            guard selection.wrappedValue != mode else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            selection.wrappedValue = mode
        }
    }
}
