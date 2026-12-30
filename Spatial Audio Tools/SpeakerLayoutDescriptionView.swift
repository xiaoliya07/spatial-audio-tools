import SwiftUI

struct SpeakerLayoutDescriptionView: View {
    @Environment(\.locale) private var locale
    let layout: SpeakerMonitorLayout
    @Binding var highlightedSpeaker: String?
    @State private var selectedSpeaker: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(layout.speakerSummary(locale: locale))
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 6.4) {
                ForEach(Array(layout.speakerDescriptions.enumerated()), id: \.element.id) { index, speaker in
                    let startsTopSection = speaker.isTop && (index == 0 || !layout.speakerDescriptions[index - 1].isTop)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(speaker.number)")
                            .font(.system(size: 13, weight: .regular))
                            .frame(width: 24, alignment: .trailing)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(speaker.abbreviation)
                                .font(.system(size: 13, weight: .medium))
                            Text(speaker.englishName)
                                .font(.system(size: 12, weight: .regular))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        if locale.language.languageCode?.identifier != "en" {
                            Text(speaker.chineseName)
                                .font(.system(size: 12, weight: .regular))
                                .frame(width: 78, alignment: .trailing)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .background(highlightedSpeaker == speaker.abbreviation
                                ? Color.accentColor.opacity(0.14)
                                : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                    .onHover { isHovering in
                        highlightedSpeaker = isHovering ? speaker.abbreviation : selectedSpeaker
                    }
                    .onTapGesture {
                        selectedSpeaker = speaker.abbreviation
                        highlightedSpeaker = speaker.abbreviation
                    }
                    .accessibilityElement(children: .combine)
                    .padding(.top, startsTopSection ? 3.2 : 0)
                }
            }
            .padding(.leading, 13)
        }
        .font(.system(size: 13))
        .foregroundStyle(.primary)
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
