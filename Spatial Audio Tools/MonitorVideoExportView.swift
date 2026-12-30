import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import AVFoundation
import SceneKit
import os

private enum MonitorExportPanelMetrics {
    static let settingRowHeight: CGFloat = 24
    static let rowSpacing: CGFloat = 10
    static let contentPadding: CGFloat = 8
    static let panelContentHeight: CGFloat = 24 * 3 + 10 * 2 + 8 * 2
}

private enum MonitorVideoBackground: String, CaseIterable, Identifiable {
    case defaultGray
    case albumArtworkStatic

    var id: String { rawValue }

    var title: String {
        switch self {
        case .defaultGray: return "默认（灰色）"
        case .albumArtworkStatic: return "专辑封面取色（静态）"
        }
    }
}

enum ExportViewpoint: String, CaseIterable, Identifiable {
    case custom
    case angle
    case rear
    case left
    case right
    case overhead

    var id: String { rawValue }

    var title: String {
        switch self {
        case .custom: return "当前视角"
        case .angle: return "角度"
        case .rear: return "后侧"
        case .left: return "左侧"
        case .right: return "右侧"
        case .overhead: return "俯视"
        }
    }

    /// `.custom` keeps the playback camera pose and must stay nil so the
    /// renderer does not refit the lens for a requested orbit.
    var usesPlaybackOrbit: Bool { self == .custom }

    func orbit(preservingCurrent current: SpeakerMonitorViewpoint.Orbit,
               style: ObjectMonitorStyle) -> SpeakerMonitorViewpoint.Orbit? {
        guard !usesPlaybackOrbit else { return nil }
        switch self {
        case .custom: return nil
        case .angle: return SpeakerMonitorViewpoint.anglePreset(for: style)
        case .rear: return .init(yaw: SpeakerMonitorViewpoint.rearYaw, pitch: 0, zoom: 1)
        case .left: return .init(yaw: SpeakerMonitorViewpoint.leftYaw, pitch: 0, zoom: 1)
        case .right: return .init(yaw: SpeakerMonitorViewpoint.rightYaw, pitch: 0, zoom: 1)
        case .overhead:
            return .init(yaw: SpeakerMonitorViewpoint.overheadYaw,
                         pitch: SpeakerMonitorViewpoint.maximumPitch, zoom: 1)
        }
    }
}

/// The export page renders its own canvas copy, so it must be able to choose a
/// monitor style without mutating the monitor the user is watching.
enum MonitorVideoExportStyleOptions: String, CaseIterable, Identifiable {
    case followPlayback
    case logicPro
    case dolbyRoom
    case dolbyPerson

    var id: String { rawValue }

    var title: String {
        // Follow mode is a real choice here: the page has its own canvas copy,
        // so "跟随播放器" is only resolved at export time.
        style?.displayName ?? "跟随播放器"
    }

    var style: ObjectMonitorStyle? {
        switch self {
        case .followPlayback: nil
        case .logicPro: .logicPro
        case .dolbyRoom: .dolbyAtmosRenderer
        case .dolbyPerson: .dolbyReferencePlayerPerson
        }
    }
}

enum MonitorVideoAppearance: String, CaseIterable, Identifiable {
    case dark, light
    var id: Self { self }
    var title: String { self == .dark ? "深色" : "浅色" }
    var symbol: String { self == .dark ? "moon.fill" : "sun.max.fill" }
    var colorScheme: ColorScheme { self == .dark ? .dark : .light }
    /// The appearance the playback monitor is showing right now.
    static func current(_ scheme: ColorScheme) -> MonitorVideoAppearance {
        scheme == .light ? .light : .dark
    }
}

