import SwiftUI
import UniformTypeIdentifiers
import Combine

struct SpecAC4View: View {
    @ObservedObject var session: SpecAC4Session
    let player: PlaybackModel
    let queueSources: [URL]
    let preferredQueueSource: URL?
    @State private var playlistSources: [URL] = []
    @State private var currentAC4: URL?
    @State private var outputLogExpanded = false

    private var listedSources: [URL] {
        var seen = Set<URL>()
        return (queueSources + playlistSources).map(\.standardizedFileURL)
            .filter { seen.insert($0).inserted }
    }

    private var preferredSource: URL? {
        if let source = preferredQueueSource?.standardizedFileURL, listedSources.contains(source) { return source }
        if let currentAC4, listedSources.contains(currentAC4) { return currentAC4 }
        return listedSources.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            settingsGroup("Dolby AC-4 输入") {
                LabeledContent("AC-4 文件") {
                    HStack {
                        if let source = session.source {
                            Text(source.lastPathComponent).lineLimit(1).truncationMode(.middle).help(source.path)
                        }
                        Button("选取文件…", action: selectSource)
                            .disabled(session.busy || session.runtimeIssue != nil)
                    }
                }
                if !listedSources.isEmpty {
                    Menu("从列表选取") {
                        ForEach(listedSources, id: \.self) { source in
                            Button(source.lastPathComponent) { session.inspect(source) }
                                .help(source.path)
                        }
                    }
                    .disabled(session.busy || session.runtimeIssue != nil)
                }
                if !session.presentations.isEmpty {
                    Text("形式关系").font(.headline)
                    PresentationGraph(presentations: session.presentations, selection: $session.presentationIndex)
                        .disabled(session.busy)
                    if session.selectedHasCore {
                        Picker("解码层", selection: $session.coreLayer) {
                            Text("完整层").tag(false)
                            Text("基础层").tag(true)
                        }
                        .disabled(session.busy)
                    }
                }
                if session.hasMP4Edits {
                    Label("此 MP4 有编辑列表。导出按编码时间轴，文件起点或时长可能不同。",
                          systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            settingsGroup("Dolby AC-4 输出") {
                Picker("格式", selection: $session.format) {
                    ForEach(SpecAC4Session.OutputFormat.allCases) { format in
                        Text(format.label).tag(format)
                    }
                }
                Picker("参考电平", selection: $session.normalizeLevel) {
                    Text("原始编码电平").tag(false)
                    Text("−31 dBFS").tag(true)
                }
                LabeledContent("ADM 固定衰减（dB）") {
                    Stepper(value: $session.headroom, in: 0...60, step: 1) {
                        TextField("0", value: $session.headroom, format: .number)
                            .multilineTextAlignment(.trailing).frame(width: 56)
                            .onChange(of: session.headroom) { _, value in
                                session.headroom = min(60, max(0, value))
                            }
                    }
                }
            }
            .disabled(session.busy)
            settingsGroup("Dolby AC-4 导出") {
                HStack {
                    Button("导出全部形式…", action: selectBatchDestination)
                        .buttonStyle(.borderedProminent)
                        .disabled(!session.canExport)
                    Button("导出所选形式…", action: selectDestination)
                        .disabled(!session.canExport)
                    if session.busy {
                        ProgressView().controlSize(.small)
                        Button("取消", action: session.cancel)
                    }
                    if let output = session.output {
                        Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([output]) }
                        Button("加入播放列表") { player.addFiles([output]) }
                    }
                    if let directory = session.batchDirectory {
                        Button("显示导出文件夹") { NSWorkspace.shared.open(directory) }
                    }
                }
                if let error = session.runtimeIssue ?? session.error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red).textSelection(.enabled)
                } else if let status = session.status {
                    Text(status).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !session.batchFailures.isEmpty {
                    DisclosureGroup("失败详情") {
                        ForEach(Array(session.batchFailures.enumerated()), id: \.offset) { entry in
                            Text(entry.element).font(.caption).textSelection(.enabled)
                        }
                    }
                }
                if !session.sharedObjects.isEmpty {
                    DisclosureGroup("共同对象（\(session.sharedObjects.count)）") {
                        ForEach(session.sharedObjects) { object in
                            let references = object.references.map { reference in
                                let group = reference.group.map { "（组 \($0)）" } ?? ""
                                return "P\(reference.presentation) \(reference.name)\(group)"
                            }.joined(separator: "、")
                            Text("\(object.layer == "core" ? "基础层" : "完整层") · 子流 \(object.substream) · 信号 \(object.signal) · \(references)")
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
            settingsGroup("Dolby AC-4 日志") {
                DisclosureGroup("输出日志", isExpanded: $outputLogExpanded) {
                    DecoderOutputLogView(log: session.outputLog, showsTitle: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .onReceive(player.$files.combineLatest(player.$metadata, player.$file, player.$isAC4)) { files, metadata, file, isAC4 in
            currentAC4 = isAC4 ? file?.standardizedFileURL : nil
            playlistSources = files.filter { url in
                url.pathExtension.lowercased() == "ac4" || metadata[url]?.audioFormat == "AC-4"
                    || url.standardizedFileURL == currentAC4
            }
        }
        .task(id: preferredSource) {
            guard let source = preferredSource, session.source == nil else { return }
            session.inspect(source)
        }
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
        } label: {
            Text(title).font(.headline)
        }
    }

    private func selectBatchDestination() {
        guard let source = session.source else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = source.deletingLastPathComponent()
        panel.prompt = "导出"
        panel.message = "选择保存位置。所有可解码形式及基础层将分别导出 PCM 和 ADM。"
        if panel.runModal() == .OK, let url = panel.url { session.exportAll(to: url) }
    }

    private func selectSource() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "ac4") ?? .data, .mpeg4Movie, .mpeg4Audio]
        if panel.runModal() == .OK, let url = panel.url { session.inspect(url) }
    }

    private func selectDestination() {
        guard let source = session.source, let index = session.presentationIndex else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.directoryURL = source.deletingLastPathComponent()
        let layer = session.coreLayer && session.selectedHasCore ? "_CORE" : ""
        panel.nameFieldStringValue = "\(source.deletingPathExtension().lastPathComponent)_DolbyAC4_P\(index)\(layer)_\(session.format.suffix).wav"
        if panel.runModal() == .OK, let url = panel.url { session.export(to: url) }
    }
}

private struct PresentationGraph: View {
    let presentations: [SpecAC4Session.Presentation]
    @Binding var selection: Int?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(presentations) { presentation in
                    presentationCard(presentation)
                }
            }
        }
    }

    private func presentationCard(_ presentation: SpecAC4Session.Presentation) -> some View {
        let isSelected = selection == presentation.index
        let members = (presentation.members ?? []).filter { ($0.substream ?? -1) >= 0 }

        return Button {
            selection = presentation.index
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("P\(presentation.index)")
                        .font(.headline.monospacedDigit())
                    Spacer(minLength: 4)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                            .accessibilityLabel("当前选中")
                    }
                }

                if !presentation.details.isEmpty {
                    Text(presentation.details)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }

                if presentation.hasCore == true {
                    Label("基础层 PCM · 7.1.4", systemImage: "speaker.wave.3")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                }

                if !members.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(members.enumerated()), id: \.offset) { _, member in
                            if let substream = member.substream {
                                let references = presentations.filter {
                                    $0.members?.contains(where: { $0.substream == substream }) == true
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Image(systemName: references.count > 1
                                              ? "point.3.connected.trianglepath.dotted"
                                              : "point.forward.to.point.capsulepath")
                                            .foregroundStyle(references.count > 1 ? Color.accentColor : Color.secondary)
                                        Text("子流 \(substream)").monospacedDigit()
                                        if let group = member.group, group >= 0 {
                                            Text("组 \(group)").monospacedDigit()
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    if references.count > 1 {
                                        Text("共用 · " + references.map { "P\($0.index)" }.joined(separator: " / "))
                                            .font(.caption2)
                                            .foregroundStyle(Color.accentColor)
                                    }
                                }
                                .font(.caption)
                                .help(member.role.map { "角色：\($0)" } ?? "")
                            }
                        }
                    }
                } else {
                    Text("没有子流关系信息")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 228, alignment: .leading)
            .padding(12)
            .background(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.045),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.7) : Color.secondary.opacity(0.18),
                                  lineWidth: isSelected ? 1.5 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(presentation.label + (isSelected ? "，已选中" : ""))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
