import Combine
import SwiftUI

struct RecoveryInput: View {
    @EnvironmentObject private var session: RecoverySession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RecoverySheet {
            RecoveryHeading("第 1 步 · 添加音频或 ADM 文件", subtitle: "先选择要处理的文件。添加后点选列表中的文件，再按下方按钮继续。")
            HStack(alignment: .top, spacing: 16) {
                route("Dolby Atmos 音频", detail: "E-AC-3 JOC 或 AC-4 A-JOC\n自动识别并先解码成 ADM。", icon: "waveform.path")
                route("ADM BWF 文件", detail: "已带有空间对象和位置的 WAV\n检查后直接进入下一步。", icon: "doc.badge.gearshape")
            }
            VStack(spacing: 0) {
                HStack {
                    Label("待处理文件", systemImage: "list.bullet").font(.headline)
                    Text("\(session.inputs.count)").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("清空", action: session.clearInputs).disabled(session.inputs.isEmpty || session.working)
                    Button(action: session.chooseSource) { Label("添加文件…", systemImage: "plus") }
                        .disabled(session.working)
                }.padding(14)
                Divider()
                if session.inputs.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                        Text("把文件拖到这里，或点击选择文件").font(.headline)
                        Text("支持 Dolby Atmos E-AC-3 JOC / AC-4 A-JOC、ADM BWF；也可从 M4A、MP4、MKV 等容器读取音轨。")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("选择文件…", action: session.chooseSource).buttonStyle(.borderedProminent)
                    }.frame(maxWidth: .infinity, minHeight: 170).padding(20)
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
                    .frame(height: min(340, max(120, CGFloat(session.inputs.count) * 82)))
                }
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.doc").foregroundStyle(.secondary)
                    Text("Atmos 会自动解码；ADM 文件直接检查。普通立体声 WAV 不含 ADM 时无法继续。")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !session.inputs.isEmpty {
                        Text("已就绪 \(session.inputs.filter { $0.state == .ready }.count)/\(session.inputs.count)")
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }.padding(12)
            }
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.quaternary) }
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
                if session.canOrganize, session.source == session.selectedInput?.preparedURL {
                    Button("整理 ADM") { session.chooseTarget(.organize) }
                }
                Button(primaryTitle) {
                    if session.inspection?.hasADM == true, session.source == session.selectedInput?.preparedURL {
                        session.page = .target
                    } else { session.prepareInputs() }
                }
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
           session.source == selected.preparedURL { return "下一步：选择处理方式" }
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

    private func route(_ title: String, detail: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).font(.title3).foregroundStyle(Color.accentColor).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }.padding(14).frame(maxWidth: .infinity, alignment: .topLeading)
            .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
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
