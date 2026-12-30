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
    var enabledSegments: [Bool]? = nil
    var compact = false
    var imageNames: [String]? = nil
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> StableSegmentedControl {
        let control = StableSegmentedControl(labels: imageNames == nil ? labels : labels.map { _ in "" }, trackingMode: .selectOne,
                                         target: context.coordinator,
                                         action: #selector(Coordinator.selectMode(_:)))
        control.segmentStyle = .rounded
        control.segmentDistribution = .fillEqually
        control.isContinuous = true
        control.fixedControlSize = compact ? .regular : .large
        if #available(macOS 26.0, *) {
            if !compact { control.fixedControlSize = .extraLarge }
            control.borderShape = .capsule
        }
        control.font = .systemFont(ofSize: compact ? 12 : 15, weight: .medium)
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
        if control.segmentCount != labels.count {
            control.segmentCount = labels.count
        }
        let locale = context.environment.locale
        control.setAccessibilityLabel(WorkspaceLanguage.text(accessibilityLabel, locale: locale))
        for (index, key) in labels.enumerated() {
            let label = WorkspaceLanguage.text(key, locale: locale)
            if let imageNames, imageNames.indices.contains(index) {
                if control.image(forSegment: index)?.accessibilityDescription != label,
                   let image = NSImage(named: imageNames[index])?.copy() as? NSImage {
                    image.isTemplate = true
                    image.accessibilityDescription = label
                    let scale = 20 / max(1, image.size.width, image.size.height)
                    image.size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
                    control.setImageScaling(.scaleProportionallyDown, forSegment: index)
                    control.setImage(image, forSegment: index)
                }
            } else if control.label(forSegment: index) != label {
                control.setLabel(label, forSegment: index)
            }
            let tip = toolTips.indices.contains(index) ? WorkspaceLanguage.text(toolTips[index], locale: locale) : nil
            if control.toolTip(forSegment: index) != tip {
                control.setToolTip(tip, forSegment: index)
            }
        }
        for index in labels.indices {
            let enabled = enabledSegments?[index] ?? true
            if control.isEnabled(forSegment: index) != enabled {
                control.setEnabled(enabled, forSegment: index)
            }
        }
        if control.selectedSegment != selection {
            control.selectedSegment = selection
        }
        if control.isEnabled != isEnabled { control.isEnabled = isEnabled }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: StableSegmentedControl,
                      context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 244, height: compact ? 30 : 36)
    }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Int>

        init(selection: Binding<Int>) { self.selection = selection }

        @objc func selectMode(_ sender: NSSegmentedControl) {
            guard sender.isEnabled else { return }
            let mode = sender.selectedSegment
            guard mode >= 0 && mode < sender.segmentCount, sender.isEnabled(forSegment: mode) else { return }
            guard selection.wrappedValue != mode else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
            selection.wrappedValue = mode
        }
    }
}
