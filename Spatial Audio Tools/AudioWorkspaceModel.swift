import AVFoundation
import Combine
import SwiftUI
import UniformTypeIdentifiers

enum WorkspacePage: String, CaseIterable, Identifiable {
    case playback, render, rebuild, renderADM
    var id: String { rawValue }
    var title: String {
        switch self {
        case .playback: "播放 Atmos"
        case .render: "渲染 Atmos"
        case .rebuild: "重构 ADM"
        case .renderADM: "渲染 ADM"
        }
    }
    var symbol: String {
        switch self {
        case .playback: "play.circle"
        case .render: "hifispeaker.2"
        case .rebuild: "arrow.triangle.2.circlepath"
        case .renderADM: "waveform.path.ecg"
        }
    }
}

enum PlaybackEngine: String, CaseIterable, Identifiable {
    case system, openJOC, cavern
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "系统音频播放器"
        case .openJOC: "OpenJOC"
        case .cavern: "Cavernize"
        }
    }
}

enum AudioLayout: String, CaseIterable, Identifiable {
    case stereo = "2.0", surround = "5.1", cinema = "7.1.4", immersive = "9.1.6"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .stereo: "2.0 · Stereo"
        case .surround: "5.1 · Surround"
        case .cinema: "7.1.4 · Cinema"
        case .immersive: "9.1.6 · Immersive"
        }
    }
    var names: [String] {
        switch self {
        case .stereo: ["L", "R"]
        case .surround: ["L", "R", "C", "LFE", "Ls", "Rs"]
        case .cinema: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltf", "Rtf", "Ltr", "Rtr"]
        case .immersive: ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Lw", "Rw", "Ltf", "Rtf", "Ltm", "Rtm", "Ltr", "Rtr"]
        }
    }
}

struct AudioTrack: Identifiable, Equatable {
    let id = UUID()
    let url: URL
}

