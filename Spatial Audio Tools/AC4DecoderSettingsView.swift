import SwiftUI

struct AC4DecoderSettingsView: View {
    @Binding var options: AC4DecoderOptions

    var body: some View {
        Form {
            Section("A-JOC 呈现") {
                presentationIndexControl
            }
            Text("选择零基 presentation 索引；更改后会重新解码 A-JOC 对象 PCM。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .formStyle(.grouped)
        .padding(14)
        .frame(width: 360)
    }

    private var presentationIndexControl: some View {
        HStack {
            Text("Presentation")
            Spacer()
            TextField("0", value: $options.presentationIndex, format: .number)
                .frame(width: 64)
                .multilineTextAlignment(.trailing)
                .accessibilityLabel("Presentation 索引")
                .accessibilityHint("可选范围为 0 到 512；默认使用 0")
                .onChange(of: options.presentationIndex) { _, value in
                    options.presentationIndex = min(512, max(0, value))
                }
        }
    }

}
