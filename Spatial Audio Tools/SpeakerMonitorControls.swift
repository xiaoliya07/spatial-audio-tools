import SwiftUI

struct SpeakerMonitorControls: View {
    @Binding var layout: SpeakerMonitorLayout

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 8) {
                    countPicker("地面扬声器", selection: $layout.groundCount, values: SpeakerMonitorLayout.groundOptions)
                    countPicker("低频增强", selection: $layout.lfeCount, values: [0, 1])
                    countPicker("顶部扬声器", selection: $layout.topCount, values: [0, 2, 4, 6])
                }

                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        ForEach(SpeakerMonitorLayout.presets.prefix(2)) { preset in
                            presetButton(preset)
                        }
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                        ForEach(SpeakerMonitorLayout.presets.dropFirst(2)) { preset in
                            presetButton(preset)
                        }
                    }
                }

                Divider()
                groupRow([.front, .center])
                groupRow([.surround, .rear, .wide])
                groupRow([.lfe])
                groupRow([.topFront, .topMiddle, .topRear])
            }
            .padding(.trailing, 2)
        }
        .scrollIndicators(.automatic)
    }

    private func presetButton(_ preset: SpeakerMonitorLayout.Preset) -> some View {
        Button { layout.select(preset) } label: {
            HStack(spacing: 4) {
                if layout.matches(preset) { Image(systemName: "checkmark") }
                Text(preset.title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, minHeight: 24)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(layout.matches(preset) ? Color.accentColor : Color.secondary)
        .accessibilityLabel(preset.title)
        .accessibilityValue(layout.matches(preset) ? "已选择" : "未选择")
    }

    private func groupRow(_ groups: [SpeakerMonitorLayout.Group]) -> some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(groups, id: \.self) { group in
                VStack(spacing: 6) {
                    Text(group.rawValue).font(.caption)
                        .lineLimit(1)
                    Toggle(group.rawValue, isOn: visibilityBinding(for: group))
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!layout.canToggle(group))
                        .accessibilityLabel(group.rawValue)
                        .help(group == .center ? (layout.isEnabled(.center) ? "该布局固定开启中置声道" : "立体声不启用中置声道") : group.rawValue)
                }
                .opacity(group == .center && layout.isEnabled(.center) ? 0.6 : 1)
                .frame(maxWidth: .infinity)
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
            // Selecting a number restores its standard speaker arrangement.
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
