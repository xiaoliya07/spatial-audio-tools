import AVFoundation
import SwiftUI
import Combine

/// Bounded PCM queue shared by the decoder reader and audio callback.
private final class PlaybackPCM: @unchecked Sendable {
    let lock = NSLock()
    var samples: [Float] = []
    var offset = 0
    var channels = 2
    var names: [String] = []
    var muted: Set<Int> = []
    var solo: Set<Int> = []
    var peaks: [Float] = []
    var paused = false
    var stopped = false
    var ended = false
    var frames: Int64 = 0
    var volume: Float = 1
    var outputPeaks: [Float] = [0, 0]

    func push(_ values: [Float]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if stopped { return false }
        if samples.count - offset > channels * 48_000 { return false }
        if offset > 0 { samples.removeFirst(offset); offset = 0 }
        samples.append(contentsOf: values)
        return true
    }

    func render(_ count: Int, _ buffers: UnsafeMutableAudioBufferListPointer) {
        lock.lock(); defer { lock.unlock() }
        for buffer in buffers { if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) } }
        guard !paused, !stopped, buffers.count >= 2 else { return }
        let available = min(count, (samples.count - offset) / channels)
        guard available > 0 else { return }
        let left = buffers[0].mData!.assumingMemoryBound(to: Float.self)
        let right = buffers[1].mData!.assumingMemoryBound(to: Float.self)
        let gain = Float(1.0 / sqrt(Double(max(1, channels / 2))))
        for frame in 0..<available {
            for channel in 0..<channels {
                let value = samples[offset + frame * channels + channel]
                peaks[channel] = max(peaks[channel], abs(value))
                let enabled = !muted.contains(channel) && (solo.isEmpty || solo.contains(channel))
                guard enabled else { continue }
                let name = names[channel]
                if name == "LFE" { left[frame] += value * gain * 0.5; right[frame] += value * gain * 0.5 }
                else if name.hasPrefix("L") { left[frame] += value * gain }
                else if name.hasPrefix("R") { right[frame] += value * gain }
                else { left[frame] += value * gain * 0.707; right[frame] += value * gain * 0.707 }
            }
            left[frame] = max(-1, min(1, left[frame] * volume))
            right[frame] = max(-1, min(1, right[frame] * volume))
            outputPeaks[0] = max(outputPeaks[0], abs(left[frame]))
            outputPeaks[1] = max(outputPeaks[1], abs(right[frame]))
        }
        offset += available * channels
        frames += Int64(available)
    }
}