@MainActor
final class AudioWorkspaceModel: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var tracks: [AudioTrack] = []
    @Published var currentFile: URL?
    @Published var isImporting = false
    @Published var isPlaying = false
    @Published var elapsed = 0.0
    @Published var duration = 0.0
    @Published var meterLevels = Array(repeating: -60.0, count: 16)
    @Published var peakLevels = Array(repeating: -60.0, count: 16)
    @Published var outputLevels = [-60.0, -60.0]
    @Published var outputPeaks = [-60.0, -60.0]
    @Published var muted = Set<Int>()
    @Published var solo = Set<Int>()
    @Published var engine = PlaybackEngine.cavern {
        didSet { UserDefaults.standard.set(engine.rawValue, forKey: "workspace.engine") }
    }
    @Published var layout = AudioLayout.immersive {
        didSet { UserDefaults.standard.set(layout.rawValue, forKey: "workspace.layout") }
    }
    @Published var multichannel = true
    @Published var splitChannels = false
    @Published var renderStatus = "等待开始渲染"
    @Published var playerStatus = "导入音频以开始监听"
    @Published var outputDirectory: URL?
    @Published var isRendering = false
    @Published var completedRenders = 0
    @Published var renderStatuses: [URL: String] = [:]
    @Published var decoding = false

    private var player: AVAudioPlayer?
    private var meterTask: Task<Void, Never>?
    private let playbackService = AudioEngineService()
    private let renderService = AudioEngineService()
    private var selectionGeneration = UUID()
    private var renderGeneration = UUID()
    private var scopedURLs: [URL] = []
    private var scrubbing = false
    var channelNames: [String] { layout.names }
    var meterDescription: String { "立体声监听 · dBFS" }
    var outputFolder: URL? { outputDirectory ?? currentFile?.deletingLastPathComponent() }
    var canRender: Bool { !tracks.isEmpty && !isRendering && engine != .system }

    override init() {
        super.init()
        if let raw = UserDefaults.standard.string(forKey: "workspace.engine"), let saved = PlaybackEngine(rawValue: raw) { engine = saved }
        if let raw = UserDefaults.standard.string(forKey: "workspace.layout"), let saved = AudioLayout(rawValue: raw) { layout = saved }
    }

    func startMetering() {
        guard meterTask == nil else { return }
        meterTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
                guard self != nil else { return }
                self?.updateMeters()
            }
        }
    }

    func addFiles(_ urls: [URL]) {
        for url in urls where url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
        let allowed = Set(["wav", "mp3", "m4a", "eac3", "ec3", "ac3", "flac", "aiff", "caf", "mp4", "mov"])
        let candidates = urls.flatMap { url -> [URL] in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return [url] }
            let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
            return enumerator?.compactMap { $0 as? URL }.filter { allowed.contains($0.pathExtension.lowercased()) } ?? []
        }.filter { allowed.contains($0.pathExtension.lowercased()) }
        var existing = Set(tracks.map(\.url))
        let additions = candidates.filter { existing.insert($0).inserted }
        tracks.append(contentsOf: additions.map { AudioTrack(url: $0) })
        if currentFile == nil, let first = tracks.first { select(first) }
    }

    func select(_ track: AudioTrack) {
        playbackService.cancel()
        selectionGeneration = UUID()
        let generation = selectionGeneration
        player?.stop()
        player = nil
        isPlaying = false
        decoding = false
        currentFile = track.url
        elapsed = 0
        duration = 0
        clearPeaks()
        meterLevels = Array(repeating: -60, count: 16)
        outputLevels = [-60, -60]
        muted = []
        solo = []
        if ["eac3", "ec3", "ac3", "mp4", "mov"].contains(track.url.pathExtension.lowercased()) {
            decoding = true
            playerStatus = "正在解码立体声监听…"
            Task {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("Spatial-\(UUID().uuidString).wav")
                defer { try? FileManager.default.removeItem(at: temp) }
                do {
                    guard let executable = AudioEngineService.executable("OpenJOC/openjoc") else { throw NSError(domain: "AudioEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "OpenJOC 引擎不可用，请通过项目 Run 脚本重新构建。"] ) }
                    try await playbackService.run(executable: executable, arguments: ["render-joc", track.url.path, "--layout", "2.0", "--output", temp.path])
                    guard selectionGeneration == generation else { return }
                    loadPlayer(temp)
                } catch {
                    guard selectionGeneration == generation else { return }
                    playerStatus = "无法解码：\(error.localizedDescription)"
                }
                if selectionGeneration == generation { decoding = false }
            }
        } else {
            loadPlayer(track.url)
        }
    }

    private func loadPlayer(_ url: URL) {
        do {
            player = try AVAudioPlayer(contentsOf: url)
            player?.isMeteringEnabled = true
            player?.delegate = self
            duration = player?.duration ?? 0
            elapsed = 0
            isPlaying = false
            playerStatus = "已载入 · 立体声监听"
            player?.prepareToPlay()
        } catch {
            player = nil
            duration = 0
            isPlaying = false
            playerStatus = "此格式无法由系统播放器解码：\(error.localizedDescription)"
        }
    }

    func togglePlayback() {
        guard let player else { return }
        if isPlaying {
            player.pause()
            isPlaying = false
            playerStatus = "已暂停"
        } else if player.play() {
            isPlaying = true
            playerStatus = "正在播放 · 系统音频输出"
        } else {
            playerStatus = "无法启动系统音频输出"
        }
    }

    func seek(by offset: Double) { seek(to: elapsed + offset) }
    func seek(to value: Double) {
        elapsed = min(max(0, value), duration)
        player?.currentTime = elapsed
    }
    func setScrubbing(_ editing: Bool) {
        scrubbing = editing
        if !editing { seek(to: elapsed) }
    }

    func removeAll() {
        player?.stop()
        playbackService.cancel()
        selectionGeneration = UUID()
        decoding = false
        player = nil
        tracks.removeAll()
        outputLevels = [-60, -60]
        meterLevels = Array(repeating: -60, count: 16)
        currentFile = nil
        duration = 0
        elapsed = 0
        isPlaying = false
        playerStatus = "导入音频以开始监听"
    }

    func toggleSolo(_ index: Int) { if solo.contains(index) { solo.remove(index) } else { solo.insert(index) }; applyChannelMonitor() }
    func toggleMute(_ index: Int) { if muted.contains(index) { muted.remove(index) } else { muted.insert(index) }; applyChannelMonitor() }
    func clearPeaks() { peakLevels = Array(repeating: -60, count: 16); outputPeaks = [-60, -60] }
    func clearAlarms() { peakLevels = peakLevels.map { min($0, -1.1) }; outputPeaks = outputPeaks.map { min($0, -1.1) } }

    func timeString(_ value: Double) -> String {
        let total = value.isFinite ? max(0, Int(value)) : 0
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    private func updateMeters() {
        guard let player else { return }
        player.updateMeters()
        if !scrubbing { elapsed = player.currentTime }
        duration = player.duration
        let channels = min(2, max(1, Int(player.numberOfChannels)))
        for channel in 0..<channels {
            let db = Double(player.averagePower(forChannel: channel))
            outputLevels[channel] = db.isFinite ? max(-60, db) : -60
            outputPeaks[channel] = max(outputLevels[channel], outputPeaks[channel])
            if channel < meterLevels.count {
                meterLevels[channel] = outputLevels[channel]
                peakLevels[channel] = outputPeaks[channel]
            }
        }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        isPlaying = false
        elapsed = duration
        playerStatus = flag ? "播放完成" : "播放中断"
        outputLevels = [-60, -60]
        meterLevels = Array(repeating: -60, count: 16)
    }

    private func applyChannelMonitor() {
        // System playback exposes two-channel monitoring only.
        let left = !muted.contains(0) && (solo.isEmpty || solo.contains(0))
        let right = !muted.contains(1) && (solo.isEmpty || solo.contains(1))
        player?.volume = left || right ? 1 : 0
        player?.pan = left == right ? 0 : (left ? -1 : 1)
    }

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "选择输出文件夹"
        if panel.runModal() == .OK, let url = panel.url {
            if url.startAccessingSecurityScopedResource() { scopedURLs.append(url) }
            outputDirectory = url
        }
    }

    func render(page: WorkspacePage) {
        guard canRender else { return }
        if outputDirectory == nil { chooseOutputFolder() }
        guard let folder = outputDirectory else { return }
        let jobs = tracks
        let selectedEngine = engine
        let selectedLayout = layout
        let split = splitChannels
        let keepMultichannel = multichannel
        let isADM = page != .render
        guard isADM || split || keepMultichannel else { renderStatus = "请选择至少一种音频输出。"; return }
        isRendering = true
        completedRenders = 0
        renderGeneration = UUID()
        let generation = renderGeneration
        Task {
            for track in jobs {
                guard generation == renderGeneration else { break }
                renderStatuses[track.url] = "处理中"
                renderStatus = "正在处理 \(completedRenders + 1)/\(jobs.count)：\(track.url.lastPathComponent)"
                let work = FileManager.default.temporaryDirectory.appendingPathComponent("SpatialRender-\(UUID().uuidString)")
                do {
                    try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                    let suffix = isADM ? "ADM" : selectedLayout.rawValue
                    let name = track.url.deletingPathExtension().lastPathComponent + "_" + suffix
                    let staged = work.appendingPathComponent("render.wav")
                    let output = folder.appendingPathComponent(name + ".wav")
                    var deliverables: [(URL, URL)] = []
                    let executable: URL?
                    let arguments: [String]
                    if selectedEngine == .openJOC {
                        executable = AudioEngineService.executable("OpenJOC/openjoc")
                        arguments = isADM ? ["export-adm", track.url.path, "--output", staged.path, "--adm-policy", "strict"] : ["render-joc", track.url.path, "--layout", selectedLayout.rawValue, "--output", staged.path]
                    } else {
                        executable = AudioEngineService.executable("CavernRenderer/CavernRenderer")
                        arguments = ["-input", track.url.path, "-track", "0", "-target", selectedLayout.rawValue, "-format", isADM ? "ADM_BWF_Atmos" : "PCM_LE", "-output", staged.path]
                    }
                    guard let executable else { throw NSError(domain: "AudioEngine", code: 1, userInfo: [NSLocalizedDescriptionKey: "渲染引擎未安装，请通过项目 Run 脚本构建。"] ) }
                    if (isADM || keepMultichannel) && FileManager.default.fileExists(atPath: output.path) { throw NSError(domain: "AudioEngine", code: 2, userInfo: [NSLocalizedDescriptionKey: "输出已存在，请选择其他文件夹：\(output.lastPathComponent)"] ) }
                    try await renderService.run(executable: executable, arguments: arguments)
                    guard generation == renderGeneration else { throw CancellationError() }
                    if isADM, selectedEngine == .openJOC {
                        try await renderService.run(executable: executable, arguments: ["validate-adm", staged.path])
                    }
                    if !isADM && split {
                        guard let ffmpeg = AudioEngineService.executable("OpenJOC/ffmpeg") else { throw NSError(domain: "AudioEngine", code: 3, userInfo: [NSLocalizedDescriptionKey: "缺少单声道拆分工具"] ) }
                        for (index, channel) in selectedLayout.names.enumerated() {
                            let mono = folder.appendingPathComponent("\(name)_\(index + 1)_\(channel).wav")
                            guard !FileManager.default.fileExists(atPath: mono.path) else { throw NSError(domain: "AudioEngine", code: 2, userInfo: [NSLocalizedDescriptionKey: "单声道输出已存在：\(mono.lastPathComponent)"] ) }
                            let stagedMono = work.appendingPathComponent("mono-\(index).wav")
                            try await renderService.run(executable: ffmpeg, arguments: ["-v", "error", "-n", "-i", staged.path, "-af", "pan=mono|c0=c\(index)", "-c:a", "pcm_f32le", stagedMono.path])
                            deliverables.append((stagedMono, mono))
                            guard generation == renderGeneration else { throw CancellationError() }
                        }
                    }
                    if isADM || keepMultichannel { deliverables.append((staged, output)) }
                    var committed: [URL] = []
                    do {
                        for (source, destination) in deliverables {
                            try FileManager.default.moveItem(at: source, to: destination)
                            committed.append(destination)
                        }
                    } catch {
                        for url in committed { try? FileManager.default.removeItem(at: url) }
                        throw error
                    }
                    renderStatuses[track.url] = "已完成"
                    completedRenders += 1
                } catch is CancellationError {
                    renderStatuses[track.url] = "已取消"
                } catch {
                    renderStatuses[track.url] = "失败"
                    renderStatus = error.localizedDescription
                }
                try? FileManager.default.removeItem(at: work)
            }
            if generation == renderGeneration {
                isRendering = false
                if completedRenders == jobs.count { renderStatus = "已完成 \(completedRenders) 个任务" }
            }
        }
    }

    func cancelRender() {
        renderGeneration = UUID()
        renderService.cancel()
        renderStatus = "已取消后续任务"
        Task {
            while renderService.isRunning { try? await Task.sleep(for: .milliseconds(50)) }
            isRendering = false
        }
    }
}
