import AVFoundation
import SwiftUI
import Combine
import UniformTypeIdentifiers

/// Visual state is sampled at one display frame. Decode progress and file IO
/// remain independently throttled so the 60 Hz presentation loop stays light.
enum SpatialAudioRefresh {
    static let framesPerSecond: Double = 60
    static let interval: TimeInterval = 1.0 / framesPerSecond
}

/// Transport ticks are independent of file/engine controls. Observing the player
/// must not invalidate the monitor, playlist and meter configuration at 60 Hz.
@MainActor
final class PlaybackClockState: ObservableObject {
    @Published var elapsed = 0.0 {
        didSet { sampleTimestamp = ProcessInfo.processInfo.systemUptime }
    }
    private var sampleTimestamp = ProcessInfo.processInfo.systemUptime

    /// Fill the gaps between transport samples on 60/120 Hz displays. Stop
    /// extrapolating after two ticks so buffering never runs lyrics ahead.
    func lyricPresentationTime(isPlaying: Bool, at timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Double {
        elapsed + (isPlaying ? min(SpatialAudioRefresh.interval * 2, max(0, timestamp - sampleTimestamp)) : 0)
    }
}

/// Fast meter samples invalidate their consumers, not the entire player UI.
@MainActor
final class PlaybackMeterState: ObservableObject {
    @Published var levels: [Float] = []
    @Published var heldPeaks: [Float] = []
    @Published var alarms: Set<Int> = []
    @Published var outputLevels: [Float] = [0, 0]
    @Published var outputHeldPeaks: [Float] = [0, 0]
    @Published var outputAlarms: Set<Int> = []
}

@MainActor
final class PlaybackModel: ObservableObject {
    let meters = PlaybackMeterState()
    let clock = PlaybackClockState()
    @Published var artwork: [URL: NSImage] = [:]
    @Published private(set) var metadata: [URL: PlaybackTrackMetadata] = [:]
    @Published private(set) var isImporting = false
    @Published var seeking = false
    var outputLevels: [Float] {
        get { meters.outputLevels }
        set { meters.outputLevels = newValue }
    }
    @Published var volume = PlaybackSliderValues.defaultVolume {
        didSet {
            let boundedVolume = volume.isFinite ? min(PlaybackSliderValues.maximumVolume, max(0, volume)) : PlaybackSliderValues.defaultVolume
            if volume != boundedVolume {
                volume = boundedVolume
                return
            }
            pcm?.lock.withLock { pcm?.volume = Float(volume) }
            objectPCM?.lock.withLock { objectPCM?.volume = Float(volume) }
            if volume > 0 { lastAudibleVolume = volume }
        }
    }
    private var lastAudibleVolume = PlaybackSliderValues.defaultVolume

    func toggleMute() {
        volume = volume > 0 ? 0 : lastAudibleVolume
    }
    @Published var decoder: RenderEngine = .dolbyReferencePlayer {
        didSet { if !isSpeakerOnly && decoder != oldValue { reconfigureSpeakerPlayback(resetChannels: false) } }
    }
    @Published var files: [URL] = []
    // Only successful imports trigger navigation; track changes do not.
    let filesImported = PassthroughSubject<Void, Never>()
    @Published var duration = 0.0
    var heldPeaks: [Float] {
        get { meters.heldPeaks }
        set { meters.heldPeaks = newValue }
    }
    var alarms: Set<Int> {
        get { meters.alarms }
        set { meters.alarms = newValue }
    }
    @Published var file: URL?
    @Published private(set) var isADMBWF = false
    @Published private(set) var isMPEGH = false
    @Published private(set) var isAudioVivid = false
    @Published private(set) var channelAudioInfo: ChannelAudioInfo?
    var isChannelAudio: Bool { channelAudioInfo != nil }
    let outputLog = DecoderOutputLog()
    @Published private var vividInputInfo: AudioVividDecoder.Info?
    private var isCorrectingVividLayout = false
    var availableSpeakerLayouts: [RenderLayout] {
        if let channelAudioInfo { return [channelAudioInfo.layout] }
        guard isAudioVivid else { return RenderLayout.supported }
        if let info = vividInputInfo, (info.objectCount ?? 0) > 0 { return [info.rawSourceLayout] }
        return RASpeakerLayout.vividLayouts(for: vividInputInfo.map { [$0] } ?? []).map(\.vividPlaybackLayout)
    }
    var audioVividHasObjects: Bool { isAudioVivid && (vividInputInfo?.objectCount ?? 0) > 0 }
    var isSpeakerOnly: Bool { isMPEGH || isAudioVivid || isChannelAudio }
    private var playbackFormatTitle: String { inputFormat ?? (isChannelAudio ? "普通音频" : decoder.title) }
    @Published private(set) var isClassifyingInput = false
    private var classificationID = UUID()
    private var pendingClassifiedPlayback: (position: Double?, paused: Bool)?
    @Published var mpegHLayout = RASpeakerLayout.standard22Point2 {
        didSet { if isMPEGH && mpegHLayout != oldValue { reconfigureSpeakerPlayback(resetChannels: true) } }
    }
    var inputFormat: String? {
        guard let file else { return nil }
        return isADMBWF ? "ADM BWF" : (isAudioVivid ? "AV3A" : (isMPEGH ? "MPEG-H 3D" : metadata[file]?.audioFormat))
    }
    @Published private(set) var admBedChannels: [ADMObjectPosition] = []
    @Published private(set) var admHasSolo = false
    // Audio Vivid follows each source header without replacing the Atmos choice.
    private var atmosLayout = RenderLayout.supported.first { $0.name == "9.1.6" }!
    @Published var layout = RenderLayout.supported.first { $0.name == "9.1.6" }! {
        didSet {
            guard !isCorrectingVividLayout else { return }
            if isAudioVivid, !availableSpeakerLayouts.contains(layout) {
                isCorrectingVividLayout = true
                layout = availableSpeakerLayouts.contains(oldValue) ? oldValue : availableSpeakerLayouts.max { $0.channels < $1.channels }!
                isCorrectingVividLayout = false
            }
            if !isSpeakerOnly && !isADMBWF && RenderLayout.supported.contains(layout) {
                atmosLayout = layout
            }
            if !isMPEGH && !isChannelAudio && layout != oldValue { reconfigureSpeakerPlayback(resetChannels: true) }
        }
    }
    @Published var playing = false {
        didSet { updateObjectAnimationState() }
    }
    @Published var paused = false {
        didSet { updateObjectAnimationState() }
    }
    @Published var status = "导入歌曲，选择声床布局后播放。"
    @Published var decodeProgress = 0.0
    @Published var isDecoding = false {
        didSet { updateObjectAnimationState() }
    }
    @Published var objectRenderer: ADMVisualizationEngine = .dolby {
        didSet {
            guard objectRenderer != oldValue else { return }
            let resume = playing, position = elapsed, wasPaused = paused
            cancelObjectSessions()
            if resume { play(from: position, initiallyPaused: wasPaused) }
        }
    }
    @Published var dolbyResearchCompatibility = true {
        didSet {
            guard dolbyResearchCompatibility != oldValue, objectRenderer == .dolby else { return }
            let retry = dolbyResearchCompatibility && objectMonitor.requiresDolbyCompatibility && file != nil && !isADMBWF
            let resume = playing || retry, position = elapsed, wasPaused = retry ? compatibilityRetryPaused : paused
            cancelObjectSessions()
            if resume { play(from: position, initiallyPaused: wasPaused) }
        }
    }
    @Published var audioOutput: PlaybackAudioOutput = .speakerLayout {
        didSet {
            let canFollowADM = !isMPEGH && !isChannelAudio
            pcm?.lock.withLock { pcm?.followsADM = canFollowADM && (isADMBWF || audioVividHasObjects || audioOutput == .admBWF) }
        }
    }
    // Publish 3D frames only to the monitor, not the whole playlist and meters.
    let objectMonitor = ADMMonitorState()
    private(set) var objectPositions: [ADMObjectPosition] {
        get { objectMonitor.positions }
        set { objectMonitor.positions = newValue }
    }
    private(set) var objectStatus: String {
        get { objectMonitor.status }
        set { objectMonitor.status = newValue }
    }
    private var objectSessions: [ADMVisualizationSession] = []
    private var objectSession: ADMVisualizationSession?
    private var lastPlaybackMaintenance = -Double.infinity
    private var objectPlaybackStart = 0.0
    private var compatibilityRetryPaused = false
    var levels: [Float] {
        get { meters.levels }
        set { meters.levels = newValue }
    }
    @Published var muted: Set<Int> = []
    @Published var solo: Set<Int> = []
    var elapsed: Double {
        get { clock.elapsed }
        set { if clock.elapsed != newValue { clock.elapsed = newValue } }
    }
    private(set) var startupTimings: [String: TimeInterval] = [:]
    private var decodedSessions: [PlaybackDecodeSession] = []
    @Published private(set) var outputMuted: Set<Int> = []
    @Published private(set) var outputSolo: Set<Int> = []
    private(set) var outputHeldPeaks: [Float] {
        get { meters.outputHeldPeaks }
        set { meters.outputHeldPeaks = newValue }
    }
    private(set) var outputAlarms: Set<Int> {
        get { meters.outputAlarms }
        set { meters.outputAlarms = newValue }
    }
    private var engine: AVAudioEngine?
    private var source: AVAudioSourceNode?
    private var pcm: PlaybackPCM?
    private var objectPCM: PlaybackPCM?
    private var timer: Timer?
    private var preparationTimer: Timer?
    private var generation = UUID()
    private var sampleRate = 48_000.0
    private let resources: URL?
    private var importsInFlight = 0
    private var metadataRequests: [URL: UUID] = [:]
    private var playlistGeneration = UUID()
    var names: [String] { channelAudioInfo?.names ?? (isMPEGH ? mpegHLayout.playbackNames : layout.exportChannelNames) }
    var meterNames: [String] {
        if isADMBWF { return admBedChannels.map(\.name) }
        if isMPEGH { return mpegHLayout.channelLabels }
        if isAudioVivid, let info = vividInputInfo {
            return Array(info.sourceChannelNames.prefix(max(0, info.channels - (info.objectCount ?? 0))))
        }
        return names
    }
    var meterLayout: RenderLayout {
        if let channelAudioInfo { return channelAudioInfo.layout }
        if isMPEGH { return mpegHLayout.playbackLayout }
        if isAudioVivid, let info = vividInputInfo { return info.bedLayout }
        guard isADMBWF else { return layout }
        let lfe = admBedChannels.filter { $0.id == ADMObjectPosition.lfeID }.count
        let height = admBedChannels.filter { $0.id != ADMObjectPosition.lfeID && $0.z > 0.01 }.count
        let ground = admBedChannels.count - lfe - height
        let name = admBedChannels.isEmpty ? "读取中" : "\(ground).\(lfe)" + (height > 0 ? ".\(height)" : "")
        return RenderLayout(name: name, channels: admBedChannels.count,
                            channelOrder: meterNames.joined(separator: ", "), hasStandardWaveMask: false)
    }

