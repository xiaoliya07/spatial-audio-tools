import AppKit
import SwiftUI

struct DecoderOutputLogView: View {
    @ObservedObject var log: DecoderOutputLog
    @State private var followsOutput = true

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("输出日志").font(.callout.weight(.medium))
                Spacer()
                Toggle("自动滚动", isOn: $followsOutput).toggleStyle(.checkbox)
                Picker("最低日志等级", selection: $log.minimumLevel) {
                    ForEach(OutputLogLevel.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(log.text, forType: .string)
                }.disabled(log.text.isEmpty)
                Button("清空", action: log.clear).disabled(!log.hasEntries)
            }
            .font(.caption)
            .controlSize(.small)
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(log.text.isEmpty ? "暂无符合当前等级的日志" : log.text)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: false)
                        Color.clear.frame(height: 1).id("logEnd")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(height: 150)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: log.text) { _, _ in
                    if followsOutput { proxy.scrollTo("logEnd", anchor: .bottomLeading) }
                }
                .onChange(of: followsOutput) { _, follows in
                    if follows { proxy.scrollTo("logEnd", anchor: .bottomLeading) }
                }
            }
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 11))
        .accessibilityIdentifier("decoderOutputLog")
    }
}
