import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: ConversionModel
    @ObservedObject var windowState: WindowState

    @StateObject private var player = PlaybackModel()
    @StateObject private var navigation = WorkspaceNavigation()

    var body: some View {
        NavigationSplitView { sidebarContent } detail: { detailContent }
    }

    private var detailContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(navigation.page == "播放 Atmos" ? "播放 Atmos" : navigation.page)
                .font(.largeTitle.weight(.semibold))
                .contentTransition(.opacity)
            if navigation.page != "播放 Atmos" {
                exportContent
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            } else {
                playbackWorkspace
            }
        }
        .padding(.vertical, 20)
        .padding(.horizontal, 10)
        .animation(.snappy(duration: 0.28), value: navigation.page)
        .frame(minWidth: 1120, minHeight: 740)
        .onAppear {
            player.onFilesAdded = { urls in model.addInputURLs(urls) }
            configurePage(navigation.page)
        }
        .onChange(of: navigation.page) { _, page in configurePage(page) }
        .onChange(of: model.outputMode) { _, _ in model.updateOutputNames() }
        .onChange(of: model.engine) { _, _ in model.synchronizeEngineLayout() }
        .onChange(of: model.layout) { _, _ in model.updateOutputNames() }
        .onChange(of: model.outputFolderURL) { _, _ in model.updateOutputNames() }
        .onChange(of: model.outputLocation) { _, location in handleOutputLocation(location) }
        .confirmationDialog("替换已有输出文件？", isPresented: $model.showOverwriteConfirmation, titleVisibility: .visible) {
            Button("替换文件", role: .destructive) { model.render(replacingExistingFile: true) }
            Button("取消", role: .cancel) { }
        } message: {
            Text("一个或多个目标文件已存在。替换会覆盖它们的内容。")
        }
    }

    private func configurePage(_ page: String) {
        if page != "播放 Atmos" { navigation.playlistPresented = false }
        if page == "渲染 Atmos" {
            model.setOutputMode(.speakerLayout)
        } else if page == "重构 ADM" || page == "渲染 ADM" {
            model.setOutputMode(.admBWFAtmos)
        }
    }

    private func exportPlaybackFile(_ url: URL) {
        model.setOutputMode(.speakerLayout)
        model.engine = player.decoder
        model.layout = player.layout
        model.outputMultichannel = true
        model.outputMonoFiles = false
        model.addInputURLs([url])
        navigation.page = "渲染 Atmos"
    }

    private var playbackWorkspace: some View {
        VStack(spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                PlaybackView(player: player, exportCurrentFile: exportPlaybackFile, showLibrary: false, showTransport: false)
                    .transition(.opacity.combined(with: .move(edge: .leading)))
                if navigation.playlistPresented {
                    playbackLibrary
                        .frame(width: 280)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            miniTransport
        }
    }

    private func navigationIcon(for page: String) -> String {
        switch page {
        case "播放 Atmos": return "play.circle"
        case "渲染 Atmos": return "hifispeaker.2"
        default: return "waveform.path.ecg"
        }
    }

    private var navigationTabs: [String] { ["播放 Atmos", "渲染 Atmos", "重构 ADM", "渲染 ADM"] }

    private var sidebarContent: some View {
        VStack(spacing: 10) {
            ForEach(navigationTabs, id: \.self) { tab in sidebarButton(tab) }
            Spacer()
            VStack(alignment: .leading, spacing: 4) {
                Text(buildInformation)
                Button {
                    navigation.creditTaps = min(5, navigation.creditTaps + 1)
                } label: {
                    Text("制作 @xiaoliya07" + (navigation.creditTaps >= 5 ? " 特别鸣谢 不归, 香菜, Codex, DeepSeek · 用到的项目: Dolby Reference Player, Caver, OpenJOC" : ""))
                        .lineLimit(2)
                }.buttonStyle(.plain)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .navigationSplitViewColumnWidth(min: 150, ideal: 170, max: 220)
    }

    private func sidebarButton(_ tab: String) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.22)) { navigation.page = tab }
        } label: {
            Label(tab, systemImage: navigationIcon(for: tab))
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 12)
                .contentShape(Rectangle())
        }.navigationGlass(selected: navigation.page == tab)
    }

    private func handleOutputLocation(_ location: OutputLocation) {
        switch location {
        case .sourceFolder: model.useSourceFolder()
        case .customFolder: model.useCustomFolder()
        }
    }

    private var exportContent: some View {
        VStack {
            Form {
                Section("渲染设置") {
                    Text(navigation.page == "渲染 Atmos" ? "Upmix / Downmix" : "ADM BWF")
                        .font(.headline)
                        .foregroundStyle(.secondary)

                    if model.outputMode == .speakerLayout {
                        Picker("扬声器布局", selection: $model.layout) {
                            ForEach(model.availableLayouts) { layout in
                                Text("\(layout.name) (\(layout.channels)声道)  \(layout.channelOrder)").tag(layout)
                            }
                        }
                        .disabled(model.isBusy)

                        HStack {
                            Text("渲染引擎")
                            Spacer()
                            Picker("渲染引擎", selection: $model.engine) {
                                ForEach(RenderEngine.allCases) { engine in Text(engine.title).tag(engine) }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .disabled(model.isBusy)
                        }

                        if !model.outputMultichannel && !model.outputMonoFiles {
                            Label("至少选择一种音频输出。", systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
                        }
                    } else {
                        HStack {
                            Text("ADM BWF 引擎")
                            Spacer()
                            Picker("ADM BWF 引擎", selection: $model.engine) {
                                Text("Cavernize").tag(RenderEngine.cavernRenderer)
                                Text("OpenJOC").tag(RenderEngine.openJOC)
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                            .disabled(model.isBusy)
                        }
                    }
                }

                Section("导出设置") {
                    HStack(alignment: .top, spacing: 28) {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("保存位置").foregroundStyle(.secondary)
                            HStack(alignment: .top, spacing: 12) {
                                Button("选择自定义文件夹", action: chooseOutputFolder)
                                    .frame(maxWidth: .infinity)
                                    .buttonStyle(.bordered)
                                    .tint(model.outputLocation == .customFolder ? .accentColor : .secondary)
                                    .disabled(model.isBusy)
                                .frame(maxWidth: .infinity)
                            }
                            Text(model.outputFolderURL?.path ?? "请选择自定义文件夹")
                                .font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if model.outputMode == .speakerLayout {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("音频输出（可多选）").foregroundStyle(.secondary)
                                Toggle("\(model.layout.name) 多声道 \(model.speakerOutputExtension.uppercased())", isOn: $model.outputMultichannel)
                                Toggle("\(model.layout.name) 拆分为单声道 WAV", isOn: $model.outputMonoFiles)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .disabled(model.isBusy)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("输出文件").foregroundStyle(.secondary)
                                Text("ADM BWF (Dolby Atmos)")
                                Text(model.outputURL?.lastPathComponent ?? "等待选择源音频")
                                    .font(.footnote).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    if model.outputMode == .speakerLayout {
                        Text(outputSummary).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        if model.queueItems.isEmpty {
                            Button(action: chooseInputFiles) {
                            Text(model.isFilteringInputs
                                 ? "正在检查音轨编码，只会把含 E-AC-3 JOC 音轨的文件加入列表…"
                                 : "拖入音频文件或文件夹；列表只保留含 E-AC-3 JOC 音轨的文件。")
                                .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 10)
                                .frame(minHeight: 80)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(model.isBusy)
                        }
                        ForEach(model.queueItems) { item in
                            let itemProgress = model.queueItemProgress(item)
                            HStack(spacing: 8) {
                                Button { model.selectQueueItem(item.id) } label: {
                                    HStack(spacing: 12) {
                                        queueArtwork(item)
                                            .frame(width: 40, height: 40)
                                            .clipShape(RoundedRectangle(cornerRadius: 7))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.url.lastPathComponent)
                                                .font(.body.weight(.medium))
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Label(item.status, systemImage: item.status == "已完成" ? "checkmark.circle.fill" : "circle")
                                                .font(.footnote)
                                                .foregroundStyle(item.status == "已完成" ? Color.green : Color.secondary)
                                        }
                                        Spacer(minLength: 8)
                                        if itemProgress > 0 {
                                            Text("\(Int(itemProgress * 100))%")
                                                .font(.footnote.monospacedDigit())
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.leading, 8)
                                    .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("\(item.url.lastPathComponent)，\(item.status)，进度 \(Int(itemProgress * 100))%")
                                .disabled(model.isBusy)
                                HStack(spacing: 2) {
                                    Button {
                                        NSWorkspace.shared.open(model.outputFolder(for: item))
                                    } label: {
                                        Image(systemName: "folder")
                                            .frame(width: 26, height: 26)
                                    }
                                    .buttonStyle(.plain)
                                    .help("打开输出文件夹")
                                    Button(role: .destructive) {
                                        model.removeQueueItem(item.id)
                                    } label: {
                                        Image(systemName: "trash")
                                            .frame(width: 26, height: 26)
                                    }
                                    .buttonStyle(.plain)
                                    .help("从处理队列删除")
                                    .disabled(model.isBusy)
                                }
                                .padding(.trailing, 5)
                            }
                            .padding(.vertical, 2)
                            .background {
                                GeometryReader { geometry in
                                    ZStack(alignment: .leading) {
                                        RoundedRectangle(cornerRadius: 10)
                                            .fill(Color(nsColor: .controlBackgroundColor))
                                        Rectangle()
                                            .fill(Color(red: 0.70, green: 1.0, blue: 0.68).opacity(0.24))
                                            .frame(width: geometry.size.width * itemProgress, height: geometry.size.height)
                                            .animation(.linear(duration: 0.3), value: itemProgress)
                                    }
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                                }
                            }
                            .overlay {
                                RoundedRectangle(cornerRadius: 10)
                                    .strokeBorder(item.id == model.selectedQueueItemID ? Color.accentColor.opacity(0.5) : Color.secondary.opacity(0.15), lineWidth: 1)
                            }
                        }
                        if model.tracks.count > 1 {
                            Picker("音轨", selection: $model.selectedTrack) {
                                ForEach(model.tracks) { track in Text(track.title).tag(track.index) }
                            }
                        }
                        Divider().padding(.vertical, 2)
                        HStack(alignment: .top, spacing: 9) {
                            if model.isBusy { ProgressView().controlSize(.small) }
                            else if case .finished = model.phase { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                            else if case .failed = model.phase { Image(systemName: "xmark.circle.fill").foregroundStyle(.red) }
                            else { Image(systemName: "info.circle").foregroundStyle(.secondary) }
                            Text(model.status).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                        if model.isBusy && model.phase != .inspecting {
                            ProgressView(value: model.progress)
                            Text("总进度 \(Int(model.progress * 100))%")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        if let reason = model.blockReason {
                            Label(reason, systemImage: "arrow.turn.down.right").font(.footnote).foregroundStyle(.secondary)
                        }
                        if case .failed(let details) = model.phase {
                            DisclosureGroup("显示引擎错误详情") {
                                Text(details).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                            }
                        }
                        if case .finished = model.phase {
                            HStack { Spacer(); Button("在访达中显示") { if let outputURL = model.outputURL { NSWorkspace.shared.activateFileViewerSelecting([outputURL]) } } }
                        }
                    }
                    .onDrop(of: [.fileURL], isTargeted: $windowState.isDropTargeted) { providers in
                        guard !providers.isEmpty, !model.isBusy else { return false }
                        for provider in providers {
                            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                                guard let url else { return }
                                Task { @MainActor in model.addInputURLs([url]) }
                            }
                        }
                        return true
                    }
                    .background(windowState.isDropTargeted ? Color.accentColor.opacity(0.08) : .clear,
                                in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [7, 5])))
                } header: {
                    HStack {
                        Text("处理队列")
                        Spacer()
                        Text("完成 \(model.completedTaskCount) · 进行中 \(model.runningTaskCount) · 等待 \(model.waitingTaskCount)")
                            .foregroundStyle(.secondary)
                        if model.failedTaskCount > 0 {
                            Text("失败 \(model.failedTaskCount)")
                                .foregroundStyle(.red)
                        }
                        Button("清除已完成", action: model.clearCompletedTasks)
                            .disabled(!model.canClearCompletedTasks)
                    }
                }

            }
            .formStyle(.grouped)
            .frame(maxWidth: .infinity)
            .scrollContentBackground(.hidden)
            outputLogPanel
            HStack(alignment: .center, spacing: 16) {
                Spacer()
                if model.failedTaskCount > 0 {
                    Button("仅重试失败项（\(model.failedTaskCount)）", action: model.retryFailedTasks)
                        .disabled(!model.canRender)
                }
                Button {
                    if model.canCancelRender { model.cancel() } else { model.requestRender() }
                } label: {
                    Label(model.canCancelRender ? "取消队列" : "渲染全部任务（\(model.queueItems.count)）", systemImage: model.canCancelRender ? "stop.fill" : "waveform")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(model.phase == .inspecting || (!model.canCancelRender && !model.canRender))
                .help(model.canCancelRender ? "停止当前任务并取消后续队列" : (model.blockReason ?? "按列表顺序渲染全部音频任务"))
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
        }
    }

    private var playbackLibrary: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("播放列表").font(.title2.weight(.semibold))
                Spacer()
                Button("清除", role: .destructive) {
                    for url in player.files { player.remove(url) }
                }.buttonStyle(.plain)
            }.padding(14)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(player.files, id: \.self) { url in
                        Button { player.select(url) } label: {
                            HStack(spacing: 10) {
                                if let image = player.artwork[url] {
                                    Image(nsImage: image).resizable().scaledToFill()
                                } else {
                                    Image(systemName: "music.note")
                                        .frame(width: 36, height: 36)
                                        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                                    Text(url.pathExtension.uppercased()).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(10)
                        }
                        .buttonStyle(.plain)
                        .background(player.file == url ? Color.accentColor.opacity(0.14) : .clear)
                        Divider()
                    }
                }
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.secondary.opacity(0.22)))
    }

    private var miniTransport: some View {
        HStack(spacing: 14) {
            Button { player.seek(to: max(0, player.elapsed - 10)) } label: { Image(systemName: "backward.fill") }
            Button { if player.playing { player.pause() } else { player.play() } } label: {
                Image(systemName: player.playing && !player.paused ? "pause.fill" : "play.fill")
                    .font(.title2)
            }
            Button { player.seek(to: min(player.duration, player.elapsed + 10)) } label: { Image(systemName: "forward.fill") }
            Button {
                withAnimation(.easeInOut(duration: 0.24)) { navigation.playlistPresented.toggle() }
            } label: {
                Image(systemName: navigation.playlistPresented ? "list.bullet.rectangle.fill" : "list.bullet.rectangle")
            }
            .help("显示或隐藏播放列表")
            if let file = player.file {
                if let image = player.artwork[file] { Image(nsImage: image).resizable().scaledToFill().frame(width: 34, height: 34).clipShape(RoundedRectangle(cornerRadius: 6)) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(file.deletingPathExtension().lastPathComponent).lineLimit(1)
                    Text(player.status).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else { Text("未选择歌曲").foregroundStyle(.secondary) }
            Spacer()
            Slider(value: Binding(get: { player.elapsed }, set: { player.seek(to: $0) }), in: 0...max(1, player.duration))
                .frame(maxWidth: 420)
        }
        .padding(.horizontal, 22).padding(.vertical, 10)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(.secondary.opacity(0.18)))
    }

    private var outputLogPanel: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("输出日志").font(.footnote.weight(.medium)).foregroundStyle(.secondary)
                Spacer()
                Picker("最低等级", selection: $model.minimumLogLevel) {
                    ForEach(OutputLogLevel.allCases) { level in Text(level.rawValue).tag(level) }
                }.pickerStyle(.menu).fixedSize()
            }
            ScrollView {
                Text(model.outputLog.isEmpty ? "暂无符合当前等级的日志" : model.outputLog)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 90)
            .padding(7)
            .background(Color(nsColor: .textBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func queueArtwork(_ item: AudioQueueItem) -> some View {
        Group {
            if let data = item.artworkData,
               let image = QueueArtworkImageCache.shared.image(for: item.url, data: data) {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    Color.secondary.opacity(0.12)
                    Image(systemName: "waveform")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var outputSummary: String {
        var parts: [String] = []
        if model.outputMultichannel, let url = model.outputURL { parts.append("多声道 \(model.speakerOutputExtension.uppercased())：\(url.lastPathComponent)") }
        return parts.joined(separator: "  ·  ")
    }

    private var buildInformation: String {
        let bundle = Bundle.main
        let version = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.4.0"
        return "版本 \(version)"
    }

    private func chooseInputFiles() {
        let panel = NSOpenPanel(); panel.allowedContentTypes = [.audio, .mpeg4Audio, .mpeg4Movie, .movie]
        panel.allowsMultipleSelection = true; panel.canChooseFiles = true; panel.canChooseDirectories = true
        panel.prompt = "添加"
        if panel.runModal() == .OK { model.addInputURLs(panel.urls) }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true
        panel.canCreateDirectories = true; panel.allowsMultipleSelection = false; panel.prompt = "选择自定义文件夹"
        if panel.runModal() == .OK, let url = panel.url { model.chooseOutputFolder(url) }
    }
}

private extension View {
    @ViewBuilder
    func navigationGlass(selected: Bool) -> some View {
        if #available(macOS 26.0, *) {
            self.buttonStyle(.plain)
                .glassEffect(.regular.tint(selected ? Color.accentColor.opacity(0.3) : .clear).interactive(),
                             in: RoundedRectangle(cornerRadius: 12))
        } else {
            self.buttonStyle(.plain).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.accentColor : .clear))
        }
    }

    @ViewBuilder
    func liquidGlassSurface(cornerRadius: CGFloat) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        } else {
            self.background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

@MainActor
private final class QueueArtworkImageCache {
    static let shared = QueueArtworkImageCache()
    private let images = NSCache<NSString, NSImage>()

    func image(for url: URL, data: Data) -> NSImage? {
        let key = url.standardizedFileURL.path as NSString
        if let cached = images.object(forKey: key) { return cached }
        guard let image = NSImage(data: data) else { return nil }
        images.setObject(image, forKey: key)
        return image
    }
}

@MainActor
private final class WorkspaceNavigation: ObservableObject {
    @Published var page = "播放 Atmos"
    @Published var creditTaps = 0
    @Published var playlistPresented = true
}
