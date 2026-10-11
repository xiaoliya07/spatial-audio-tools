import SwiftUI

struct SpeakerLayoutGuideView: View {
    var goBack: () -> Void
    @State private var speakers = SpeakerMonitorLayout()
    @State private var highlightedSpeaker: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Button("返回", systemImage: "chevron.left", action: goBack)
                Spacer()
            }
            GeometryReader { geometry in
                HStack(alignment: .top, spacing: 16) {
                    SpeakerObjectMonitorView(speakers: speakers, highlightedSpeaker: highlightedSpeaker)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    SpeakerMonitorControls(layout: $speakers, highlightedSpeaker: $highlightedSpeaker)
                        .frame(width: min(340, max(220, geometry.size.width * 0.42)))
                }
            }
        }
        .padding(.vertical, 4)
    }
}