@MainActor
final class PlaybackModel: ObservableObject {
    var onFilesAdded: (([URL]) -> Void)?
    @Published var artwork: [URL: NSImage] = [:]
    @Published private(set) var metadata: [URL: PlaybackTrackMetadata] = [:]
    @Published private(set) var isImporting = false
    @Published var seeking = false
    @Published var outputLevels: [Float] = [0, 0]
    @Published var volume = 1.0 {
        didSet {
            let boundedVolume = volume.isFinite ? min(4, max(0, volume)) : 1
            if volume != boundedVolume {
                volume = boundedVolume
                return
            }
            pcm?.lock.withLock { pcm?.volume = Float(volume) }
        }
    }
    @Published var decoder: RenderEngine = .dolbyReferencePlayer
    @Published var files: [URL] = []
    @Published var duration = 0.0
    @Published var heldPeaks: [Float] = []
    @Published var alarms: Set<Int> = []
    @Published var file: URL?
    @Published var layout = RenderLayout.supported.first { $0.name == "9.1.6" }!
    @Published var playing = false
    @Published var paused = false
    @Published var status = "导入歌曲，选择声床布局后播放。"
    @Published var decodeProgress = 0.0
    @Published var isDecoding = false
    @Published var levels: [Float] = []
    @Published var muted: Set<Int> = []
    @Published var solo: Set<Int> = []
    @Published var elapsed = 0.0
    private var process: Process?
    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    private var pcm: PlaybackPCM?
    private var timer: Timer?
    private var generation = UUID()
    private var sampleRate = 48_000.0
    private var importsInFlight = 0
    private var metadataRequests: [URL: UUID] = [:]
    private var playlistGeneration = UUID()
    var names: [String] { layout.channelOrder.components(separatedBy: ", ") }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "添加"
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    func addFiles(_ urls: [URL]) {
        let importGeneration = playlistGeneration
        importsInFlight += 1
        isImporting = true
        Task {
            defer { importsInFlight -= 1; isImporting = importsInFlight > 0 }
            let candidates = await Task.detached {
                var found: [URL] = []
                let extensions: Set<String> = ["m4a", "mp4", "mov", "eac3", "ec3", "ac3", "wav", "flac", "aiff", "mp3"]
                for url in urls {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        if let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                            while let item = items.nextObject() as? URL { if extensions.contains(item.pathExtension.lowercased()) { found.append(item) } }
                        }
                    } else if FileManager.default.fileExists(atPath: url.path), extensions.contains(url.pathExtension.lowercased()) {
                        found.append(url)
                    }
                }
                return found.sorted { $0.path < $1.path }
            }.value
            guard playlistGeneration == importGeneration else { return }
            var known = Set(files.map(\.standardizedFileURL))
            let added = candidates.map(\.standardizedFileURL).filter { known.insert($0).inserted }
            files.append(contentsOf: added)
            onFilesAdded?(added)
            if !playing, let first = added.first { select(first) }
            let requests = added.map { url in
                let id = UUID()
                metadataRequests[url] = id
                return (url, id)
            }
            await withTaskGroup(of: (URL, UUID, PlaybackTrackMetadata).self) { group in
                var next = 0
                for _ in 0..<min(4, requests.count) {
                    let (url, id) = requests[next]; next += 1
                    group.addTask { (url, id, await PlaybackMetadataReader.read(url)) }
                }
                while let (url, id, info) = await group.next() {
                    if metadataRequests[url] == id, files.contains(url) {
                        metadata[url] = info
                        metadataRequests[url] = nil
                        if let data = info.artworkData { artwork[url] = NSImage(data: data) }
                        if file == url { duration = info.duration }
                    }
                    if next < requests.count {
                        let (url, id) = requests[next]; next += 1
                        group.addTask { (url, id, await PlaybackMetadataReader.read(url)) }
                    }
                }
            }
        }
    }

    func select(_ url: URL, autoplay: Bool = true, initiallyPaused: Bool = false) {
        stop(); file = url; elapsed = 0; duration = 0; muted = []; solo = []
        let selectionID = generation
        status = "已导入：\(url.lastPathComponent)"
        if let info = metadata[url] {
            duration = info.duration
            if autoplay { play(initiallyPaused: initiallyPaused) }
            return
        }
        Task {
            let seconds = await Task.detached {
                let probe = Process(), pipe = Pipe()
                probe.executableURL = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/ffprobe")
                probe.arguments = ["-v", "error", "-show_entries", "format=duration", "-of", "default=noprint_wrappers=1:nokey=1", url.path]
                probe.standardOutput = pipe; probe.standardError = FileHandle.nullDevice
                do {
                    try probe.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    probe.waitUntilExit()
                    return Double(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                } catch { return 0.0 }
            }.value
            guard file == url, generation == selectionID else { return }
            duration = seconds
            if autoplay { play(initiallyPaused: initiallyPaused) }
        }
    }

    func remove(_ url: URL) {
        let wasCurrent = file == url
        let wasPlaying = playing
        let wasPaused = paused
        let removedIndex = files.firstIndex(of: url) ?? 0
        if wasCurrent { stop() }
        files.removeAll { $0 == url }
        artwork[url] = nil
        metadata[url] = nil
        metadataRequests[url] = nil
        if wasCurrent {
            file = nil
            duration = 0
            elapsed = 0
            if !files.isEmpty {
                let next = files[min(removedIndex, files.count - 1)]
                select(next, autoplay: wasPlaying, initiallyPaused: wasPaused)
            } else {
                status = "导入歌曲，选择声床布局后播放。"
            }
        }
    }

    func clearPlaylist() {
        playlistGeneration = UUID()
        stop()
        files = []
        metadata = [:]
        artwork = [:]
        metadataRequests = [:]
        file = nil
        duration = 0
        elapsed = 0
        status = "导入歌曲，选择声床布局后播放。"
    }

    func title(for url: URL) -> String {
        metadata[url]?.title ?? url.deletingPathExtension().lastPathComponent
    }

    var canPlayNext: Bool {
        guard let file, let index = files.firstIndex(of: file) else { return false }
        return index + 1 < files.count
    }

    func previousTrack() {
        guard let file, let index = files.firstIndex(of: file) else { return }
        if elapsed > 3 || index == 0 {
            seek(to: 0)
        } else {
            select(files[index - 1], autoplay: playing, initiallyPaused: paused)
        }
    }

    func nextTrack() {
        guard let file, let index = files.firstIndex(of: file), index + 1 < files.count else { return }
        select(files[index + 1], autoplay: playing, initiallyPaused: paused)
    }

    func clearPeaks() { heldPeaks = Array(repeating: 0, count: layout.channels) }
    func clearAlarms() { alarms = [] }

    func setChannel(_ channel: Int, soloMode: Bool, enabled: Bool) {
        guard names.indices.contains(channel) else { return }
        if soloMode {
            if enabled { solo.insert(channel) } else { solo.remove(channel) }
        } else {
            if enabled { muted.insert(channel) } else { muted.remove(channel) }
        }
        pcm?.lock.withLock { pcm?.muted = muted; pcm?.solo = solo }
    }

    func toggle(_ channel: Int, soloMode: Bool) {
        setChannel(channel, soloMode: soloMode, enabled: !(soloMode ? solo : muted).contains(channel))
    }

    func seek(to seconds: Double) {
        guard file != nil, duration > 0 else { return }
        let target = min(max(0, seconds), max(0, duration - 0.05))
        if playing { play(from: target, initiallyPaused: paused) }
        else { elapsed = target }
    }

    func pause() {
        paused.toggle()
        pcm?.lock.lock(); pcm?.paused = paused; pcm?.lock.unlock()
        status = paused ? "已暂停" : "播放中 · \(decoder.title)"
    }

    func stop() {
        generation = UUID()
        pcm?.lock.lock(); pcm?.stopped = true; pcm?.lock.unlock()
        process?.terminate(); process = nil
        engine?.stop(); engine = nil; source = nil
        timer?.invalidate(); timer = nil; pcm = nil
        seeking = false; outputLevels = [0, 0]
        decodeProgress = 0
        isDecoding = false
        playing = false; paused = false; levels = Array(repeating: 0, count: layout.channels)
    }

    func play(from position: Double? = nil, initiallyPaused: Bool = false) {
        guard let file else { return }
        let start = position ?? (duration > 0 && elapsed >= duration - 0.05 ? 0 : elapsed)
        stop(); elapsed = start; clearPeaks(); clearAlarms()
        isDecoding = true
        decodeProgress = 0
        paused = initiallyPaused
        seeking = start > 0
        let id = generation
        let state = PlaybackPCM()
        state.channels = layout.channels; state.names = names
        state.peaks = Array(repeating: 0, count: layout.channels)
        state.muted = muted; state.solo = solo; state.volume = Float(volume)
        state.paused = initiallyPaused
        pcm = state
        let task = Process(), output = Pipe(), errors = Pipe()
        let isDolby = decoder == .dolbyReferencePlayer
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("Playback-\(UUID().uuidString)")
        if isDolby {
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let input = work.appendingPathComponent("input.\(file.pathExtension)")
                do { try FileManager.default.linkItem(at: file, to: input) }
                catch { try FileManager.default.copyItem(at: file, to: input) }
                task.executableURL = Bundle.main.resourceURL?.appendingPathComponent("eac3dec_helper")
                task.arguments = ["--stream-pcm", "--dolby-root", Bundle.main.resourceURL!.appendingPathComponent("DRPCore").path,
                                  "--format", "S32LE", input.path, "-", layout.name]
                var environment = ProcessInfo.processInfo.environment
                environment["TMPDIR"] = work.path
                task.environment = environment
            } catch { status = error.localizedDescription; try? FileManager.default.removeItem(at: work); return }
        } else {
            task.executableURL = Bundle.main.resourceURL?.appendingPathComponent("CavernRenderer/CavernRenderer")
            task.arguments = ["-input", file.path, "-output", "-", "-target", layout.name, "-format", "PCM_LE", "-stream", "true"]
        }
        task.standardOutput = output; task.standardError = errors
        let diagnostics = EngineLogStream()
        errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            let lines = diagnostics.consume(data)
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                if !lines.isEmpty { self.status = lines.joined(separator: "\n") }
            }
        }
        do { try task.run() } catch { status = error.localizedDescription; stop(); try? FileManager.default.removeItem(at: work); return }
        process = task; playing = true
        status = start > 0 ? "正在定位到 \(Int(start)) 秒…" : "正在解码…"
        let sourceDuration = duration
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            defer { try? FileManager.default.removeItem(at: work) }
            let reader = output.fileHandleForReading
            var decodedFrames: Int64 = 0
            var audioStarted = false
            var decodedRate = 0.0
            var validHeader = false
            var header = Data()
            while header.count < 8 {
                let data = reader.readData(ofLength: 8 - header.count)
                if data.isEmpty { break }; header.append(data)
            }
            if header.count == 8 {
                let rate = header.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(as: Int32.self)) }
                let channels = header.withUnsafeBytes { Int32(littleEndian: $0.loadUnaligned(fromByteOffset: 4, as: Int32.self)) }
                if (8_000...192_000).contains(rate), Int(channels) == state.channels {
                    validHeader = true
                    decodedRate = Double(rate)
                    var pending = Data()
                    while true {
                        state.lock.lock(); let stopped = state.stopped; state.lock.unlock()
                        if stopped { break }
                        let data = reader.readData(ofLength: 4096 * state.channels * 4)
                        if data.isEmpty { break }
                        pending.append(data)
                        let size = pending.count / (state.channels * 4) * (state.channels * 4)
                        var values: [Float] = pending.prefix(size).withUnsafeBytes { raw in
                            stride(from: 0, to: size, by: 4).map { isDolby ? Float(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: $0, as: Int32.self))) / 2_147_483_648 : raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
                        }
                        pending.removeFirst(size)
                        let targetFrame = Int64(start * Double(rate))
                        let blockFrames = Int64(values.count / state.channels)
                        let skipped = min(blockFrames, max(0, targetFrame - decodedFrames))
                        decodedFrames += blockFrames
                        let progress = sourceDuration > 0 ? min(0.999, Double(decodedFrames) / Double(rate) / sourceDuration) : 0
                        if decodedFrames % Int64(rate / 4) < blockFrames {
                            Task { @MainActor in
                                guard let self, self.generation == id else { return }
                                self.decodeProgress = progress
                            }
                        }
                        if skipped > 0 { values.removeFirst(Int(skipped) * state.channels) }
                        if values.isEmpty { continue }
                        if !audioStarted {
                            audioStarted = true
                            Task { @MainActor in self?.startAudio(state, rate: Double(rate), id: id, start: start) }
                        }
                        while !state.push(values) {
                            state.lock.lock(); let stopped = state.stopped; state.lock.unlock()
                            if stopped { break }
                            Thread.sleep(forTimeInterval: 0.01)
                        }
                    }
                }
            }
            if !validHeader, task.isRunning { task.terminate() }
            task.waitUntilExit()
            let actualSeconds = decodedRate > 0 ? Double(decodedFrames) / decodedRate : 0
            let receivedHeader = validHeader
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                self.isDecoding = false
                self.decodeProgress = receivedHeader ? 1 : self.decodeProgress
                if task.terminationStatus != 0 || !receivedHeader || actualSeconds == 0 {
                    self.stop(); self.status = "解码失败（退出码 \(task.terminationStatus)，PCM \(String(format: "%.3f", actualSeconds)) 秒）。\(self.status)"
                } else if self.duration > 0, actualSeconds + 0.25 < self.duration {
                    self.stop()
                    self.status = String(format: "解码不完整：源文件 %.3f 秒，PCM 仅 %.3f 秒。已停止，未将截断音频标记为播放完成。", self.duration, actualSeconds)
                } else {
                    state.lock.withLock { state.ended = true }
                }
            }
        }
    }

    private func startAudio(_ state: PlaybackPCM, rate: Double, id: UUID, start: Double) {
        guard generation == id else { return }
        let audio = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let node = Self.makeSourceNode(state: state, format: format)
        audio.attach(node); audio.connect(node, to: audio.mainMixerNode, format: format)
        do { try audio.start() } catch { stop(); status = error.localizedDescription; return }
        engine = audio; source = node; sampleRate = rate
        seeking = false
        // 解码阶段在首个可播放 PCM 到达后结束；后续状态属于播放/缓冲。
        isDecoding = false
        status = paused ? "已暂停" : "播放中 · \(decoder.title)"
        let meterTimer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == id else { return }
                let (peaks, outputs, frames, finished) = state.lock.withLock {
                    let result = (state.peaks, state.outputPeaks, state.frames, state.ended && state.offset == state.samples.count)
                    state.peaks = state.peaks.map { $0 * 0.7 }
                    state.outputPeaks = state.outputPeaks.map { $0 * 0.7 }
                    return result
                }
                self.levels = peaks
                self.outputLevels = outputs
                for (index, peak) in peaks.enumerated() {
                    if self.heldPeaks.indices.contains(index) {
                        self.heldPeaks[index] = peak > 0.001
                            ? max(self.heldPeaks[index] * 0.985, peak)
                            : self.heldPeaks[index] * 0.55
                        if self.heldPeaks[index] < 0.001 { self.heldPeaks[index] = 0 }
                    }
                    if peak >= 1 { self.alarms.insert(index) }
                }
                self.elapsed = start + Double(frames) / rate
                if self.duration > 0 { self.elapsed = min(self.elapsed, self.duration) }
                if finished {
                    self.stop()
                    self.decodeProgress = 1
                    self.isDecoding = false
                    self.status = "播放结束"
                }
            }
        }
        timer = meterTimer
        RunLoop.main.add(meterTimer, forMode: .common)
    }

    // Core Audio invokes this block on its render thread. Construct it outside
    // MainActor so Swift 6 does not insert a main-executor assertion there.
    private nonisolated static func makeSourceNode(state: PlaybackPCM, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, count, list in
            state.render(Int(count), UnsafeMutableAudioBufferListPointer(list))
            return noErr
        }
    }
}
