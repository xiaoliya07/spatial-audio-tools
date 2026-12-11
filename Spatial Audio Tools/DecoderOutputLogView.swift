import AppKit
import SwiftUI

struct DecoderOutputLogView: View {
    @ObservedObject var log: DecoderOutputLog
    var modulePage: WorkspacePage? = nil
    var showsTitle = true

    var body: some View {
        DecoderOutputLogPanel(text: log.text, minimumLevel: $log.minimumLevel,
                              hasEntries: log.hasEntries, clear: log.clear, modulePage: modulePage, showsTitle: showsTitle)
    }
}

/// Shared log presentation for the streaming decoders and the Atmos export model.
struct DecoderOutputLogPanel: View {
    let text: String
    @Binding var minimumLevel: OutputLogLevel
    let hasEntries: Bool
    let clear: () -> Void
    var modulePage: WorkspacePage? = nil
    var showsTitle = true
    @State private var followsOutput = true
    @AppStorage(WorkspacePlaybackBackground.storageKey) private var followsPlaybackBackground = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if showsTitle { Text("输出日志").font(.callout.weight(.medium)) }
                Spacer()
                Toggle("自动滚动", isOn: $followsOutput).toggleStyle(.checkbox)
                Picker("最低日志等级", selection: $minimumLevel) {
                    ForEach(OutputLogLevel.allCases) { Text($0.rawValue).tag($0) }
                }.labelsHidden().fixedSize()
                Button("复制") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }.disabled(text.isEmpty)
                Button("清空", action: clear).disabled(!hasEntries)
            }
            .font(.caption)
            .controlSize(.small)
            .protectsWorkspaceLogoPattern()
            ScrollViewReader { proxy in
                ScrollView([.horizontal, .vertical]) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(text.isEmpty ? "暂无符合当前等级的日志" : text)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: false)
                        Color.clear.frame(height: 1).id("logEnd")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }
                .frame(height: 150)
                .background(Color(nsColor: .textBackgroundColor)
                    .opacity(followsPlaybackBackground && !reduceTransparency ? 0 : 1),
                    in: RoundedRectangle(cornerRadius: 6))
                .onChange(of: text) { _, _ in
                    if followsOutput { proxy.scrollTo("logEnd", anchor: .bottomLeading) }
                }
                .onChange(of: followsOutput) { _, follows in
                    if follows { proxy.scrollTo("logEnd", anchor: .bottomLeading) }
                }
                .protectsWorkspaceLogoPattern()
            }
        }
        .padding(14)
        .background(WorkspacePanelSurface(fallback: Color(nsColor: .controlBackgroundColor), cornerRadius: 11))
        .accessibilityIdentifier("decoderOutputLog")
    }
}
