import SwiftUI

struct SpeakerLayoutDescriptionView: View {
    let layout: SpeakerMonitorLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(layout.speakerSummary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 8) {
                ForEach(layout.speakerDescriptions) { speaker in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(speaker.abbreviation)
                            .fontWeight(.medium)
                            .frame(width: 30, alignment: .trailing)
                        Text(speaker.englishName)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(speaker.chineseName)
                            .frame(width: 78, alignment: .leading)
                    }
                    .fixedSize(horizontal: false, vertical: true)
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
