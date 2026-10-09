import AppKit
import SwiftUI

struct RenderWorkspace: View {
    @ObservedObject var model: AudioWorkspaceModel
    var page: WorkspacePage = .render

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.title).font(.system(size: 26, weight: .bold, design: .rounded))
                    Text(page == .render ? "扬声器渲染 · \(model.tracks.count) 个源文件" : "ADM BWF · \(model.tracks.count) 个源文件")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    if model.isRendering { model.cancelRender() } else { model.render(page: page) }
                } label: { Label(model.isRendering ? "取消队列" : "开始渲染", systemImage: model.isRendering ? "stop.fill" : "waveform") }
                    .buttonStyle(.borderedProminent).disabled(!model.isRendering && !model.canRender)
            }
            .padding(.horizontal, 22).padding(.top, 24)
            Form {
                Section("渲染设置") {
                    Picker("渲染引擎", selection: $model.engine) {
                        Text("OpenJOC").tag(PlaybackEngine.openJOC)
                        Text("Cavernize").tag(PlaybackEngine.cavern)
                    }.disabled(model.isRendering)
                    if page == .render {
                        Picker("扬声器布局", selection: $model.layout) { ForEach(AudioLayout.allCases) { Text($0.title).tag($0) } }.disabled(model.isRendering)
                    } else {
                        LabeledContent("输出容器", value: "ADM BWF · Dolby Atmos")
                    }
                }
                Section("导出设置") {
                    if page == .render {
                        Toggle("导出多声道 WAV", isOn: $model.multichannel).disabled(model.isRendering)
                        Toggle("同时拆分单声道 WAV", isOn: $model.splitChannels).disabled(model.isRendering)
                    }
                    HStack {
                        LabeledContent("输出文件夹", value: model.outputDirectory?.path ?? "未选择")
                        Button { model.chooseOutputFolder() } label: { Image(systemName: "folder") }
                            .help("选择输出文件夹").disabled(model.isRendering)
                    }
                }
                Section("任务状态") {
                    HStack {
                        if model.isRendering { ProgressView().controlSize(.small) }
                        else { Image(systemName: "info.circle").foregroundStyle(.secondary) }
                        Text(model.renderStatus).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    if model.isRendering {
                        ProgressView(value: Double(model.completedRenders), total: Double(max(1, model.tracks.count)))
                    }
                    ForEach(model.tracks) { track in
                        HStack {
                            Image(systemName: "waveform").foregroundStyle(.secondary)
                            Text(track.url.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Text(model.renderStatuses[track.url] ?? "等待处理").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button { model.isImporting = true } label: { Label("添加音频", systemImage: "plus") }
                        .disabled(model.isRendering)
                    if model.completedRenders > 0, let folder = model.outputDirectory {
                        Button("在访达中显示输出") { NSWorkspace.shared.open(folder) }
                    }
                }
            }
            .formStyle(.grouped).padding(.horizontal, 12)
            Spacer()
        }
    }
}

struct ToolWorkspace: View {
    let page: WorkspacePage
    @ObservedObject var model: AudioWorkspaceModel
    var body: some View {
        RenderWorkspace(model: model, page: page)
    }
}
