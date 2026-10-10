import SwiftUI

struct SpeakerMonitorControls: View {
    @Binding var layout: SpeakerMonitorLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .top, spacing: 8) {
                countPicker("地面扬声器", selection: $layout.groundCount, values: [1, 2, 3, 5, 7, 9])
                countPicker("低频增强", selection: $layout.lfeCount, values: [0, 1])
                countPicker("顶部扬声器", selection: $layout.topCount, values: [0, 2, 4, 6])
            }

            VStack(spacing: 10) {
                ForEach(SpeakerMonitorLayout.Group.allCases, id: \.self) { group in
                    Toggle(group.rawValue, isOn: visibilityBinding(for: group))
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func countPicker(_ title: String, selection: Binding<Int>, values: [Int]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            // Keep the original preset choices. A menu label can also show custom
            // counts (0/4/6/8) produced by switches, without an invalid Picker tag.
            Menu {
                ForEach(values, id: \.self) { value in
                    Button("\(value)") { selection.wrappedValue = value }
                }
            } label: {
                Text("\(selection.wrappedValue)")
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .menuStyle(.borderedButton)
            .accessibilityLabel(title)
            .accessibilityValue("\(selection.wrappedValue)")
        }
        .frame(maxWidth: .infinity)
    }

    private func visibilityBinding(for group: SpeakerMonitorLayout.Group) -> Binding<Bool> {
        Binding(get: { layout.isEnabled(group) }, set: { layout.setEnabled($0, for: group) })
    }
}
