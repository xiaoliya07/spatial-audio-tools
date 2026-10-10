import SwiftUI

struct SpeakerMonitorControls: View {
    @Binding var layout: SpeakerMonitorLayout

    var body: some View {
        ScrollView {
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

}
