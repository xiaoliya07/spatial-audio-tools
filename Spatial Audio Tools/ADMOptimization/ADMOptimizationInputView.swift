import Combine
import SwiftUI

struct RecoveryInput: View {
    @EnvironmentObject private var session: RecoverySession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RecoverySheet {
            RecoveryHeading("添加音频或 ADM", subtitle: "选择文件后开始检查。原文件会保留。")
            VStack(spacing: 0) {
                HStack {
                    Label("文件", systemImage: "list.bullet").font(.headline)
                    Text("\(session.inputs.count)").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("清空", action: session.clearInputs).disabled(session.inputs.isEmpty || session.working)
                    Button(action: session.chooseSource) { Label("添加文件…", systemImage: "plus") }
                        .disabled(session.working)
                }.padding(14)
                Divider()
                if session.inputs.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 26)).foregroundStyle(.secondary)
                        Text("拖入文件，或点击“添加文件…”").font(.callout.weight(.medium))
                    }.frame(maxWidth: .infinity, minHeight: 116).padding(16)
                } else {
                    List(selection: Binding(get: { session.selectedInputID }, set: { id in
                        if let id { session.selectInput(id) }
                    })) {
                        ForEach(session.inputs) { item in
                            ADMInputRow(item: item, remove: { session.removeInput(item.id) })
                                .tag(item.id)
                                .listRowSeparator(.visible)
                        }
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .frame(height: min(340, max(120, CGFloat(session.inputs.count) * 82)))
                }
                Divider()
                if !session.inputs.isEmpty {
                    HStack {
                        Text("已就绪 \(session.inputs.filter { $0.state == .ready }.count)/\(session.inputs.count)")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        Spacer()
                    }.padding(10)
                }
            }
            .background(.quaternary.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))
            .modifier(FileImportDropTarget(title: "ADM 优化", enabled: !session.working,
                itemCounts: session.$inputs.map(\.count).eraseToAnyPublisher()) { providers in
                    guard !session.working else { return false }
                    Task { session.addInputs(await FileImportDrop.urls(from: providers)) }
                    return true
                })
            .animation(AppMotion.transition(reduceMotion: reduceMotion), value: session.inputs.map(\.id))
            .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: session.selectedInputID)

            if let selected = session.selectedInput {
                VStack(alignment: .leading, spacing: 8) {
                    Label(inputSummary(for: selected), systemImage: selected.kind == .adm ? "checkmark.circle" : "arrow.triangle.branch")
                        .font(.callout.weight(.medium))
                    if let info = session.inspection, session.source == selected.preparedURL {
                        HStack(spacing: 24) {
                            Metric("\(info.elements)", "对象音轨")
                            Metric("\(info.beds)", "背景声道")
                            Metric(String(format: "%.1f kHz", Double(info.rate) / 1000), "采样率")
                            Metric("\(info.channels)", "总声道数")
                        }.padding(.vertical, 4)
                        if !info.blockers.isEmpty {
                            Text("此文件可以整理；恢复对象功能有额外的音轨数量与格式要求。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !selected.diagnostics.isEmpty {
                        DisclosureGroup("解码详情") {
                            ScrollView { Text(selected.diagnostics).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                                .frame(maxHeight: 100)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
                .transition(.opacity)
            }

            if session.source != nil {
                DisclosureGroup("可选参考文件") {
                    VStack(spacing: 0) {
                        FileLine(title: "位置或关联 JSON", icon: "point.topleft.down.to.point.bottomright.curvepath",
                                 detail: "可选，用于补充或替换 ADM 坐标。", file: session.metadata,
                                 choose: session.chooseMetadata, clear: session.clearMetadata)
                        Divider()
                        FileLine(title: "原始 ADM 母版", icon: "waveform.badge.magnifyingglass",
                                 detail: "可选，用于复核对象身份和位置。", file: session.master,
                                 choose: session.chooseMaster, clear: session.clearMaster)
                    }.disabled(session.working)
                }
            }
            VStack(alignment: .trailing, spacing: 7) {
                HStack {
                Spacer()
                Button("批量检查/解码") { session.prepareInputs(all: true, advance: false) }
                    .disabled(!session.canPrepareInputs)
                Button(primaryTitle) { session.prepareInputs(advance: false) }
                .buttonStyle(.borderedProminent)
                .disabled(!session.hasSelectedInput || session.working)
                }
                if session.inputs.count > 1 {
                    Text("批量检查/解码只会准备文件；请逐个选中文件，再选择处理方式。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var primaryTitle: String {
        guard let selected = session.selectedInput else { return "选择文件后继续" }
        if selected.preparedURL != nil, session.inspection?.hasADM == true,
           session.source == selected.preparedURL { return "重新检查" }
        if selected.state == .failed { return "重试并继续" }
        if selected.kind == .adm { return "检查 ADM 并继续" }
        if selected.kind == .joc || selected.kind == .ac4 { return "解码并继续" }
        return "识别文件并继续"
    }

    private func inputSummary(for item: ADMOptimizationInput) -> String {
        switch item.kind {
        case .adm: "ADM BWF 已检查，可直接处理"
        case .joc: "E-AC-3 JOC · 将用 Dolby JOC 模式解码"
        case .ac4: "AC-4 A-JOC · 将用 Dolby A-JOC 解码"
        case .unknown: item.kind.route
        }
    }

}

private struct ADMInputRow: View {
    @EnvironmentObject private var session: RecoverySession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let item: ADMOptimizationInput
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: item.kind == .adm ? "doc.waveform" : "waveform")
                .font(.title3).foregroundStyle(.secondary).frame(width: 26).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(item.url.lastPathComponent).fontWeight(.medium).lineLimit(1).help(item.url.path)
                Text(item.kind.route).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !item.message.isEmpty {
                    Text(item.message).font(.caption).foregroundStyle(item.state == .failed ? Color.orange : Color.secondary)
                        .lineLimit(2).help(item.message).textSelection(.enabled)
                }
                if let progress = item.progress, item.state == .decoding {
                    ProgressView(value: progress).progressViewStyle(.linear).frame(maxWidth: 300)
                        .accessibilityLabel("解码进度")
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 5) {
                if item.state.active { ProgressView().controlSize(.mini) }
                else { Image(systemName: statusIcon).foregroundStyle(item.state == .ready ? Color.green : .secondary) }
                Text(item.state.rawValue).font(.caption)
            }.fixedSize()
            Button(action: remove) { Image(systemName: "xmark.circle").foregroundStyle(.secondary) }
                .buttonStyle(.borderless).disabled(session.working)
                .help("移除素材").accessibilityLabel("移除 \(item.url.lastPathComponent)")
        }
        .padding(.vertical, 7)
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: item.state)
        .accessibilityElement(children: .contain)
    }

    private var statusIcon: String {
        switch item.state {
        case .ready: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle"
        case .cancelled: "stop.circle"
        default: "clock"
        }
    }
}
