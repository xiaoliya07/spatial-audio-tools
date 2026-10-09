import SwiftUI

struct SpeakerLayoutGuideView: View {
    var goBack: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            Button("返回", systemImage: "chevron.left", action: goBack)
            ContentUnavailableView {
                Label("扬声器布局图解", systemImage: "hifispeaker.2")
            } description: {
                Text("各个扬声器布局的示意图将在这里补充。")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
