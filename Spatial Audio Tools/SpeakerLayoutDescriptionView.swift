import SwiftUI

struct SpeakerLayoutDescriptionView: View {
    let layout: SpeakerMonitorLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(layout.speakerSummary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                ForEach(Array(layout.speakerDescriptions.enumerated()), id: \.element.id) { index, speaker in
                    let startsTopSection = speaker.isTop && (index == 0 || !layout.speakerDescriptions[index - 1].isTop)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(speaker.number)")
                            .font(.system(size: 13, weight: .regular))
                            .frame(width: 24, alignment: .trailing)
                        Text(speaker.abbreviation)
                            .font(.system(size: 13, weight: .medium))
                            .frame(width: 42, alignment: .leading)
                        Text(speaker.englishName)
                            .font(.system(size: 12, weight: .regular))
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(speaker.chineseName)
                            .font(.system(size: 12, weight: .regular))
                            .frame(width: 78, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, startsTopSection ? 4 : 0)
                    .accessibilityElement(children: .combine)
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
