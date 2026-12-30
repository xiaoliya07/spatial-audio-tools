import SwiftUI

struct SpeakerMonitorControls: View {
    @Binding var layout: SpeakerMonitorLayout
    @Binding var highlightedSpeaker: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ForEach(SpeakerMonitorLayout.presets.prefix(2)) { preset in
                        presetButton(preset)
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach([0, 2, 4, 6], id: \.self) { top in
                        ForEach([5, 7, 9], id: \.self) { ground in
                            if ground == 5 && top == 6 {
                                Color.clear.frame(height: 24).accessibilityHidden(true)
                            } else {
                                presetButton(.init(ground: ground, lfe: 1, top: top))
                            }
                        }
                    }
                }

                Divider().padding(.vertical, 8)
                SpeakerLayoutDescriptionView(layout: layout, highlightedSpeaker: $highlightedSpeaker)
            }
            .padding(.trailing, 2)
        }
        .scrollIndicators(.automatic)
    }

    private func presetButton(_ preset: SpeakerMonitorLayout.Preset) -> some View {
        Button {
            layout.select(preset)
            highlightedSpeaker = nil
        } label: {
            HStack(spacing: 4) {
                if layout.matches(preset) { Image(systemName: "checkmark") }
                Text(LocalizedStringKey(preset.title))
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
            }
            .font(.caption)
            .frame(maxWidth: .infinity, minHeight: 24)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(layout.matches(preset) ? Color.accentColor : Color.secondary)
        .accessibilityLabel(Text(LocalizedStringKey(preset.title)))
        .accessibilityValue(Text(LocalizedStringKey(layout.matches(preset) ? "已选择" : "未选择")))
    }
}