    // Each page owns its meter layout. The active decoder's channel list must
    // never replace the other page's layout or feed signal into its meters.
    func meterNames(for360RA: Bool) -> [String] {
        if for360RA { return mpegHLayout.channelLabels }
        if isADMBWF { return admBedChannels.map(\.name) }
        if let channelAudioInfo { return channelAudioInfo.names }
        if isAudioVivid { return meterNames }
        return layout.exportChannelNames
    }

    func meterLayout(for360RA: Bool) -> RenderLayout {
        for360RA ? mpegHLayout.playbackLayout : meterLayout
    }

    func meterSourceMatches(for360RA: Bool) -> Bool {
        file != nil && !isClassifyingInput && isMPEGH == for360RA
    }

    func clearMeterPeaks(for360RA: Bool) {
        guard meterSourceMatches(for360RA: for360RA) else { return }
        clearPeaks()
    }

    init(resources: URL? = Bundle.main.resourceURL) {
        self.resources = resources
        objectMonitor.onControlsChanged = { [weak self] in
            guard let self else { return }
            if self.audioOutput != .admBWF { self.audioOutput = .admBWF }
            self.syncADMBedControls()
            self.refreshObjects(at: self.elapsed)
        }
    }

    private func updateObjectAnimationState() {
        objectMonitor.isPlaying = playing && !paused && !isDecoding
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie] + ["bwf", "bw64", "rf64", "mhas", "mpegh", "mhm", "av3a", "avs3a", "ts", "m2ts", "mts"].compactMap {
            UTType(filenameExtension: $0, conformingTo: .audio)
        }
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
                let extensions: Set<String> = ["m4a", "mp4", "mov", "eac3", "ec3", "ac3", "wav", "wave", "bwf", "bw64", "rf64", "flac", "aif", "aiff", "aifc", "mp3", "aac", "ogg", "oga", "opus", "caf", "wma", "ape", "wv", "av3a", "avs3a", "ts", "m2ts", "mts", "mhas", "mpegh", "mhm"]
                for url in urls {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        if let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                            while let item = items.nextObject() as? URL {
                                guard !PlaybackMetadataReader.isAnimatedArtwork(item) else { continue }
                                if extensions.contains(item.pathExtension.lowercased()) || PlaybackMetadataReader.hasMHASSync(item) || AudioVividDecoder.isCandidate(item) { found.append(item) }
                            }
                        }
                    } else if !PlaybackMetadataReader.isAnimatedArtwork(url), FileManager.default.fileExists(atPath: url.path),
                              extensions.contains(url.pathExtension.lowercased()) || PlaybackMetadataReader.hasMHASSync(url) || AudioVividDecoder.isCandidate(url) {
                        found.append(url)
                    }
                }
                return found.sorted { $0.path < $1.path }
            }.value
            guard playlistGeneration == importGeneration else { return }
            var known = Set(files.map(\.standardizedFileURL))
            let added = candidates.map(\.standardizedFileURL).filter { known.insert($0).inserted }
            files.append(contentsOf: added)
            let requests = added.map { url in
                let id = UUID()
                metadataRequests[url] = id
                return (url, id)
            }
            if !playing, let first = added.first { select(first) }
            if !added.isEmpty { filesImported.send() }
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

    func movePlaylistFile(_ sourceURL: URL, to targetURL: URL, afterTarget: Bool = false) {
        let source = sourceURL.standardizedFileURL
        let target = targetURL.standardizedFileURL
        guard source != target,
              let sourceIndex = files.firstIndex(where: { $0.standardizedFileURL == source }),
              let targetIndex = files.firstIndex(where: { $0.standardizedFileURL == target }) else { return }
        let insertionIndex = targetIndex + (afterTarget ? 1 : 0) - (sourceIndex < targetIndex ? 1 : 0)
        guard insertionIndex != sourceIndex else { return }
        let item = files.remove(at: sourceIndex)
        files.insert(item, at: insertionIndex)
    }

    func select(_ url: URL, autoplay: Bool = true, initiallyPaused: Bool = false) {
        stop(); file = url; elapsed = 0; duration = 0; muted = []; solo = []; outputMuted = []; outputSolo = []
        isADMBWF = ADMBWFInput.containsADM(url)
        isAudioVivid = !isADMBWF && (metadata[url]?.audioFormat == "Audio Vivid" || AudioVividDecoder.isCandidate(url))
        isMPEGH = !isADMBWF && !isAudioVivid && (metadata[url]?.audioFormat == "MPEG-H 3D" || PlaybackMetadataReader.hasMHASSync(url))
        channelAudioInfo = !isADMBWF && !isMPEGH && !isAudioVivid ? metadata[url]?.channelAudioInfo : nil
        vividInputInfo = isAudioVivid ? metadata[url]?.audioVividInfo : nil
        if isAudioVivid {
            layout = availableSpeakerLayouts.max { $0.channels < $1.channels }!
        } else {
            layout = atmosLayout
        }
        admBedChannels = []
        admHasSolo = false
        levels = Array(repeating: 0, count: meterNames.count)
        clearPeaks()
        status = "已导入：\(url.lastPathComponent)"
        if let info = metadata[url] {
            duration = info.duration
        } else if metadataRequests[url] == nil {
            let requestID = UUID()
            metadataRequests[url] = requestID
            Task {
                let info = await PlaybackMetadataReader.read(url)
                guard metadataRequests[url] == requestID, files.contains(url) || file == url else { return }
                metadataRequests[url] = nil
                metadata[url] = info
                if let data = info.artworkData { artwork[url] = NSImage(data: data) }
                if file == url { duration = info.duration }
            }
        }
        // Resolve the format and Audio Vivid source speakers before decoding.
        // The first-frame check runs independently from artwork/tag loading.
        classificationID = UUID()
        let request = classificationID
        let vividNeedsProbe = isAudioVivid && vividInputInfo == nil
        let needsProbe = vividNeedsProbe || (!isADMBWF && !isSpeakerOnly && metadata[url] == nil)
        isClassifyingInput = needsProbe
        if needsProbe {
            pendingClassifiedPlayback = autoplay ? (nil, initiallyPaused) : nil
            Task {
                let vivid = vividNeedsProbe ? await Task.detached(priority: .userInitiated) { AudioVividDecoder.inspect(url) }.value : nil
                let input = vividNeedsProbe ? nil : await Task.detached(priority: .userInitiated) { PlaybackMetadataReader.audioInput(url) }.value
                guard classificationID == request, file == url else { return }
                if vividNeedsProbe {
                    vividInputInfo = vivid
                    layout = availableSpeakerLayouts.max { $0.channels < $1.channels }!
                } else {
                    isAudioVivid = input?.format == "Audio Vivid"
                    isMPEGH = input?.format == "MPEG-H 3D"
                    channelAudioInfo = !isMPEGH && !isAudioVivid ? input?.channels : nil
                    if isAudioVivid {
                        vividInputInfo = await Task.detached(priority: .userInitiated) { AudioVividDecoder.inspect(url) }.value
                        guard classificationID == request, file == url else { return }
                        layout = availableSpeakerLayouts.max { $0.channels < $1.channels }!
                    }
                }
                isClassifyingInput = false
                levels = Array(repeating: 0, count: meterNames.count)
                clearPeaks()
                let pending = pendingClassifiedPlayback
                pendingClassifiedPlayback = nil
                if let pending { play(from: pending.position, initiallyPaused: pending.paused) }
            }
        } else if autoplay { play(initiallyPaused: initiallyPaused) }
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
        for session in decodedSessions where session.file == url { session.cancel() }
        decodedSessions.removeAll { $0.file == url }
        objectSessions.filter { $0.file == url }.forEach { $0.cancel() }
        objectSessions.removeAll { $0.file == url }
        if wasCurrent {
            file = nil
            isADMBWF = false
            isMPEGH = false
            isAudioVivid = false
            channelAudioInfo = nil
            classificationID = UUID(); isClassifyingInput = false
            admBedChannels = []
            admHasSolo = false
            levels = Array(repeating: 0, count: meterNames.count)
            clearPeaks()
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
        cancelDecodedSessions()
        cancelObjectSessions()
        files = []
        metadata = [:]
        artwork = [:]
        metadataRequests = [:]
        file = nil
        isADMBWF = false
        isMPEGH = false
        isAudioVivid = false
        channelAudioInfo = nil
        classificationID = UUID(); isClassifyingInput = false
        admBedChannels = []
        admHasSolo = false
        levels = Array(repeating: 0, count: meterNames.count)
        clearPeaks()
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

    func clearPeaks() {
        heldPeaks = Array(repeating: 0, count: meterNames.count)
        outputHeldPeaks = [0, 0]
    }
    func clearAlarms() {
        alarms = []; outputAlarms = []
        pcm?.lock.withLock { pcm?.outputAlarms = [] }
        objectPCM?.lock.withLock { objectPCM?.outputAlarms = [] }
    }

    func refreshMeters(from state: PlaybackPCM) -> (frames: Int64, finished: Bool) {
        var (peaks, speakerOutputs, speakerAlarms, frames, finished) = state.lock.withLock {
            let result = (state.peaks, state.outputPeaks, state.outputAlarms, state.frames, state.ended && state.drained)
            state.peaks = state.peaks.map { $0 * 0.7 }
            state.outputPeaks = state.outputPeaks.map { $0 * 0.7 }
            return result
        }
        var outputs = speakerOutputs, deviceAlarms = speakerAlarms
        if isAudioVivid { peaks = Array(peaks.prefix(meterNames.count)) }
        if let objectPCM {
            objectPCM.lock.withLock {
                if isADMBWF || audioOutput == .admBWF { outputs = objectPCM.outputPeaks; deviceAlarms = objectPCM.outputAlarms }
                if isADMBWF {
                    peaks = admBedChannels.map { channel in
                        let index = channel.id == ADMObjectPosition.lfeID ? objectPCM.channels - 1 : channel.ordinal - 1
                        return objectPCM.peaks.indices.contains(index) ? objectPCM.peaks[index] : 0
                    }
                }
                objectPCM.outputPeaks = objectPCM.outputPeaks.map { $0 * 0.7 }
                objectPCM.peaks = objectPCM.peaks.map { $0 * 0.7 }
            }
        }
        if levels != peaks { levels = peaks }
        if outputLevels != outputs { outputLevels = outputs }
        if outputAlarms != deviceAlarms { outputAlarms = deviceAlarms }
        var nextPeaks = heldPeaks, nextAlarms = alarms, nextOutputPeaks = outputHeldPeaks
        for (index, peak) in peaks.enumerated() where nextPeaks.indices.contains(index) {
            nextPeaks[index] = decayedPeak(nextPeaks[index], signal: peak)
            if peak >= 1 { nextAlarms.insert(index) }
        }
        for (index, peak) in outputs.enumerated() {
            nextOutputPeaks[index] = decayedPeak(nextOutputPeaks[index], signal: peak)
        }
        if !playing || file == nil ||
            (peaks.allSatisfy { $0 < 0.001 } && outputs.allSatisfy { $0 < 0.001 }) {
            nextPeaks = Array(repeating: 0, count: meterNames.count)
            nextOutputPeaks = [0, 0]
        }
        if heldPeaks != nextPeaks { heldPeaks = nextPeaks }
        if outputHeldPeaks != nextOutputPeaks { outputHeldPeaks = nextOutputPeaks }
        if alarms != nextAlarms { alarms = nextAlarms }
        return (frames, finished)
    }

    private func decayedPeak(_ held: Float, signal: Float) -> Float {
        guard signal.isFinite, held.isFinite else { return 0 }
        let next = signal > 0.001 ? max(held * 0.985, signal) : held * 0.55
        return next < 0.001 ? 0 : next
    }

    func toggleOutput(_ channel: Int, soloMode: Bool) {
        guard (0..<2).contains(channel) else { return }
        let selected = soloMode ? outputSolo : outputMuted
        setOutput(channel, soloMode: soloMode, enabled: !selected.contains(channel))
    }

    func setOutput(_ channel: Int, soloMode: Bool, enabled: Bool) {
        guard (0..<2).contains(channel) else { return }
        if !isADMBWF, audioOutput != .speakerLayout { audioOutput = .speakerLayout }
        if soloMode {
            if enabled { outputSolo.insert(channel); outputMuted.remove(channel) }
            else { outputSolo.remove(channel) }
            if outputSolo.count == 2 { outputSolo.removeAll() }
        } else {
            if enabled { outputMuted.insert(channel); outputSolo.remove(channel) }
            else { outputMuted.remove(channel) }
        }
        pcm?.lock.withLock { pcm?.outputMuted = outputMuted; pcm?.outputSolo = outputSolo }
        objectPCM?.lock.withLock { objectPCM?.outputMuted = outputMuted; objectPCM?.outputSolo = outputSolo }
    }

    func cancelDecodedSessions() {
        decodedSessions.forEach { $0.cancel() }
        decodedSessions = []
    }

    private func reconfigureSpeakerPlayback(resetChannels: Bool) {
        guard !isADMBWF else { return }
        let resume = playing, position = elapsed, wasPaused = paused
        cancelDecodedSessions()
        if resetChannels { muted = []; solo = [] }
        if resume {
            // Keep the source, queue, ADM session and sample position. Only the
            // speaker PCM cache needs a new decode for the new layout/engine.
            play(from: position, initiallyPaused: wasPaused)
        } else {
            levels = Array(repeating: 0, count: meterNames.count)
            clearPeaks(); clearAlarms()
        }
    }

    private func decodedSession(for url: URL, at seconds: Double = 0) -> PlaybackDecodeSession? {
        let isRA = (url == file && isMPEGH) || metadata[url]?.audioFormat == "MPEG-H 3D" || PlaybackMetadataReader.hasMHASSync(url)
        let isVivid = (url == file && isAudioVivid) || metadata[url]?.audioFormat == "Audio Vivid" || AudioVividDecoder.isCandidate(url)
        let channels = !isRA && !isVivid && !ADMBWFInput.containsADM(url) ? (url == file ? channelAudioInfo : metadata[url]?.channelAudioInfo) : nil
        let target: RenderLayout
        if isVivid {
            let info = url == file ? vividInputInfo : metadata[url]?.audioVividInfo
            let available: [RenderLayout] = info?.playbackLayouts ?? RenderLayout.supported
            target = available.contains(layout) ? layout : available.max { $0.channels < $1.channels }!
        } else { target = channels?.layout ?? (isRA ? mpegHLayout.playbackLayout : layout) }
        if let cached = decodedSessions.first(where: {
            guard $0.file == url, (isRA || isVivid || channels != nil || $0.decoder == decoder), $0.layout == target,
                  $0.channelAudioInfo == channels,
                  $0.mpegHLayout == (isRA ? mpegHLayout : nil), $0.isAudioVivid == isVivid, $0.snapshot.error == nil else { return false }
            let snapshot = $0.snapshot
            return isRA || isVivid || channels != nil || abs($0.startSeconds - seconds) < 0.1 || decoder != .dolbyReferencePlayer ||
                (snapshot.rate > 0 && Double(snapshot.origin) / snapshot.rate <= seconds && Double(snapshot.frames) / snapshot.rate > seconds + 0.1)
        }) {
            return cached
        }
        guard let resources else { return nil }
        // Keep only current + one prepared/recent song; evicted decoder processes
        // are cancelled and temporary PCM files are released with their sessions.
        if decodedSessions.count >= 2 {
            let index = decodedSessions.firstIndex { $0.file != file } ?? 0
            decodedSessions.remove(at: index).cancel()
        }
        let onLog: (@Sendable (String, OutputLogLevel) -> Void)?
        if isVivid || channels != nil {
            let log = outputLog
            let module = isVivid ? "Audio Vivid 播放" : "普通音频播放"
            onLog = { [weak log] message, level in
                Task { @MainActor in
                    log?.append(message, module: "\(module) · \(url.lastPathComponent)", level: level)
                }
            }
        } else { onLog = nil }
        let session = PlaybackDecodeSession(file: url, decoder: decoder, layout: target,
                                            duration: metadata[url]?.duration ?? (file == url ? duration : 0), resources: resources,
                                            startSeconds: !isRA && !isVivid && channels == nil && decoder == .dolbyReferencePlayer ? seconds : 0,
                                            mpegHLayout: isRA ? mpegHLayout : nil, isAudioVivid: isVivid,
                                            rawAudioVividSource: isVivid && ((url == file ? vividInputInfo : metadata[url]?.audioVividInfo)?.objectCount ?? 0) > 0,
                                            channelAudioInfo: channels, onLog: onLog)
        session.requestPlayback(until: seconds + 20)
        decodedSessions.append(session)
        return session
    }

    private func prepareNextTrack() {
        guard !paused, duration > 0, duration - elapsed <= 12,
              let file, let index = files.firstIndex(of: file), index + 1 < files.count else { return }
        let next = files[index + 1]
        if metadata[next]?.audioFormat == "Audio Vivid" || AudioVividDecoder.isCandidate(next) {
            if metadata[next]?.audioVividInfo != nil,
               !decodedSessions.contains(where: { $0.file == next && $0.isAudioVivid }) { _ = decodedSession(for: next) }
            return
        }
        if metadata[next]?.audioFormat == "MPEG-H 3D" || PlaybackMetadataReader.hasMHASSync(next) {
            if !decodedSessions.contains(where: { $0.file == next && $0.mpegHLayout == mpegHLayout }) { _ = decodedSession(for: next) }
            return
        }
        guard metadata[next] != nil else {
            // Resolve an unscanned next track before it becomes current, so
            // ordinary PCM never enters an object decoder during lookahead.
            if metadataRequests[next] == nil {
                let request = UUID()
                metadataRequests[next] = request
                Task {
                    let info = await PlaybackMetadataReader.read(next)
                    guard metadataRequests[next] == request, files.contains(next) else { return }
                    metadataRequests[next] = nil
                    metadata[next] = info
                    if let data = info.artworkData { artwork[next] = NSImage(data: data) }
                    if file == next { duration = info.duration }
                }
            }
            return
        }
        if metadata[next]?.channelAudioInfo != nil, !ADMBWFInput.containsADM(next) {
            if !decodedSessions.contains(where: { $0.file == next && $0.channelAudioInfo != nil }) { _ = decodedSession(for: next) }
            return
        }
        if !objectSessions.contains(where: { $0.file == next && $0.renderer == objectRenderer }) {
            _ = objectSession(for: next)
        }
        // A failed speculative decode is retried on explicit playback, never on
        // every meter tick. It must not disturb the current song.
        guard !decodedSessions.contains(where: { $0.file == next && $0.decoder == decoder && $0.layout == layout }) else { return }
        if !ADMBWFInput.containsADM(next) { _ = decodedSession(for: next) }
    }

    private func objectSession(for url: URL, at seconds: Double = 0) -> ADMVisualizationSession? {
        if let cached = objectSessions.first(where: {
            guard $0.file == url, $0.renderer == objectRenderer, $0.snapshot(at: seconds).error == nil else { return false }
            let audio = $0.audio.snapshot
            return abs($0.startSeconds - seconds) < 0.1 || objectRenderer != .dolby || isADMBWF ||
                (audio.rate > 0 && Double(audio.origin) / audio.rate <= seconds && Double(audio.frames) / audio.rate > seconds + 0.1)
        }) {
            // Keep one continuous reconstruction alive across seeks. Restarting
            // a longer prefix discards progress and repeats whole-file admission.
            return cached
        }
        objectSessions.filter { $0.file == url }.forEach { $0.cancel() }
        objectSessions.removeAll { $0.file == url }
        guard let resources else { return nil }
        if objectSessions.count >= 2 {
            let index = objectSessions.firstIndex { $0.file != file } ?? 0
            objectSessions.remove(at: index).cancel()
        }
        let session = ADMVisualizationSession(file: url, renderer: objectRenderer, resources: resources,
                                             priorityUntil: ADMVisualizationSession.priorityDuration,
                                             researchCompatibility: dolbyResearchCompatibility,
                                             startSeconds: objectRenderer == .dolby && !isADMBWF ? seconds : 0)
        session.requestPlayback(until: seconds + 20)
        objectSessions.append(session)
        return session
    }

    private func beginObjectVisualization(using session: ADMVisualizationSession) {
        if !objectMonitor.isPreparingSeek {
            objectPositions = []
            objectMonitor.beds = []
            objectMonitor.lfe = nil
        }
        objectStatus = "正在解析 ADM 对象…"
        objectSession = session
        objectMonitor.frameProvider = { [weak self] in
            guard let self, !self.isDecoding, let session = self.objectSession, let pcm = self.pcm else { return [] }
            let frames = pcm.lock.withLock { pcm.frames }
            return self.objectMonitor.applyingControls(session.snapshot(at: self.objectPlaybackStart + Double(frames) / self.sampleRate).positions)
        }
        if !objectMonitor.isPreparingSeek { refreshObjects(at: elapsed) }
    }

    private func beginVividObjectVisualization(using session: PlaybackDecodeSession) {
        guard let timeline = session.vividTimeline else { return }
        if !objectMonitor.isPreparingSeek {
            objectPositions = []
            objectMonitor.beds = []
            objectMonitor.lfe = nil
        }
        objectStatus = "正在解析 Audio Vivid 对象…"
        objectMonitor.frameProvider = { [weak self] in
            guard let self, let pcm = self.pcm else { return [] }
            let frames = pcm.lock.withLock { pcm.frames }
            let seconds = self.objectPlaybackStart + Double(frames) / self.sampleRate
            return self.objectMonitor.applyingControls(timeline.frame(at: seconds)?.visible ?? self.objectPositions)
        }
        refreshVividObjects(at: elapsed, session: session)
    }

    private func currentVividSession() -> PlaybackDecodeSession? {
        guard isAudioVivid, let file else { return nil }
        return decodedSessions.first { $0.file == file && $0.isAudioVivid && $0.snapshot.error == nil }
    }

    private func refreshVividObjects(at seconds: Double, session: PlaybackDecodeSession? = nil) {
        guard isAudioVivid, let session = session ?? currentVividSession(),
              let frame = session.vividTimeline?.frame(at: seconds) else { return }
        let visible = frame.visible
        objectMonitor.updateLevels(visible, beds: frame.beds)
        if objectMonitor.beds != frame.beds { objectMonitor.beds = frame.beds }
        if objectMonitor.lfe != nil { objectMonitor.lfe = nil }
        if objectPositions != visible { objectPositions = visible }
        let objects = frame.objects.count
        objectStatus = objects > 0
            ? "Audio Vivid · \(objects) 个对象 · AVS3 动态元数据"
            : "Audio Vivid · \(frame.beds.count) 个声床通道 · AVS3"
        var sourceMuted = objectMonitor.effectiveMuted(in: frame.mixPositions)
        var sourceSolo = objectMonitor.solo
        for (index, channel) in frame.mixPositions.enumerated() {
            if muted.contains(index) { sourceMuted.insert(channel.id) }
            if solo.contains(index) { sourceSolo.insert(channel.id) }
        }
        objectPCM?.lock.withLock {
            objectPCM?.setObjects(frame.mixPositions,
                                  muted: sourceMuted,
                                  solo: sourceSolo, rate: sampleRate,
                                  spatialPan: !audioVividHasObjects)
        }
    }

    func refreshObjects(at seconds: Double) {
        if isAudioVivid {
            refreshVividObjects(at: seconds)
            return
        }
        guard let objectSession else { return }
        let snapshot = objectSession.snapshot(at: seconds)
        let visible = snapshot.positions
        if isADMBWF {
            let objectIDs = Set(visible.map(\.id))
            var beds = snapshot.mixPositions.filter { !objectIDs.contains($0.id) }.map { channel in
                let sourceName = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let name = sourceName.isEmpty ? "Bed \(channel.ordinal)" : ADMObjectPosition.speakerAbbreviation(sourceName)
                return ADMObjectPosition(id: channel.id, name: name,
                                  x: channel.x, y: channel.y, z: channel.z, level: 0, ordinal: channel.ordinal)
            }
            if let lfe = snapshot.lfe {
                beds.insert(ADMObjectPosition(id: lfe.id, name: "LFE", x: 0, y: 0, z: 0, level: 0), at: min(3, beds.count))
            }
            beds = ADMObjectPosition.orderedBedChannels(beds)
            if admBedChannels != beds {
                admBedChannels = beds
                levels = Array(repeating: 0, count: beds.count)
                clearPeaks(); clearAlarms()
            }
        }
        let beds = snapshot.beds.map { channel in
            let sourceName = channel.name.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = sourceName.isEmpty ? "Bed \(channel.ordinal)" : ADMObjectPosition.speakerAbbreviation(sourceName)
            return ADMObjectPosition(id: channel.id, name: name,
                              x: channel.x, y: channel.y, z: channel.z, level: channel.level, ordinal: channel.ordinal)
        }
        objectMonitor.updateLevels(visible, beds: beds, lfe: snapshot.lfe)
        if objectMonitor.beds != beds { objectMonitor.beds = beds }
        if objectMonitor.lfe != snapshot.lfe { objectMonitor.lfe = snapshot.lfe }
        if objectPositions != visible { objectPositions = visible }
        syncADMBedControls()
        let message: String
        if let error = snapshot.error { message = error }
        else if seconds > snapshot.availableUntil + 0.00002 || snapshot.availableUntil == 0 {
            message = snapshot.finished ? "此播放位置没有可用的 ADM 对象数据" : "正在解析当前播放位置的 ADM 对象…"
        } else if snapshot.objectCount == 0 { message = "此引擎未解析到可显示的 ADM 对象" }
        else {
            let implementation = objectSession.renderer == .dolby
                ? " · 公开规范实验实现" + (dolbyResearchCompatibility ? " · 兼容模式" : "") : ""
            message = "\(snapshot.objectCount) 个对象 · ADM 可视化 · 声音由 PCM 输出\(implementation)" +
                (snapshot.trimNotice.map { " · \($0)" } ?? "")
        }
        if objectStatus != message { objectStatus = message }
        objectPCM?.lock.withLock { objectPCM?.setObjects(snapshot.mixPositions, muted: objectMonitor.effectiveMuted(in: snapshot.mixPositions), solo: objectMonitor.solo, rate: sampleRate) }
    }

    func cancelObjectSessions() {
        objectSessions.forEach { $0.cancel() }
        objectSessions = []; objectSession = nil; objectMonitor.clear()
        objectMonitor.frameProvider = nil
        objectStatus = "添加音频后显示 ADM 对象运动"
    }


    func setChannel(_ channel: Int, soloMode: Bool, enabled: Bool) {
        if isADMBWF {
            guard admBedChannels.indices.contains(channel) else { return }
            guard !objectMonitor.isAutomaticallyMuted(admBedChannels[channel].id) else { return }
            objectMonitor.setObject(admBedChannels[channel].id, soloMode: soloMode, enabled: enabled)
            let selected = soloMode ? objectMonitor.solo : objectMonitor.muted
            if admBedChannels.allSatisfy({ selected.contains($0.id) }) {
                for bed in admBedChannels {
                    objectMonitor.setObject(bed.id, soloMode: soloMode, enabled: false)
                }
            }
            return
        }
        guard names.indices.contains(channel) else { return }
        // Per-channel controls describe the rendered speaker bed. Selecting
        // either M or S therefore explicitly switches the audible source to it.
        if audioOutput != .speakerLayout { audioOutput = .speakerLayout }
        if soloMode {
            if enabled { solo.insert(channel); muted.remove(channel) } else { solo.remove(channel) }
            if solo.count == names.count { solo.removeAll() }
        } else {
            if enabled { muted.insert(channel); solo.remove(channel) } else { muted.remove(channel) }
            if muted.count == names.count { muted.removeAll() }
        }
        pcm?.lock.withLock { pcm?.setChannels(muted: muted, solo: solo) }
        if audioVividHasObjects {
            objectPCM?.lock.withLock { objectPCM?.setChannels(muted: muted, solo: solo) }
        }
    }

    func toggle(_ channel: Int, soloMode: Bool) {
        setChannel(channel, soloMode: soloMode, enabled: !(soloMode ? solo : muted).contains(channel))
    }

    private func syncADMBedControls() {
        guard isADMBWF else { return }
        if admHasSolo != !objectMonitor.solo.isEmpty { admHasSolo = !objectMonitor.solo.isEmpty }
        let nextMuted = Set(admBedChannels.indices.filter { objectMonitor.controlIsActive(admBedChannels[$0].id, soloMode: false) })
        let nextSolo = Set(admBedChannels.indices.filter { objectMonitor.controlIsActive(admBedChannels[$0].id, soloMode: true) })
        if muted != nextMuted { muted = nextMuted }
        if solo != nextSolo { solo = nextSolo }
    }

    func channelEnabled(_ index: Int) -> Bool {
        if isADMBWF {
            guard admBedChannels.indices.contains(index) else { return false }
            let id = admBedChannels[index].id
            return !objectMonitor.controlIsActive(id, soloMode: false) && (!admHasSolo || objectMonitor.solo.contains(id))
        }
        return !muted.contains(index) && (solo.isEmpty || solo.contains(index))
    }

    func channelControlsAvailable(_ index: Int) -> Bool {
        guard isADMBWF else { return true }
        guard admBedChannels.indices.contains(index) else { return false }
        return !objectMonitor.isAutomaticallyMuted(admBedChannels[index].id)
    }

    func seek(to seconds: Double) {
        guard file != nil, duration > 0 else { return }
        let target = min(max(0, seconds), max(0, duration - 0.05))
        objectMonitor.beginSeek()
        if playing { play(from: target, initiallyPaused: paused, preservingObjects: true) }
        else {
            elapsed = target; refreshObjects(at: target)
            objectMonitor.isPreparingSeek = false
        }
    }

    func pause() {
        paused.toggle()
        let frames = pcm.map { state in state.lock.withLock { state.paused = paused; return state.frames } }
        objectPCM?.lock.withLock { objectPCM?.paused = paused }
        if let frames {
            elapsed = objectPlaybackStart + Double(frames) / sampleRate
            if duration > 0 { elapsed = min(elapsed, duration) }
            refreshObjects(at: elapsed)
        }
        status = paused ? "已暂停" : "播放中 · \(isSpeakerOnly ? playbackFormatTitle : (isADMBWF ? "ADM BWF" : decoder.title))"
    }

    func stop(preservingObjects: Bool = false) {
        classificationID = UUID()
        isClassifyingInput = false
        pendingClassifiedPlayback = nil
        objectMonitor.requiresDolbyCompatibility = false
        generation = UUID()
        pcm?.lock.lock(); pcm?.stopped = true; pcm?.lock.unlock()
        objectPCM?.lock.withLock { objectPCM?.stopped = true }; objectPCM = nil
        engine?.stop(); engine = nil; source = nil
        timer?.invalidate(); timer = nil; pcm = nil
        preparationTimer?.invalidate(); preparationTimer = nil
        objectSession = nil
        if !preservingObjects {
            objectMonitor.isPreparingSeek = false
            objectPositions = []; objectMonitor.beds = []; objectMonitor.lfe = nil; objectMonitor.updateLevels([])
        }
        objectMonitor.frameProvider = nil
        objectStatus = "添加音频后显示 ADM 对象运动"
        seeking = false; outputLevels = [0, 0]
        decodeProgress = 0
        isDecoding = false
        playing = false; paused = false; levels = Array(repeating: 0, count: meterNames.count)
        clearPeaks()
        clearAlarms()
    }

    private func failObjectPreparation(_ message: String, requiresCompatibility: Bool) {
        let wasPaused = paused
        stop()
        status = message; objectStatus = message
        compatibilityRetryPaused = wasPaused
        objectMonitor.requiresDolbyCompatibility = requiresCompatibility
    }

    func play(from position: Double? = nil, initiallyPaused: Bool = false, preservingObjects: Bool = false) {
        guard let file else { return }
        if isClassifyingInput {
            pendingClassifiedPlayback = (position, initiallyPaused)
            return
        }
        let start = position ?? (duration > 0 && elapsed >= duration - 0.05 ? 0 : elapsed)
        stop(preservingObjects: preservingObjects); elapsed = start; clearPeaks(); clearAlarms()
        startupTimings = ["requested": Date.timeIntervalSinceReferenceDate]
        if isSpeakerOnly {
            playSpeakerStream(file: file, start: start, initiallyPaused: initiallyPaused)
            return
        }
        let directADM = isADMBWF
        let session = directADM ? nil : decodedSession(for: file, at: start)
        guard (directADM || session != nil), let admSession = objectSession(for: file, at: start) else {
            objectMonitor.isPreparingSeek = false
            status = "无法读取解码引擎资源。"; return
        }
        session?.requestPlayback(until: start + 20)
        admSession.requestPlayback(until: start + 20)
        isDecoding = true
        paused = initiallyPaused
        seeking = start > 0
        let id = generation
        let state = PlaybackPCM(names: names)
        state.setChannels(muted: muted, solo: solo)
        state.volume = Float(volume)
        state.outputGain = PlaybackAudioOutput.speakerLayoutGain
        state.outputMuted = outputMuted; state.outputSolo = outputSolo
        state.paused = initiallyPaused
        pcm = state; playing = true
        state.followsADM = directADM || audioOutput == .admBWF
        objectPlaybackStart = start
        beginObjectVisualization(using: admSession)
        beginPreparationProgress(session: session, adm: admSession, id: id)
        status = start > 0 ? "正在定位到 \(Int(start)) 秒…" : "正在解码…"
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var reader: FileHandle?
            var objectReader: FileHandle?
            var admPCM: PlaybackPCM?
            defer { try? reader?.close(); try? objectReader?.close() }
            var cursor: Int64 = 0
            var audioStarted = false
            var positioned = false
            var reportedPCM = false
            var lastProgress = Date.timeIntervalSinceReferenceDate
            var previousProgress = -Double.infinity
            let requestedAt = lastProgress
            while !state.lock.withLock({ state.stopped }) {
                let adm = admSession.snapshot(at: start)
                let objectAudio = admSession.audio.snapshot
                let snapshot = session?.snapshot ?? PlaybackDecodeSession.Snapshot(rate: objectAudio.rate, frames: objectAudio.frames,
                                                                                   finished: adm.finished, error: adm.error)
                // Delivery into the playback rings is progress too. Decoder
                // counters naturally stop increasing once a file is fully cached.
                // Long pauses apply ring backpressure, not a decoder timeout.
                let progress = Double(snapshot.frames) + Double(objectAudio.frames) + adm.processedUntil + Double(cursor)
                let now = Date.timeIntervalSinceReferenceDate
                if progress > previousProgress { previousProgress = progress; lastProgress = now }
                let awaitingDecoder = snapshot.rate <= 0 || objectAudio.rate <= 0 ||
                    (positioned && min(snapshot.frames, objectAudio.frames) <= cursor && !(snapshot.finished && adm.finished))
                if (awaitingDecoder && now - lastProgress > 30) || (!audioStarted && now - requestedAt > 180) {
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.stop()
                        self.cancelDecodedSessions(); self.cancelObjectSessions()
                        self.status = "解码未继续推进，请重试或切换引擎。"
                    }
                    return
                }
                if let error = adm.error {
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.failObjectPreparation(error, requiresCompatibility: adm.requiresResearchCompatibility)
                    }
                    return
                }
                if let error = snapshot.error {
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.stop(); self.status = error
                    }
                    return
                }
                guard snapshot.rate > 0 else { Thread.sleep(forTimeInterval: 0.005); continue }
                if !positioned { cursor = Int64(start * snapshot.rate); positioned = true }
                if !reportedPCM, snapshot.frames > cursor {
                    reportedPCM = true
                    let readyAt = Date.timeIntervalSinceReferenceDate
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.startupTimings["firstPCM"] = readyAt
                    }
                }
                guard objectAudio.rate > 0 else {
                    if adm.finished {
                        Task { @MainActor in
                            guard let self, self.generation == id else { return }
                            self.stop(); self.status = "ADM 没有输出有效对象 PCM。"
                        }
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.005); continue
                }
                guard objectAudio.rate == snapshot.rate else {
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.stop(); self.status = "ADM 与扬声器 PCM 采样率不一致。"
                    }
                    return
                }
                if admPCM == nil {
                    let names = Array(repeating: "Object", count: objectAudio.channels - (objectAudio.hasLFE ? 1 : 0)) + (objectAudio.hasLFE ? ["LFE"] : [])
                    admPCM = PlaybackPCM(names: names)
                }
                let available = min(Int64(4096), snapshot.frames - cursor, objectAudio.frames - cursor)
                if available <= 0 {
                    if snapshot.finished && adm.finished {
                        if audioStarted {
                            Task { @MainActor in
                                guard let self, self.generation == id else { return }
                                let seconds = Double(min(snapshot.frames, objectAudio.frames)) / snapshot.rate
                                if self.duration > 0, seconds + 0.25 < self.duration {
                                    self.stop()
                                    self.status = String(format: "解码不完整：源文件 %.3f 秒，PCM 仅 %.3f 秒。", self.duration, seconds)
                                } else { state.lock.withLock { state.ended = true } }
                            }
                        }
                        else {
                            Task { @MainActor in
                                guard let self, self.generation == id else { return }
                                self.stop(); self.status = "此位置没有可播放的音频。"
                            }
                        }
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.005); continue
                }
                do {
                    let size = Int(available) * state.channels * 4
                    let values: [Float]
                    if let session {
                        if reader == nil { reader = try FileHandle(forReadingFrom: session.pcmURL) }
                        try reader?.seek(toOffset: UInt64((cursor - session.snapshot.origin) * Int64(state.channels * 4)))
                        let data = try reader?.read(upToCount: size) ?? Data()
                        guard data.count == size else { throw CocoaError(.fileReadCorruptFile) }
                        values = data.withUnsafeBytes { raw in
                            stride(from: 0, to: size, by: 4).map {
                                session.isIntegerPCM
                                    ? Float(Int32(littleEndian: raw.loadUnaligned(fromByteOffset: $0, as: Int32.self))) / 2_147_483_648
                                    : raw.loadUnaligned(fromByteOffset: $0, as: Float.self)
                            }
                        }
                    } else { values = Array(repeating: 0, count: size / 4) }
                    guard let admPCM else { throw CocoaError(.fileReadCorruptFile) }
                    if objectReader == nil { objectReader = try FileHandle(forReadingFrom: admSession.audio.url) }
                    try objectReader?.seek(toOffset: UInt64((cursor - objectAudio.origin) * Int64(objectAudio.channels * 4)))
                    let objectSize = Int(available) * objectAudio.channels * 4
                    let objectData = try objectReader?.read(upToCount: objectSize) ?? Data()
                    guard objectData.count == objectSize else { throw CocoaError(.fileReadCorruptFile) }
                    let objectValues = objectData.withUnsafeBytes { raw in
                        stride(from: 0, to: objectSize, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
                    }
                    while !admPCM.push(objectValues) {
                        if state.lock.withLock({ state.stopped }) { return }
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    while !state.push(values) {
                        if state.lock.withLock({ state.stopped }) { return }
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    cursor += available
            if !audioStarted {
                        let readyAt = Date.timeIntervalSinceReferenceDate
                        Task { @MainActor in
                            guard let self, self.generation == id else { return }
                            if self.startupTimings["firstPCM"] == nil { self.startupTimings["firstPCM"] = readyAt }
                            self.status = "PCM 已准备，正在等待 ADM 对象…"
                        }
                        // Do not start Core Audio until the same time range has
                        // both real PCM samples and parsed object positions.
                        let neededUntil = start + Double(available) / snapshot.rate
                        while !state.lock.withLock({ state.stopped }) {
                            let adm = admSession.snapshot(at: start)
                            let failure = session?.snapshot.error ?? adm.error ?? (adm.finished &&
                                ((!directADM && adm.positions.isEmpty) || adm.availableUntil + 0.00002 < neededUntil)
                                ? "ADM 在此播放位置没有有效对象数据，播放未开始。" : nil)
                            if let failure {
                                Task { @MainActor in
                                    guard let self, self.generation == id else { return }
                                    self.failObjectPreparation(failure, requiresCompatibility: adm.requiresResearchCompatibility)
                                }
                                return
                            }
                            if (!adm.positions.isEmpty || directADM) && adm.availableUntil + 0.00002 >= neededUntil { break }
                            if Date.timeIntervalSinceReferenceDate - requestedAt > 180 {
                                Task { @MainActor in
                                    guard let self, self.generation == id else { return }
                                    self.failObjectPreparation("等待 ADM 对象超时，请重试。", requiresCompatibility: false)
                                    self.cancelObjectSessions()
                                }
                                return
                            }
                            Thread.sleep(forTimeInterval: 0.01)
                        }
                        guard !state.lock.withLock({ state.stopped }) else { return }
                        audioStarted = true
                        let admReadyAt = Date.timeIntervalSinceReferenceDate
                        Task { @MainActor in
                            guard let self, self.generation == id else { return }
                            self.startupTimings["firstADM"] = admReadyAt
                            self.startAudio(state, objects: admPCM, session: session, rate: snapshot.rate, id: id, start: start)
                        }
                    }
                } catch {
                    let message = error.localizedDescription
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.stop(); self.status = "读取解码缓存失败：" + message
                    }
                    return
                }
            }
        }
    }

    private func playSpeakerStream(file: URL, start: Double, initiallyPaused: Bool) {
        guard let session = decodedSession(for: file, at: start) else { status = "内置空间音频解码引擎缺失。"; return }
        session.requestPlayback(until: start + 20)
        let state = PlaybackPCM(names: names)
        state.setChannels(muted: muted, solo: solo)
        state.volume = Float(volume)
        state.paused = initiallyPaused
        state.outputMuted = outputMuted; state.outputSolo = outputSolo
        // Object-bearing AV3A is played from its raw bed/object source channels.
        state.followsADM = isAudioVivid && audioVividHasObjects
        pcm = state; playing = true; paused = initiallyPaused; isDecoding = true; seeking = start > 0
        objectPlaybackStart = start
        if isAudioVivid { beginVividObjectVisualization(using: session) }
        let id = generation
        status = "正在解码 \(playbackFormatTitle)…"
        let progressTimer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.generation == id, self.isDecoding else { return }
                let snapshot = session.snapshot
                if snapshot.rate > 0 && self.duration > 0 {
                    self.decodeProgress = min(0.99, Double(snapshot.frames) / snapshot.rate / self.duration)
                }
            }
        }
        preparationTimer = progressTimer
        RunLoop.main.add(progressTimer, forMode: .common)
        let initialMuted = muted, initialSolo = solo, initialVolume = Float(volume)
        let initialOutputMuted = outputMuted, initialOutputSolo = outputSolo
        let vividPlayback = isAudioVivid
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var reader: FileHandle?
            var sourceReader: FileHandle?
            var sourceState: PlaybackPCM?
            defer { try? reader?.close(); try? sourceReader?.close() }
            var cursor: Int64?
            var started = false
            var lastProgress = Date.timeIntervalSinceReferenceDate
            var previousFrames: Int64 = -1
            while !state.lock.withLock({ state.stopped }) {
                let snapshot = session.snapshot
                if snapshot.frames != previousFrames { previousFrames = snapshot.frames; lastProgress = Date.timeIntervalSinceReferenceDate }
                if let error = snapshot.error {
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.stop(); self.status = error
                    }
                    return
                }
                if snapshot.rate <= 0 || (!snapshot.finished && snapshot.frames <= (cursor ?? Int64(start * max(1, snapshot.rate)))) {
                    if Date.timeIntervalSinceReferenceDate - lastProgress > 60 {
                        Task { @MainActor in
                            guard let self, self.generation == id else { return }
                            self.stop(); self.status = "解码未继续推进，请重试。"; self.cancelDecodedSessions()
                        }
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.005); continue
                }
                if vividPlayback, sourceState == nil {
                    guard let sourceNames = session.vividTimeline?.sourceChannelNames,
                          !sourceNames.isEmpty else {
                        Thread.sleep(forTimeInterval: 0.005); continue
                    }
                    let source = PlaybackPCM(names: sourceNames)
                    source.setChannels(muted: initialMuted, solo: initialSolo)
                    source.volume = initialVolume
                    source.paused = initiallyPaused
                    source.outputMuted = initialOutputMuted; source.outputSolo = initialOutputSolo
                    sourceState = source
                }
                if cursor == nil { cursor = Int64(start * snapshot.rate) }
                let position = cursor!
                let available = min(Int64(4096), snapshot.frames - position)
                if available <= 0 {
                    if snapshot.finished {
                        state.lock.withLock { state.ended = true }
                        if !started {
                            Task { @MainActor in
                                guard let self, self.generation == id else { return }
                                self.stop(); self.status = "此位置没有可播放的 PCM。"
                            }
                        }
                        return
                    }
                    Thread.sleep(forTimeInterval: 0.005); continue
                }
                do {
                    let sourceValues: [Float]?
                    if let source = sourceState, let sourceURL = session.vividSourcePCMURL {
                        if sourceReader == nil {
                            guard FileManager.default.fileExists(atPath: sourceURL.path) else {
                                Thread.sleep(forTimeInterval: 0.005); continue
                            }
                            sourceReader = try FileHandle(forReadingFrom: sourceURL)
                        }
                        let sourceSize = Int(available) * source.channels * 4
                        let sourceOffset = UInt64(position * Int64(source.channels * 4))
                        let sourceEnd = try sourceReader?.seekToEnd() ?? 0
                        guard sourceEnd >= sourceOffset + UInt64(sourceSize) else {
                            Thread.sleep(forTimeInterval: 0.005); continue
                        }
                        try sourceReader?.seek(toOffset: sourceOffset)
                        let sourceData = try sourceReader?.read(upToCount: sourceSize) ?? Data()
                        guard sourceData.count == sourceSize else { throw CocoaError(.fileReadCorruptFile) }
                        sourceValues = sourceData.withUnsafeBytes { bytes in
                            Array(bytes.bindMemory(to: Float.self))
                        }
                    } else {
                        sourceValues = nil
                    }
                    if reader == nil { reader = try FileHandle(forReadingFrom: session.pcmURL) }
                    try reader?.seek(toOffset: UInt64(position * Int64(state.channels * 4)))
                    let data = try reader?.read(upToCount: Int(available) * state.channels * 4) ?? Data()
                    guard data.count == Int(available) * state.channels * 4 else { throw CocoaError(.fileReadCorruptFile) }
                    let values = data.withUnsafeBytes { bytes in
                        Array(bytes.bindMemory(to: Float.self))
                    }
                    if let source = sourceState, let sourceValues {
                        while !source.push(sourceValues) {
                            if state.lock.withLock({ state.stopped }) { return }
                            Thread.sleep(forTimeInterval: 0.005)
                        }
                    }
                    while !state.push(values) {
                        if state.lock.withLock({ state.stopped }) { return }
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    cursor = position + available
                    if !started {
                        started = true
                        let source = sourceState
                        Task { @MainActor in
                            guard let self, self.generation == id else { return }
                            self.startAudio(state, objects: source, session: session, rate: snapshot.rate, id: id, start: start)
                        }
                    }
                } catch {
                    let message = error.localizedDescription
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        self.stop(); self.status = "PCM 读取失败：" + message
                    }
                    return
                }
            }
        }
    }

    private func beginPreparationProgress(session: PlaybackDecodeSession?, adm: ADMVisualizationSession, id: UUID) {
        let update: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, self.generation == id, self.isDecoding, self.duration > 0 else { return }
            let audio = adm.audio.snapshot
            let metadata = adm.snapshot(at: self.elapsed)
            let pcm = session?.snapshot ?? PlaybackDecodeSession.Snapshot(rate: audio.rate, frames: audio.frames,
                                                                          finished: metadata.finished, error: metadata.error)
            let pcmSeconds = pcm.rate > 0 ? Double(pcm.frames) / pcm.rate : 0
            let objects = adm.audio.snapshot
            let objectSeconds = objects.rate > 0 ? Double(objects.frames) / objects.rate : 0
            // Scanned input is not playable ADM. Progress must use validated,
            // committed metadata and both actual PCM streams, including on seek.
            if pcm.finished && metadata.finished && pcm.error == nil && metadata.error == nil {
                self.decodeProgress = 1
            } else {
                self.decodeProgress = min(0.99, max(0, min(pcmSeconds, metadata.availableUntil, objectSeconds) / self.duration))
            }
        }
        update()
        let progressTimer = Timer(timeInterval: 0.1, repeats: true) { _ in
            Task { @MainActor in update() }
        }
        preparationTimer = progressTimer
        RunLoop.main.add(progressTimer, forMode: .common)
    }

    private func startAudio(_ state: PlaybackPCM, objects: PlaybackPCM?, session: PlaybackDecodeSession?, rate: Double, id: UUID, start: Double) {
        guard generation == id else { return }
        if let session { startupTimings.merge(session.startupTimings) { _, latest in latest } }
        if isADMBWF, let objectSession { duration = objectSession.snapshot(at: start).availableUntil }
        startupTimings["engineSetup"] = Date.timeIntervalSinceReferenceDate
        let audio = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        objectPCM = objects
        objects?.lock.withLock {
            objects?.paused = paused; objects?.volume = Float(volume)
            objects?.outputMuted = outputMuted; objects?.outputSolo = outputSolo
        }
        sampleRate = rate
        if isAudioVivid || !isSpeakerOnly { refreshObjects(at: start) }
        let node = Self.makeSourceNode(state: state, objects: objects, format: format)
        audio.attach(node); audio.connect(node, to: audio.mainMixerNode, format: format)
        do { try audio.start() } catch { stop(); status = error.localizedDescription; return }
        startupTimings["engineReady"] = Date.timeIntervalSinceReferenceDate
        engine = audio; source = node; sampleRate = rate
        seeking = false
        // 解码阶段在首个可播放 PCM 到达后结束；后续状态属于播放/缓冲。
        isDecoding = false
        objectMonitor.isPreparingSeek = false
        decodeProgress = 1
        preparationTimer?.invalidate(); preparationTimer = nil
        status = paused ? "已暂停" : "播放中 · \(isSpeakerOnly ? playbackFormatTitle : (isADMBWF ? "ADM BWF" : decoder.title))"
        lastPlaybackMaintenance = -Double.infinity
        let meterTimer = Timer(timeInterval: SpatialAudioRefresh.interval, repeats: true) { [weak self] _ in
            // This timer is registered only on RunLoop.main. Execute in that
            // callback, rather than queuing a second actor task for each tick.
            MainActor.assumeIsolated {
                guard let self, self.generation == id else { return }
                let (frames, finished) = self.refreshMeters(from: state)
                let elapsed = start + Double(frames) / rate
                let boundedElapsed = self.duration > 0 ? min(elapsed, self.duration) : elapsed
                self.elapsed = boundedElapsed
                if self.isAudioVivid || !self.isSpeakerOnly { self.refreshObjects(at: boundedElapsed) }
                if frames > 0, self.startupTimings["firstOutput"] == nil {
                    self.startupTimings["firstOutput"] = Date.timeIntervalSinceReferenceDate
                }
                if finished {
                    if self.canPlayNext { self.nextTrack() }
                    else {
                        self.stop()
                        self.decodeProgress = 1
                        self.status = "播放结束"
                    }
                    return
                }
                // Decode progress/lookahead are bookkeeping, independent of
                // signal presentation. Keep IO and global UI invalidations out
                // of the per-frame path, including while paused.
                let now = CACurrentMediaTime()
                guard now - self.lastPlaybackMaintenance >= 0.25 else { return }
                self.lastPlaybackMaintenance = now
                let objects = self.objectSession?.audio.snapshot
                let metadata = self.objectSession?.snapshot(at: self.elapsed)
                let decoded = session?.snapshot ?? PlaybackDecodeSession.Snapshot(rate: objects?.rate ?? rate, frames: objects?.frames ?? 0,
                                                                                  finished: metadata?.finished ?? false, error: metadata?.error)
                let progress = decoded.finished && decoded.error == nil ? 1 :
                    (self.duration > 0 ? min(1, Double(decoded.frames) / rate / self.duration) : 0)
                if self.decodeProgress != progress { self.decodeProgress = progress }
                if self.isSpeakerOnly && decoded.finished && decoded.error == nil {
                    let duration = Double(decoded.frames) / rate
                    if self.duration != duration { self.duration = duration }
                }
                session?.requestPlayback(until: self.elapsed + 20)
                self.objectSession?.requestPlayback(until: self.elapsed + 20)
                self.prepareNextTrack()
            }
        }
        timer = meterTimer
        RunLoop.main.add(meterTimer, forMode: .common)
    }

    // Core Audio invokes this block on its render thread. Construct it outside
    // MainActor so Swift 6 does not insert a main-executor assertion there.
    private nonisolated static func makeSourceNode(state: PlaybackPCM, objects: PlaybackPCM?, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, count, list in
            guard let objects else {
                state.render(Int(count), UnsafeMutableAudioBufferListPointer(list))
                return noErr
            }
            let ready = min(Int(count), state.availableFrames, objects.availableFrames)
            let followsADM = state.lock.withLock { state.followsADM }
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            // Consume both rings on one sample clock. Only the selected source
            // writes the device buffers; the other is discarded for synchrony.
            if followsADM {
                state.discard(ready); objects.render(ready, buffers)
            } else {
                objects.discard(ready); state.render(ready, buffers)
            }
            return noErr
        }
    }
}
