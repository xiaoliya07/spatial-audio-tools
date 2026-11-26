import SwiftUI

struct AC4DecoderSettingsView: View {
    @Binding var options: AC4DecoderOptions

    let presentationLabels: [String]
    let activeIndex: Int

    var body: some View {
        Form {
            Section("AC-4 呈现") {
                if !presentationLabels.isEmpty {
                    Picker("呈现", selection: Binding(
                        get: { activeIndex },
                        set: { options.presentationIndex = $0 }
                    )) {
                        ForEach(presentationLabels.indices, id: \.self) { index in
                            Text(presentationLabels[index]).tag(index)
                        }
                    }
                } else {
                    presentationIndexControl
                }
            }
            Text("切换呈现后，将从当前播放位置重新解码。")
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
