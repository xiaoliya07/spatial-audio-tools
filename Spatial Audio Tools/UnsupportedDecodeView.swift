import SwiftUI

struct UnsupportedDecodeView: View {
    let format: String

    var body: some View {
        ContentUnavailableView {
            Label("暂未支持解码", systemImage: "waveform")
        } description: {
            Text("尚未接入 \(format) 解码引擎。")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