/// Export the monitor as a video from the same workspace layout used by the decoder pages.
struct MonitorVideoExportView: View {
    @Environment(\.locale) private var locale
    @ObservedObject var player: PlaybackModel
    @StateObject private var exportPlayer = PlaybackModel()
    let canvasReference: MonitorCanvasReference
    @ObservedObject var queue: MonitorVideoExportQueue
    @State private var resolution = "1920 × 1080"
    @State private var frameRate = "60 fps"
    @State private var videoBackground: MonitorVideoBackground = .defaultGray
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("playbackObjectMonitorShowsColors") private var showsObjectColors = false
    @AppStorage("playbackObjectMonitorShowsNumbers") private var showsObjectNumbers = true
    @AppStorage("playbackObjectMonitorSmoothsMotion") private var smoothsObjectMotion = true
    @State private var muteBedObjects = false
    @State private var exportStyle: MonitorVideoExportStyleOptions = .followPlayback
    /// Multi-select: every checked viewpoint produces its own video.
    @State private var exportViewpoints: Set<ExportViewpoint> = [.custom]
    /// Multi-select: every checked appearance produces its own video. Seeded
    /// from the monitor's current scheme so an untouched export still yields
    /// the single video it used to; the light/dark buttons let it produce both.
    @State private var exportAppearances: Set<MonitorVideoAppearance> = []
    @State private var seededAppearances = false
    @ObservedObject private var exportLog: DecoderOutputLog
    private var isExporting: Bool { queue.activeSource != nil }

    init(player: PlaybackModel, canvasReference: MonitorCanvasReference,
         queue: MonitorVideoExportQueue) {
        self.player = player
        self.canvasReference = canvasReference
        self.queue = queue
        _exportLog = ObservedObject(wrappedValue: queue.exportLog)
    }

    private var exportURL: URL? {
        queue.selectedURL ?? queue.sourceFiles.first
    }

    private var outputName: String {
        let base = exportURL?.deletingPathExtension().lastPathComponent ?? "monitor-export"
        return "\(base)-monitor.mp4"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                settings
                monitorDisplaySettings
                queueView
                DecoderOutputLogView(log: exportLog)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    if let exportStatus = queue.exportStatus {
                        Text(exportStatus).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if let activeSource = queue.activeSource {
                        ProgressView(value: queue.queueProgress[activeSource] ?? 0).frame(maxWidth: 150)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    if isExporting { queue.exportTask?.cancel() }
                    else { beginExport() }
                } label: {
                    Label(LocalizedStringKey(isExporting ? "停止导出" : "导出视角视频"),
                          systemImage: isExporting ? "stop.fill" : "square.and.arrow.up")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.borderedProminent)
                .tint(isExporting ? .secondary : .accentColor)
                .controlSize(.large)
                .disabled(!isExporting && (exportURL == nil || queue.destination == nil))
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 8)
            .padding(.bottom, PlaybackTransportView.contentClearance)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: seedAppearances)
    }

    /// Pre-check the appearance buttons with the monitor's current theme so the
    /// default run stays single-video; the user can tick both for a dark/light
    /// pair. The canvas may not exist yet, so fall back to the system scheme.
    private func seedAppearances() {
        guard !seededAppearances else { return }
        seededAppearances = true
        guard exportAppearances.isEmpty else { return }
        let scheme = (try? canvasReference.resolve().currentColorScheme) ?? colorScheme
        exportAppearances = [MonitorVideoAppearance.current(scheme)]
    }

    private var settings: some View {
        DecodePanelLayout(minimum: 302, maximumColumns: 2, spacing: 20) {
            GroupBox {
                VStack(alignment: .leading, spacing: MonitorExportPanelMetrics.rowSpacing) {
                    HStack {
                        Text("视频分辨率")
                        Spacer()
                        Picker("视频分辨率", selection: $resolution) {
                            Text("1920 × 1080").tag("1920 × 1080")
                            Text("2560 × 1440").tag("2560 × 1440")
                            Text("3840 × 2160").tag("3840 × 2160")
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                    .frame(height: MonitorExportPanelMetrics.settingRowHeight)
                    HStack {
                        Text("视频帧率")
                        Spacer()
                        Picker("视频帧率", selection: $frameRate) {
                            Text("24 fps").tag("24 fps")
                            Text("30 fps").tag("30 fps")
                            Text("60 fps").tag("60 fps")
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                    .frame(height: MonitorExportPanelMetrics.settingRowHeight)
                    HStack(spacing: 10) {
                        Text("视频背景")
                        Spacer(minLength: 0)
                        Picker("视频背景", selection: $videoBackground) {
                            ForEach(MonitorVideoBackground.allCases) { background in
                                Text(LocalizedStringKey(background.title)).tag(background)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .fixedSize()
                    }
                        .frame(height: MonitorExportPanelMetrics.settingRowHeight)
                }
                .padding(MonitorExportPanelMetrics.contentPadding)
                .frame(maxWidth: .infinity, minHeight: MonitorExportPanelMetrics.panelContentHeight,
                       alignment: .topLeading)
            } label: { Text("视频设置").font(.headline) }
            GroupBox {
                VStack(alignment: .leading, spacing: MonitorExportPanelMetrics.rowSpacing) {
                    HStack {
                        Text("输出文件").foregroundStyle(.secondary)
                        Spacer()
                        Button("选择文件…", action: chooseDestination)
                    }
                    Group {
                        if let destination = queue.destination { Text(verbatim: destination.path) }
                        else { Text("请选择 MP4 输出文件") }
                    }
                        .font(.footnote).foregroundStyle(.secondary)
                        .lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                    HStack {
                        Spacer()
                        Button("打开输出文件夹", action: openOutputFolder)
                            .disabled(queue.destination == nil && exportURL == nil)
                    }
                }
                .padding(MonitorExportPanelMetrics.contentPadding)
                .frame(maxWidth: .infinity, minHeight: MonitorExportPanelMetrics.panelContentHeight,
                       alignment: .topLeading)
            } label: { Text("保存位置").font(.headline) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isExporting)
    }

    private var queueView: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                if queue.sourceFiles.isEmpty {
                    Button(action: chooseSources) {
                        Text("点击选择音频，或拖入音频、文件夹及右侧列表中的歌曲")
                            .font(.callout).foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: .infinity, minHeight: 160)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                ForEach(queue.sourceFiles, id: \.self) { url in queueRow(url) }
                if !queue.sourceFiles.isEmpty {
                    Button(action: chooseSources) {
                        Text("点击或拖入以继续添加音频、文件夹或歌曲")
                            .font(.footnote).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).disabled(isExporting)
                    HStack {
                        Button("清空列表") { queue.clear() }.disabled(isExporting)
                        Spacer()
                        Text("选择一首歌曲作为监视器视频源")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 180, alignment: .topLeading)
        } label: {
            HStack {
                Text("处理队列")
                Spacer()
                Text("共 \(queue.sourceFiles.count) 首").foregroundStyle(.secondary)
                Button("清除列表") { queue.clear() }
                    .disabled(queue.sourceFiles.isEmpty || isExporting)
            }
        }
        .modifier(FileImportDropTarget(title: "监视器视频队列", enabled: !isExporting,
            itemCounts: Just(queue.sourceFiles.count).eraseToAnyPublisher(), accept: acceptDrop))
    }

    private var monitorDisplaySettings: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: MonitorExportPanelMetrics.rowSpacing) {
                HStack(spacing: 10) {
                    Text("监视器样式")
                    Spacer(minLength: 0)
                    Picker("监视器样式", selection: $exportStyle) {
                        ForEach(MonitorVideoExportStyleOptions.allCases) { style in
                            Text(LocalizedStringKey(style.title)).tag(style)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).fixedSize()
                }
                .frame(height: MonitorExportPanelMetrics.settingRowHeight)
                viewpointSelection
                appearanceSelection
                displayToggles
            }
            .padding(MonitorExportPanelMetrics.contentPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        } label: {
            Text("监视器设置").font(.headline)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(isExporting)
    }

    /// One video per checked viewpoint. "当前视角" keeps the playback camera;
    /// the presets refit the lens for the video aspect, so they can be combined.
    private var viewpointSelection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("导出视角")
                Spacer(minLength: 0)
                if exportViewpoints.isEmpty {
                    Text("至少选择一个").font(.footnote).foregroundStyle(.secondary)
                } else if exportViewpoints.count > 1 {
                    Text("\(exportViewpoints.count) 个视频").font(.footnote).foregroundStyle(.secondary)
                }
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) { viewpointButtons(ExportViewpoint.allCases) }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) { viewpointButtons(Array(ExportViewpoint.allCases.prefix(3))) }
                    HStack(spacing: 6) { viewpointButtons(Array(ExportViewpoint.allCases.dropFirst(3))) }
                }
            }
        }
    }

    private var appearanceSelection: some View {
        HStack(spacing: 10) {
            Text("监视器外观")
            Spacer(minLength: 0)
            HStack(spacing: 6) {
                ForEach(MonitorVideoAppearance.allCases) { appearance in
                    let selected = exportAppearances.contains(appearance)
                    Button {
                        if selected { exportAppearances.remove(appearance) }
                        else { exportAppearances.insert(appearance) }
                    } label: {
                        Label(LocalizedStringKey(appearance.title), systemImage: appearance.symbol)
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(.bordered)
                    .tint(selected ? Color.accentColor : Color.secondary)
                    .help("按\(WorkspaceLanguage.text(appearance.title, locale: locale))外观导出一条视频")
                    .accessibilityValue(selected ? "已选择" : "未选择")
                }
            }
            .fixedSize()
        }
        .frame(height: MonitorExportPanelMetrics.settingRowHeight)
    }

    private func viewpointButtons(_ viewpoints: [ExportViewpoint]) -> some View {
        ForEach(viewpoints) { viewpoint in
            let binding = Binding(
                get: { exportViewpoints.contains(viewpoint) },
                set: { isOn in
                    if isOn { exportViewpoints.insert(viewpoint) }
                    else { exportViewpoints.remove(viewpoint) }
                }
            )
            Toggle(LocalizedStringKey(viewpoint.title), isOn: binding)
                .toggleStyle(.button)
                .buttonStyle(.bordered)
                .tint(binding.wrappedValue ? Color.accentColor : Color.secondary)
                .frame(minWidth: 60)
                .help("导出「\(WorkspaceLanguage.text(viewpoint.title, locale: locale))」视角的视频")
                .accessibilityValue(binding.wrappedValue ? "已选择" : "未选择")
        }
    }

    private var displayToggles: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) {
                Toggle("显示颜色", isOn: $showsObjectColors)
                Toggle("显示 Object 编号", isOn: $showsObjectNumbers)
                Toggle("Object 流畅化", isOn: $smoothsObjectMotion)
                Toggle("静音声床位置的 Object", isOn: $muteBedObjects)
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    Toggle("显示颜色", isOn: $showsObjectColors)
                    Toggle("显示 Object 编号", isOn: $showsObjectNumbers)
                }
                HStack(spacing: 14) {
                    Toggle("Object 流畅化", isOn: $smoothsObjectMotion)
                    Toggle("静音声床位置的 Object", isOn: $muteBedObjects)
                }
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func openOutputFolder() {
        guard let folder = (queue.destination ?? exportURL)?.deletingLastPathComponent() else { return }
        NSWorkspace.shared.open(folder)
    }

    private func queueRow(_ url: URL) -> some View {
        let selected = exportURL == url
        return HStack(spacing: 10) {
            Button { selectForExport(url) } label: {
                HStack(spacing: 10) {
                    if let image = queue.artworks[url] {
                        Image(nsImage: image).resizable().scaledToFill()
                            .frame(width: 40, height: 40).clipShape(RoundedRectangle(cornerRadius: 7))
                    } else {
                        Image(systemName: "waveform")
                            .frame(width: 40, height: 40).foregroundStyle(Color.accentColor)
                            .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayTitle(for: url)).font(.body.weight(.medium))
                            .lineLimit(1).truncationMode(.middle)
                        let fraction = queue.queueProgress[url] ?? 0
                        if url == queue.activeSource || (fraction > 0 && fraction < 1) {
                            ProgressView(value: fraction)
                                .progressViewStyle(.linear)
                                .frame(maxWidth: 180)
                            Group {
                                if url == queue.activeSource, queue.totalSegments > 0 {
                                    Text("正在处理第 \(queue.currentSegment) / \(queue.totalSegments) 段")
                                } else if url == queue.activeSource {
                                    Text("正在准备导出…")
                                } else {
                                    Text("正在处理 \(Int(fraction * 100))%")
                                }
                            }
                            .font(.footnote).foregroundStyle(.secondary)
                        } else {
                            Label(LocalizedStringKey(fraction == 1 ? "已完成" : "待导出"),
                                  systemImage: fraction == 1 ? "checkmark.circle.fill" : "circle")
                                .font(.footnote)
                                .foregroundStyle(fraction == 1 ? Color.accentColor : .secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 4) {
                        Text(LocalizedStringKey(selected ? "待导出" : "队列"))
                            .font(.footnote).foregroundStyle(selected ? Color.accentColor : .secondary)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            }
            .buttonStyle(.plain).disabled(isExporting)
            Button { queue.remove(url) } label: {
                Image(systemName: "trash").frame(width: 26, height: 26)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .disabled(isExporting).help("从队列移除")
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(WorkspacePanelSurface(fallback: Color(nsColor: .controlBackgroundColor), cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? Color.accentColor.opacity(0.55) : Color.secondary.opacity(0.15), lineWidth: 1)
        }
    }

    private func displayTitle(for url: URL) -> String {
        let candidate = queue.titles[url] ?? player.title(for: url)
        let filename = url.lastPathComponent
        let stem = url.deletingPathExtension().lastPathComponent
        if candidate.caseInsensitiveCompare(filename) == .orderedSame
            || candidate.caseInsensitiveCompare(stem) == .orderedSame {
            return stem
        }
        return candidate
    }

    private func selectForExport(_ url: URL) {
        queue.selectedURL = url
        queue.updateDefaultDestination()
    }

    private func acceptDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !providers.isEmpty, !isExporting else { return false }
        Task { @MainActor in
            let urls = await FileImportDrop.urls(from: providers)
            guard !urls.isEmpty else { return }
            appendSources(urls)
        }
        return true
    }

    private func chooseSources() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        guard panel.runModal() == .OK else { return }
        appendSources(panel.urls)
    }

    private func appendSources(_ urls: [URL]) {
        let files = urls.flatMap { url -> [URL] in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [url] }
            return FileManager.default.enumerator(at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])?.allObjects as? [URL] ?? []
        }.filter(Self.isSupportedAudio)
        queue.append(files)
    }

    private static func isSupportedAudio(_ url: URL) -> Bool {
        let extensions: Set<String> = ["m4a", "mp4", "mov", "ac4", "eac3", "ec3", "ac3", "wav", "wave", "bwf", "bw64", "rf64", "flac", "aif", "aiff", "aifc", "mp3", "aac", "ogg", "oga", "opus", "caf", "wma", "ape", "wv", "av3a", "avs3a", "ts", "m2ts", "mts", "mhas", "mpegh", "mhm"]
        return extensions.contains(url.pathExtension.lowercased())
            || PlaybackMetadataReader.hasMHASSync(url) || AudioVividDecoder.isCandidate(url)
    }

    private func chooseDestination() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = outputName
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.canCreateDirectories = true
        if panel.runModal() == .OK { queue.destination = panel.url }
    }

    private func beginExport() {
        guard let source = exportURL, let destination = queue.destination else { return }
        let parts = resolution.split(separator: "×").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { return }
        let fps = Int(frameRate.split(separator: " ").first ?? "60") ?? 60
        let logger = Logger(subsystem: "com.xiaoliya.spatools", category: "MonitorVideoExport")
        exportLog.append("开始导出：\(source.path)", module: "MonitorVideoExport")
        exportLog.append("监视器材质与视角跟随播放器；分辨率：\(resolution)；帧率：\(fps)；背景：\(videoBackground.title)", module: "MonitorVideoExport")
        logger.info("Export requested for \(source.lastPathComponent, privacy: .public); playback monitor material and viewpoint; audio=none; background=\(videoBackground.rawValue, privacy: .public)")
        exportPlayer.objectRenderer = player.objectRenderer
        exportPlayer.dolbyResearchCompatibility = player.dolbyResearchCompatibility
        queue.activeSource = source
        queue.currentSegment = 0
        queue.totalSegments = 0
        queue.exportStatus = "正在准备监视器导出…"
        queue.queueProgress[source] = 0
        queue.exportTask = Task { @MainActor in
            defer {
                exportPlayer.stop()
                exportPlayer.endMonitorExport()
            }
            var stagedURLs: [URL] = []
            var audioWorkDirectory: URL?
            defer {
                if let audioWorkDirectory { try? FileManager.default.removeItem(at: audioWorkDirectory) }
            }
            do {
                try await exportPlayer.prepareMonitorExportSource(source)
                for _ in 0..<100 where exportPlayer.isClassifyingInput || exportPlayer.duration <= 0 {
                    try await Task.sleep(for: .milliseconds(50))
                }
                let duration = max(1, exportPlayer.duration)
                queue.totalSegments = max(1, (max(1, Int(ceil(duration * Double(fps)))) + fps * 2 - 1) / (fps * 2))
                let playbackCanvas = try canvasReference.resolve()
                let canvas = playbackCanvas.makeExportCanvas()
                let originalObjects = canvas.currentObjects
                let originalStyle = canvas.currentMonitorStyle
                let originalColors = canvas.showsObjectColors
                let originalNumbers = canvas.showsObjectNumbers
                let originalSmooth = canvas.smoothsObjectMotion
                let originalProvider = canvas.objectFrameProvider
                let originalAnimating = canvas.objectsAnimating
                let originalMuteBedObjects = exportPlayer.objectMonitor.muteBedObjects
                let originalYaw = canvas.yaw
                let originalPitch = canvas.pitch
                let originalZoom = canvas.zoom
                defer {
                    canvas.updateMonitorStyle(originalStyle)
                    canvas.showsObjectColors = originalColors
                    canvas.showsObjectNumbers = originalNumbers
                    canvas.smoothsObjectMotion = originalSmooth
                    canvas.objectFrameProvider = originalProvider
                    canvas.objectsAnimating = originalAnimating
                    exportPlayer.objectMonitor.muteBedObjects = originalMuteBedObjects
                    canvas.synchronizeOrbit(yaw: originalYaw, pitch: originalPitch, zoom: originalZoom, animating: false)
                    canvas.objectsAnimating = false
                    canvas.updateObjects(originalObjects)
                    canvas.objectsAnimating = originalAnimating
                    canvas.endExportPresentation()
                    canvas.updateCamera(); canvas.needsDisplay = true; canvas.displayIfNeeded()
                    canvas.stopDisplayLink()
                    canvas.scene = nil
                }
                canvas.updateMonitorStyle(originalStyle)
                // The style picker can override the live monitor for this
                // export; the private canvas copy keeps playback untouched.
                let targetStyle = exportStyle.style ?? originalStyle
                canvas.updateMonitorStyle(targetStyle)
                canvas.showsObjectColors = showsObjectColors
                canvas.showsObjectNumbers = showsObjectNumbers
                canvas.smoothsObjectMotion = smoothsObjectMotion
                exportPlayer.objectMonitor.muteBedObjects = muteBedObjects
                // The export canvas keeps its camera frozen, so its toggle
                // setters cannot lay out labels on their own. Refresh both
                // appearances explicitly after the final style is in place.
                canvas.refreshExportObjectAppearance()
                // Match the playback monitor: switching style snaps the orbit to
                // that style's angle preset. Keeping the playback angle only
                // when the style is unchanged preserves the user's drag.
                let styleOrbit = targetStyle == originalStyle
                    ? nil : SpeakerMonitorViewpoint.anglePreset(for: targetStyle)
                let playbackOrbit = SpeakerMonitorViewpoint.Orbit(
                    yaw: originalYaw, pitch: originalPitch, zoom: originalZoom)
                exportLog.append("监视器样式：\(targetStyle.displayName)（\(exportStyle.title)），颜色=\(showsObjectColors)，编号=\(showsObjectNumbers)，流畅化=\(smoothsObjectMotion)，静音声床 Object=\(muteBedObjects)", module: "MonitorVideoExport")
                logger.info("Export monitor style=\(targetStyle.rawValue, privacy: .public) source=\(self.exportStyle.rawValue, privacy: .public)")
                try exportPlayer.beginMonitorExportDecode(duration: duration)
                canvas.beginExportPresentation(); canvas.objectsAnimating = originalSmooth
                // Order the checked viewpoints so combined exports are
                // deterministic regardless of the click order.
                let views = exportViewpoints.isEmpty ? [ExportViewpoint.custom] : ExportViewpoint.allCases.filter { exportViewpoints.contains($0) }
                let selectedViews: [ExportViewpoint] = views
                let selectedAppearances = exportAppearances.isEmpty
                    ? [MonitorVideoAppearance.current(canvas.currentColorScheme)]
                    : MonitorVideoAppearance.allCases.filter { exportAppearances.contains($0) }
                let variants = selectedAppearances.flatMap { appearance in
                    selectedViews.map { (appearance: appearance, viewpoint: $0) }
                }
                let isEAC3JOC = exportPlayer.metadata[source]?.audioFormat == "E-AC-3 JOC"
                var stereoAudio: URL?
                if isEAC3JOC {
                    let work = FileManager.default.temporaryDirectory
                        .appendingPathComponent("MonitorAudioMux-\(UUID().uuidString)", isDirectory: true)
                    audioWorkDirectory = work
                    queue.exportStatus = "正在将 E-AC-3 JOC 解码为 2.0…"
                    exportLog.append("将 E-AC-3 JOC 解码为 Dolby 2.0 双声道，音频从 0 秒对齐并匹配视频时长", module: "MonitorVideoExport")
                    stereoAudio = try await MonitorSegmentRenderer.decodeEAC3JOCStereoAudio(source: source, in: work)
                }
                for (index, variant) in variants.enumerated() {
                    let (appearance, viewpoint) = variant
                    try exportPlayer.beginMonitorExportDecode(duration: duration)
                    canvas.beginExportPresentation()
                    canvas.updateObjects([])
                    canvas.objectsAnimating = smoothsObjectMotion
                    let backgroundColor = self.videoBackgroundColor(for: source, appearance: appearance)
                    exportLog.append("开始 \(viewpoint.title) · \(appearance.title)；背景 sRGB：\(backgroundColor)", module: "MonitorVideoExport")
                    // A per-viewpoint orbit refits the lens for the video aspect;
                    // "当前视角" keeps the playback camera untouched.
                    let orbit = viewpoint.orbit(preservingCurrent: playbackOrbit, style: targetStyle)
                        ?? styleOrbit ?? playbackOrbit
                    exportLog.append("准备视角 \(viewpoint.title)：yaw=\(orbit.yaw)，pitch=\(orbit.pitch)，zoom=\(orbit.zoom)", module: "MonitorVideoExport")
                    let segmentDirectory = FileManager.default.temporaryDirectory
                        .appendingPathComponent("MonitorVideoSegments-\(UUID().uuidString)", isDirectory: true)
                    try FileManager.default.createDirectory(at: segmentDirectory, withIntermediateDirectories: true)
                    defer { try? FileManager.default.removeItem(at: segmentDirectory) }
                    let renderingStarted = CACurrentMediaTime()
                    // Only an explicit orbit asks the renderer to refit the lens.
                    // "当前视角" without a style change keeps the playback lens.
                    let requestedOrbit = viewpoint.usesPlaybackOrbit ? styleOrbit : orbit
                    let segments = try await MonitorSegmentRenderer.export(player: exportPlayer, canvas: canvas,
                        duration: duration, width: parts[0], height: parts[1], fps: fps,
                        directory: segmentDirectory,
                        viewpoint: requestedOrbit, backgroundColor: backgroundColor,
                        colorScheme: appearance.colorScheme) { fraction, message, currentSegment, totalSegments in
                        let overall = (Double(index) + fraction) / Double(variants.count) * 0.9
                        queue.currentSegment = currentSegment
                        queue.totalSegments = totalSegments
                        queue.queueProgress[source] = overall
                        queue.exportStatus = "\(viewpoint.title) · \(appearance.title)：\(message)"
                    }
                    exportLog.append(String(format: "%@ · %@ 渲染完成：%.2f 秒", viewpoint.title, appearance.title,
                        CACurrentMediaTime() - renderingStarted), module: "MonitorVideoExport")
                    let viewDestination = Self.outputURL(destination: destination, variants: variants,
                                                         viewpoint: viewpoint, appearance: appearance)
                    let staged = destination.deletingLastPathComponent()
                        .appendingPathComponent(".monitor-video-\(UUID().uuidString).mp4")
                    let silentStaged = destination.deletingLastPathComponent()
                        .appendingPathComponent(".monitor-video-silent-\(UUID().uuidString).mp4")
                    stagedURLs.append(staged)
                    stagedURLs.append(silentStaged)
                    logger.info("Assembling \(viewpoint.rawValue, privacy: .public) view to \(viewDestination.path, privacy: .public)")
                    exportLog.append("正在拼接 \(viewpoint.title)：\(viewDestination.path)", module: "MonitorVideoExport")
                    try await MonitorSegmentRenderer.assemble(segments: segments, duration: duration, to: silentStaged)
                    try Task.checkCancellation()
                    if let stereoAudio {
                        queue.exportStatus = "\(viewpoint.title)：正在封装 2.0 音轨…"
                        try await MonitorSegmentRenderer.muxStereoAudio(stereoAudio,
                            into: silentStaged, to: staged, duration: duration)
                    } else {
                        try Self.installExport(at: silentStaged, to: staged)
                    }
                    try Task.checkCancellation()
                    try Self.installExport(at: staged, to: viewDestination)
                }
                queue.queueProgress[source] = 1
                queue.exportStatus = "已导出 \(variants.count) 个视频"
                queue.activeSource = nil
                exportLog.append("导出完成：共 \(variants.count) 个视频", module: "MonitorVideoExport")
                logger.info("Export completed with \(variants.count, privacy: .public) videos")
            } catch is CancellationError {
                stagedURLs.forEach { try? FileManager.default.removeItem(at: $0) }
                queue.exportStatus = "已取消导出"
                queue.queueProgress[source] = 0
                queue.activeSource = nil
                exportLog.append("导出已取消", module: "MonitorVideoExport", level: .warning)
                logger.info("Export cancelled")
            } catch {
                stagedURLs.forEach { try? FileManager.default.removeItem(at: $0) }
                queue.exportStatus = "导出失败：\(error.localizedDescription)"
                queue.queueProgress[source] = 0
                queue.activeSource = nil
                exportLog.append("导出失败：\(error.localizedDescription)", module: "MonitorVideoExport", level: .error)
                logger.error("Export failed: \(error.localizedDescription, privacy: .public)")
            }
            queue.exportTask = nil
        }
    }

    private func videoBackgroundColor(for source: URL, appearance: MonitorVideoAppearance) -> NSColor {
        switch videoBackground {
        case .defaultGray:
            // Keep the exported canvas surround identical to the selected
            // monitor surface. Hard-coded gray made Logic Pro exports look
            // different from the live monitor after its material refresh.
            let style = (try? canvasReference.resolve().currentMonitorStyle) ?? .dolbyAtmosRenderer
            return SpeakerRoomSceneCanvas.surfaceColor(for: appearance.colorScheme, style: style)
        case .albumArtworkStatic:
            let artwork = queue.artworks[source] ?? exportPlayer.artwork[source] ?? player.artwork[source]
            return PlaybackArtworkPalette(image: artwork).monitorBackground(for: appearance.colorScheme)
        }
    }

    /// A single video keeps the chosen output path; several videos get a
    /// suffix per viewpoint and appearance so presets never overwrite each
    /// other. Exposed for the export smoke test.
    static func outputURL(destination: URL, variants: [(appearance: MonitorVideoAppearance, viewpoint: ExportViewpoint)],
                          viewpoint: ExportViewpoint, appearance: MonitorVideoAppearance) -> URL {
        guard variants.count > 1 else { return destination }
        let stem = destination.deletingPathExtension().lastPathComponent
        return destination.deletingLastPathComponent()
            .appendingPathComponent("\(stem)-\(viewpoint.rawValue)-\(appearance.rawValue).mp4")
    }

    private static func installExport(at stagedURL: URL, to destination: URL) throws {
        let manager = FileManager.default
        if manager.fileExists(atPath: destination.path) {
            _ = try manager.replaceItemAt(destination, withItemAt: stagedURL)
        } else {
            try manager.moveItem(at: stagedURL, to: destination)
        }
    }
}
