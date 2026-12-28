import AVFoundation
import CoreAudio
import SwiftUI
import Combine
import UniformTypeIdentifiers
import os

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
    @Published private(set) var downloadedLyrics: [URL: String] = [:]

    func setLyrics(_ text: String, for file: URL) {
        let file = file.standardizedFileURL
        guard downloadedLyrics[file] != text else { return }
        MusicLyricsCache.store(text, for: file)
        downloadedLyrics[file] = text
    }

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
            passthroughRenderer?.setVolume(Float(volume) * passthroughFadeGain)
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
    @Published var file: URL? {
        didSet {
            guard oldValue != file else { return }
            coreDecodeTasks.values.forEach { $0.cancel() }
            coreDecodeTasks.removeAll()
            coreCache.removeAll()
            coreMeterPreviews.removeAll()
            coreMeterGeneration = UUID()
        }
    }
    @Published private(set) var isADMBWF = false
    @Published private(set) var isMPEGH = false
    @Published private(set) var isAudioVivid = false
    @Published private(set) var classifiedAudioFormat: String?
    @Published private(set) var isAC4 = false
    @Published private(set) var ac4MinimalCompatibilityLevel: Int?
    @Published private(set) var ac4PresentationLabels: [String] = []
    var ac4PresentationCount: Int { ac4PresentationLabels.count }
    var isAC4MultiPresentation: Bool { isAC4 && ac4PresentationCount > 1 }
    private var ac4ChannelLayout: String?
    @Published private(set) var ac4DialogueOutput: String?
    var activeAC4PresentationIndex: Int {
        ac4DecoderOptions.presentationIndex < ac4PresentationCount || ac4PresentationCount == 0
            ? ac4DecoderOptions.presentationIndex : 0
    }
    @Published var ac4DecoderOptions = AC4DecoderOptions.load() {
        didSet {
            guard ac4DecoderOptions != oldValue else { return }
            ac4DecoderOptions.save()
            if isAC4 {
                classifyAC4Presentation(restartingPlayback: playing, position: elapsed, paused: paused)
            }
        }
    }
    @Published private(set) var channelAudioInfo: ChannelAudioInfo?
    var isChannelAudio: Bool { channelAudioInfo != nil && inputFormat != "E-AC-3 JOC" }
    var ac4PresentationRoute: AC4PresentationRoute { AC4PresentationRoute(minimalCompatibilityLevel: ac4MinimalCompatibilityLevel, hasDialogue: ac4DialogueOutput != nil) }
    var isAC4AJOC: Bool { isAC4 && ac4PresentationRoute.supportsAJOCAudio }
    var isAC4IMS: Bool { isAC4 && ac4PresentationRoute == .immersiveStereo }
    var isAC4ChannelBased: Bool { isAC4 && (ac4PresentationRoute == .channelBased || ac4PresentationRoute == .dialoguePresentation) }
    private func ac4ChannelInfo(for level: Int?, dialogueOutput: String? = nil, nativeLayout: String? = nil) -> ChannelAudioInfo? {
        if let dialogueOutput {
            guard !AC4PresentationRoute(minimalCompatibilityLevel: level, hasDialogue: true).supportsAJOCAudio else { return nil }
            return dialogueOutput == "2.0"
                ? ChannelAudioInfo(sampleRate: 48_000, channels: 2, sourceLayout: "stereo")
                : ChannelAudioInfo(sampleRate: 48_000, channels: 6, sourceLayout: "5.1(side)")
        }
        if level == 0 { return ChannelAudioInfo(sampleRate: 48_000, channels: 2, sourceLayout: "stereo") }
        guard let output = AC4PresentationRoute.channelOutput(for: level, nativeLayout: nativeLayout) else { return nil }
        return ChannelAudioInfo(sampleRate: 48_000, channels: output.channels, sourceLayout: output.sourceLayout)
    }
    private var isADMObjectInput: Bool { isADMBWF || isAC4AJOC }
    private var appleMusicPlaybackFile: URL?

    private var pcmPlaybackLookahead: Double {
        if isTrueHDInput || isAC4 || (file != nil && file == appleMusicPlaybackFile) { return 15 }
        return 20
    }

    private var playbackLookahead: Double {
        if file?.pathExtension.lowercased() == "eb3" { return ADMVisualizationSession.priorityDuration }
        return pcmPlaybackLookahead
    }
    private var playbackEngineTitle: String {
        if isTrueHDInput { return RenderEngine.dolbyTrueHD.title }
        if isAC4IMS { return "Dolby AC-4 IMS" }
        if isAC4AJOC { return meterDecodeSession?.ac4SpeakerRendererInUse?.rawValue ?? ac4ObjectRenderer.rawValue }
        return isADMBWF ? "ADM BWF" : decoder.title
    }
    let outputLog = DecoderOutputLog()
    let renderMeterWaveforms = RenderMeterWaveformCache()
    @Published private var vividInputInfo: AudioVividDecoder.Info?
    private var isCorrectingVividLayout = false
    private static let trueHDCBIDefaultLayout = RenderLayout.supported.first { $0.name == "7.1" }!

    var isTrueHDBase: Bool { inputFormat == RenderEngine.dolbyTrueHD.title }
    private static let trueHDBaseLayouts = RenderLayout.supported.filter { ["2.0", "5.1", "7.1"].contains($0.name) }

    var availableSpeakerLayouts: [RenderLayout] {
        if isAC4AJOC {
            return RenderLayout.supported.filter {
                ["2.0", "5.1", "5.1.2", "5.1.4", "7.1", "7.1.2", "7.1.4", "9.1.6"].contains($0.name)
            }
        }
        if isTrueHDBase { return Self.trueHDBaseLayouts }
        if isTrueHDCBI { return TrueHDInput.cbiLayouts }
        if let channelAudioInfo { return [channelAudioInfo.layout] }
        guard isAudioVivid else { return RenderLayout.supported }
        if let info = vividInputInfo, (info.objectCount ?? 0) > 0 { return [info.rawSourceLayout] }
        return RASpeakerLayout.vividLayouts(for: vividInputInfo.map { [$0] } ?? []).map(\.vividPlaybackLayout)
    }
    var audioVividHasObjects: Bool { isAudioVivid && (vividInputInfo?.objectCount ?? 0) > 0 }
    var isTrueHDCBI: Bool { inputFormat == TrueHDInput.cbiFormat }
    var isTrueHDAtmos: Bool { inputFormat == TrueHDInput.atmosFormat }
    @Published var trueHDHeadphoneOutput = false {
        didSet {
            guard oldValue != trueHDHeadphoneOutput, isTrueHDAtmos, playing else { return }
            play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
        }
    }
    private var trueHDHeadphoneTask: Task<Void, Never>?
    private var trueHDCaptureTask: Task<TrueHDSpatialCapture, Error>?
    private let trueHDMonitorLevels = ADMMonitorState()
    private var trueHDCompleteCapture: TrueHDSpatialCapture?
    var isPreparingTrueHDElements: Bool { trueHDCompleteCapture == nil && !trueHDSpatialCaptureFailed }
    private var trueHDCaptureTrack: Int?
    private var trueHDCaptureID = UUID()

    @Published private(set) var trueHDSpatialCapture: TrueHDSpatialCapture?
    @Published private(set) var trueHDSpatialCaptureFailed = false

    @Published private(set) var trueHDElementMuted: Set<Int> = []
    @Published private(set) var trueHDElementSolo: Set<Int> = []

    func toggleTrueHDElement(_ index: Int, solo: Bool) {
        guard let capture = trueHDSpatialCapture, capture.elements.names.indices.contains(index),
              !trueHDObjectAutomaticallyMuted(index, at: elapsed) else { return }
        if solo {
            if trueHDElementSolo.remove(index) == nil {
                trueHDElementSolo.insert(index)
                trueHDElementMuted.remove(index)
            }
        } else if trueHDElementMuted.remove(index) == nil {
            trueHDElementMuted.insert(index)
            trueHDElementSolo.remove(index)
        }
        updateTrueHDListeningControls()
    }

    func trueHDObjectAutomaticallyMuted(_ slot: Int, at time: Double) -> Bool {
        objectMonitor.muteBedObjects &&
            trueHDSpatialCapture?.position(at: time, slot: slot)?.matchesSpeakerBed == true
    }

    private var effectiveTrueHDElementMute: Set<Int> {
        guard objectMonitor.muteBedObjects, let capture = trueHDSpatialCapture else { return trueHDElementMuted }
        return trueHDElementMuted.union(capture.tracks.indices.filter {
            trueHDObjectAutomaticallyMuted($0, at: elapsed)
        })
    }

    private var usesTrueHDElementListening: Bool {
        objectMonitor.muteBedObjects || !trueHDElementMuted.isEmpty || !trueHDElementSolo.isEmpty
    }

    private func updateTrueHDListeningControls() {
        guard playing, trueHDCompleteCapture != nil else { return }
        if monitoringTrueHDElements && usesTrueHDElementListening, let pcm {
            let muted = effectiveTrueHDElementMute
            let solo = trueHDElementSolo
            pcm.lock.withLock { pcm.setChannels(muted: muted, solo: solo) }
        } else if monitoringTrueHDElements != usesTrueHDElementListening {
            play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
        }
    }

    func trueHDMonitorFrame() -> [ADMObjectPosition] {
        guard let capture = trueHDSpatialCapture else { return [] }
        let time = clock.elapsed
        let muted = effectiveTrueHDElementMute
        var ordinal = 0
        let positions = capture.tracks.indices.compactMap { index -> ADMObjectPosition? in
            guard !capture.lfeSlots.contains(index) else { return nil }
            ordinal += 1
            guard var position = capture.position(at: time, slot: index) else { return nil }
            position.ordinal = ordinal
            position.level = muted.contains(index) ||
                (!trueHDElementSolo.isEmpty && !trueHDElementSolo.contains(index))
                ? 0 : capture.level(at: time, slot: index)
            position.bedMuted = trueHDObjectAutomaticallyMuted(index, at: time)
            return position
        }
        trueHDMonitorLevels.updateLevels(positions)
        return zip(positions, trueHDMonitorLevels.applyingControls(positions)).map { original, smoothed in
            var position = smoothed
            position.bedMuted = original.bedMuted
            return position
        }
    }

    func toggleTrueHDMonitorSolo(_ id: String) {
        guard let index = trueHDSpatialCapture?.tracks.firstIndex(where: { $0.id == id }) else { return }
        toggleTrueHDElement(index, solo: true)
    }

    var trueHDMonitorSoloIDs: Set<String> {
        guard let capture = trueHDSpatialCapture else { return [] }
        return Set(trueHDElementSolo.compactMap { capture.tracks.indices.contains($0) ? capture.tracks[$0].id : nil })
    }

    private func clearTrueHDSpatialCapture() {
        trueHDCaptureTask?.cancel()
        trueHDCaptureTask = nil
        trueHDCaptureTrack = nil
        trueHDCaptureID = UUID()
        trueHDElementMuted = []
        trueHDElementSolo = []
        trueHDSpatialCapture = nil
        trueHDCompleteCapture = nil
        trueHDMonitorLevels.clear()
        trueHDSpatialCaptureFailed = false
    }

    func loadTrueHDSpatialCapture() async {
        _ = try? await sharedTrueHDSpatialCapture()
    }

    private func publishTrueHDPreview(_ capture: TrueHDSpatialCapture, file: URL, track: Int, id: UUID) {
        guard trueHDCaptureID == id, self.file == file, classifiedAudioTrackIndex == track else { return }
        guard trueHDCompleteCapture == nil,
              capture.elements.peaks.count > (trueHDSpatialCapture?.elements.peaks.count ?? 0) else { return }
        trueHDSpatialCapture = capture
    }

    private func prewarmTrueHDDecoders(for url: URL) {
        guard isTrueHDAtmos, file == url else { return }
        Task(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            async let objects: Void = self.loadTrueHDSpatialCapture()
            _ = try? await self.loadCore(file: url, presentation: nil)
            await objects
        }
    }

    private func sharedTrueHDSpatialCapture() async throws -> TrueHDSpatialCapture {
        guard isTrueHDAtmos, let file, let resources else { throw CocoaError(.fileNoSuchFile) }
        let track = classifiedAudioTrackIndex
        if trueHDCaptureTrack != track { clearTrueHDSpatialCapture() }
        let worker: Task<TrueHDSpatialCapture, Error>
        if let pending = trueHDCaptureTask {
            worker = pending
        } else if let capture = trueHDCompleteCapture {
            return capture
        } else {
            trueHDCaptureTrack = track
            trueHDCaptureID = UUID()
            trueHDSpatialCaptureFailed = false
            let id = trueHDCaptureID
            worker = Task.detached(priority: .utility) { [weak self] in
                try TrueHDSpatialCapture.read(file: file, track: track,
                    resources: resources, onProgress: { [weak self] capture in
                        Task { @MainActor in
                            self?.publishTrueHDPreview(capture, file: file, track: track, id: id)
                        }
                    })
            }
            trueHDCaptureTask = worker
        }
        let id = trueHDCaptureID
        let result = await worker.result
        guard trueHDCaptureID == id, self.file == file, classifiedAudioTrackIndex == track else {
            throw CancellationError()
        }
        trueHDCaptureTask = nil
        if trueHDCompleteCapture == nil, let completeCapture = try? result.get() {
            trueHDCompleteCapture = completeCapture
            trueHDSpatialCapture = completeCapture
            if duration <= 0 { duration = completeCapture.elements.overview.duration }
            updateTrueHDListeningControls()
        }
        trueHDSpatialCaptureFailed = trueHDSpatialCapture == nil
        try Task.checkCancellation()
        return try result.get()
    }

    var isTrueHDInput: Bool { inputFormat?.lowercased().contains("truehd") == true }
    var trackPages: [PlaybackTrackPage] {
        guard file != nil else { return [.bed, .object, .meters, .core] }
        if isADMBWF {
            return [.bed, .object]
        }
        if isTrueHDAtmos { return [.object, .meters, .core] }
        if isTrueHDBase { return [.core] }
        if inputFormat == "E-AC-3 JOC" { return [.object, .meters, .core] }
        if isAC4MultiPresentation || isAC4AJOC { return [.object, .core, .meters] }
        if ac4PresentationRoute == .dialoguePresentation && isAC4 {
            return ([3,4].contains(ac4MinimalCompatibilityLevel ?? -1) ? [.object] : []) + [.core, .meters]
        }
        if isAC4 || ["AC3","AC-3","E-AC-3","EAC3"].contains(inputFormat?.uppercased() ?? "") { return [.core] }
        if isAudioVivid {
            if audioVividHasObjects { return (meterNames.isEmpty ? [] : [.bed]) + [.object, .core, .meters] }
            if vividInputInfo == nil { return [.core, .meters] }
        }
        if isMPEGH {
            switch mpegHSignalKind {
            case .mixed: return [.bed, .object, .meters]
            case .objects: return [.object, .core, .meters]
            default: return [.core, .meters]
            }
        }
        return [.meters]
    }
    enum MPEGHSignalKind { case channels, objects, mixed }
    @Published private(set) var mpegHSignalKind = MPEGHSignalKind.channels
    var renderMeterUnavailable: Bool {
        (isMPEGH && trackPages == [.core,.meters]) || (isAudioVivid && (audioVividHasObjects || vividInputInfo == nil))
    }
    var isSpeakerOnly: Bool { isTrueHDInput || isMPEGH || isAudioVivid || (isAC4 && !isAC4AJOC) || isChannelAudio }
    private var playbackFormatTitle: String { inputFormat ?? (isAC4 ? ac4PresentationRoute.formatTitle : isChannelAudio ? "普通音频" : decoder.title) }
    @Published private(set) var isClassifyingInput = false
    private var classificationID = UUID()
    @Published private(set) var classifiedAudioTrackIndex = 0
    private var pendingClassifiedPlayback: (position: Double?, paused: Bool)?
    @Published var mpegHEngine: MPEGHEngine = .mpegh3ddc {
        didSet {
            guard oldValue != mpegHEngine else { return }
            if isMPEGH {
                objectMonitor.clear()
                mpegHSignalKind = .channels
                reconfigureSpeakerPlayback(resetChannels: false)
            }
        }
    }
    @Published var mpegHLayout = RASpeakerLayout.standard22Point2 {
        didSet { if isMPEGH && mpegHLayout != oldValue { reconfigureSpeakerPlayback(resetChannels: true) } }
    }
    var playbackDisplayFormat: String? {
        if isAC4MultiPresentation { return "AC-4 PBDE" }
        if isAC4ChannelBased { return "AC-4 CB" }
        return PlaybackFormatLogo.displayTitle(inputFormat)
    }
    var isALAC: Bool { inputFormat == "ALAC" }
    var usesSystemALACPlayback: Bool {
        isALAC && currentOutputOverride != .speakerLayout &&
            classifiedAudioTrackIndex == 0 && file.map(passthroughSourceURL) == true
    }
    var inputFormat: String? {
        guard let file else { return nil }
        return isADMBWF ? "ADM BWF" : (isAudioVivid ? "AV3A" : (isMPEGH ? "MPEG-H 3D" : (isAC4 ? ac4PresentationRoute.formatTitle : classifiedAudioFormat ?? metadata[file]?.audioFormat)))
    }
    @Published private(set) var admBedChannels: [ADMObjectPosition] = []
    @Published private(set) var admHasSolo = false
    // Audio Vivid follows each source header without replacing the Atmos choice.
    private(set) var atmosLayout = RenderLayout.supported.first { $0.name == "9.1.6" }!
    @Published var layout = RenderLayout.supported.first { $0.name == "9.1.6" }! {
        didSet {
            guard !isCorrectingVividLayout else { return }
            if (isAC4AJOC || isAudioVivid || isTrueHDCBI || isTrueHDBase), !availableSpeakerLayouts.contains(layout) {
                isCorrectingVividLayout = true
                layout = availableSpeakerLayouts.contains(oldValue) ? oldValue : availableSpeakerLayouts.max { $0.channels < $1.channels }!
                isCorrectingVividLayout = false
            }
            if (!isSpeakerOnly || isMPEGH) && !isADMObjectInput && RenderLayout.supported.contains(layout) {
                atmosLayout = layout
            }
            if (isAC4AJOC || isTrueHDBase || (!isMPEGH && !isChannelAudio && !isAC4)) && layout != oldValue { reconfigureSpeakerPlayback(resetChannels: true) }
        }
    }
    @Published var playing = false {
        didSet { updateObjectAnimationState() }
    }
    @Published var paused = false {
        didSet { updateObjectAnimationState() }
    }
    @Published var status = "导入歌曲，选择声床布局后播放。" {
        didSet {
            guard status != oldValue else { return }
            if ["失败", "无法", "不完整", "未继续推进", "尚未接入", "缺失", "没有可播放", "没有输出"].contains(where: status.contains) {
                logPlayback(status, level: .error)
            } else if status == "播放结束" {
                logPlayback(status)
            }
        }
    }

    private func logPlayback(_ message: String, level: OutputLogLevel = .info) {
        outputLog.append(message, module: "\(inputFormat ?? "播放") · \(file?.lastPathComponent ?? "未加载文件")", level: level)
    }
    @Published var decodeProgress = 0.0
    @Published var isDecoding = false {
        didSet { updateObjectAnimationState() }
    }
    @Published var ac4ObjectRenderer: ADMVisualizationEngine = .dolbyAJOC {
        didSet {
            guard isAC4AJOC, ac4ObjectRenderer != oldValue else { return }
            let resume = playing, position = elapsed, wasPaused = paused
            cancelObjectSessions()
            if resume { play(from: position, initiallyPaused: wasPaused) }
        }
    }
    var offersAC4SpeakerRenderer: Bool { isAC4AJOC && layout.name == "9.1.6" }
    @Published var ac4SpeakerDevice: AudioDeviceID = 0 {
        didSet {
            if offersAC4SpeakerRenderer && oldValue != ac4SpeakerDevice {
                reconfigureSpeakerPlayback(resetChannels: false)
            }
        }
    }

    @Published var ac4SpeakerRenderer: AC4SpeakerRenderer = .ajoctest {
        didSet {
            if offersAC4SpeakerRenderer && oldValue != ac4SpeakerRenderer {
                reconfigureSpeakerPlayback(resetChannels: false)
            }
        }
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
            let retry = dolbyResearchCompatibility && objectMonitor.requiresDolbyCompatibility && file != nil && !isADMObjectInput
            let resume = playing || retry, position = elapsed, wasPaused = retry ? compatibilityRetryPaused : paused
            cancelObjectSessions()
            if resume { play(from: position, initiallyPaused: wasPaused) }
        }
    }
    @Published private(set) var filmRoomResult: FilmRoomResult = .pending
    @Published var filmRoomPreset: FilmRoomPreset = .systemDefault {
        didSet {
            guard filmRoomPreset != oldValue, supportsFilmRoomSelection, playing else { return }
            play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
        }
    }

    var usesDolbyChannelSettings: Bool {
        isTrueHDBase || isTrueHDCBI || isAC4ChannelBased || isAC4IMS ||
            ["AC3", "AC-3", "E-AC-3"].contains(inputFormat ?? "")
    }

    var supportsAtmosPassthrough: Bool { inputFormat == "E-AC-3 JOC" }
    var audioOutputTitle: String { usesSystemALACPlayback ? "系统播放" : audioOutput.title }

    var supportsSpeakerLayoutPlayback: Bool { !isADMBWF }
    var supportsSystemMultichannelPlayback: Bool {
        supportsSpeakerLayoutPlayback && ac4PresentationRoute != .objectDialoguePresentation
            && meterLayout.channels > 2
            && !(isAudioVivid && audioVividHasObjects)
            && SystemMultichannelPlayback.makeFormat(meterLayout, rate: 48_000) != nil
    }

    func supportsOutputMode(_ mode: PlaybackOutputMode) -> Bool {
        switch mode {
        case .atmosPassthrough:
            supportsAtmosPassthrough
        case .systemMultichannel:
            supportsSystemMultichannelPlayback
        case .binaural:
            true
        }
    }

    var supportsFilmRoomSelection: Bool {
        supportsAtmosPassthrough && audioOutput == .atmosPassthrough
    }

    @Published private var preferredAudioOutput = PlaybackOutputMode.saved(
        UserDefaults.standard.string(forKey: "playbackDefaultAudioOutput")) {
        didSet { UserDefaults.standard.set(preferredAudioOutput.rawValue, forKey: "playbackDefaultAudioOutput") }
    }

    @Published private var currentOutputOverride: PlaybackAudioOutput?

    var defaultAudioOutput: PlaybackOutputMode {
        get { preferredAudioOutput }
        set {
            guard preferredAudioOutput != newValue else { return }
            let previousOutput = audioOutput
            preferredAudioOutput = newValue
            currentOutputOverride = nil
            if audioOutput != previousOutput { reconcileOutputPath(audioOutput) }
        }
    }
    var outputMode: PlaybackOutputMode {
        get {
            if audioOutput == .speakerLayout, !supportsSystemMultichannelPlayback { return .binaural }
            return audioOutput.mode
        }
        set {
            guard newValue != outputMode else { return }
            audioOutput = newValue.route(supportsPassthrough: supportsAtmosPassthrough, objectInput: isADMObjectInput)
        }
    }

    var audioOutput: PlaybackAudioOutput {
        get {
            if isAC4AJOC { return .speakerLayout }
            if isADMBWF { return .admBWF }
            if let override = currentOutputOverride {
                if override == .admBWF && (isChannelAudio || isMPEGH || isTrueHDInput) { return .speakerLayout }
                if override != .atmosPassthrough || supportsAtmosPassthrough { return override }
            }
            return preferredAudioOutput.route(supportsPassthrough: supportsAtmosPassthrough, objectInput: false)
        }
        set {
            if audioOutput != newValue { switchOutput(to: newValue) }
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
    @Published private var objectSession: ADMVisualizationSession?
    var waveformObjectSession: ADMVisualizationSession? {
        guard !isADMBWF, objectSession?.file == file else { return nil }
        return objectSession
    }
    private var monitorExportState: ADMMonitorState?
    private var monitorExportSession: ADMVisualizationSession?
    private var monitorExportRetried = false
    private var lastPlaybackMaintenance = -Double.infinity
    private var lastSystemMultichannelProgressAt = 0.0
    private var lastSystemMultichannelPlayedFrames: Int64 = -1
    private var didLogSystemMultichannelStall = false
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
    @Published private var decodedSessions: [PlaybackDecodeSession] = []
    @Published private var meterDecodeSession: PlaybackDecodeSession?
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
    #if BINAURAL_APP
    private var headphoneOutput: PlayerBinauralOutput?
    private var deviceSubscription: AnyCancellable?
    #endif
    private var pcmRenderInput: PCMRenderInput?
    private var retainingPCMEngine = false

    private final class PCMRenderInput: @unchecked Sendable {
        struct Track {
            let state: PlaybackPCM
            let objects: PlaybackPCM?
            let channelMap: [Int]
        }

        let format: AVAudioFormat
        let layout: RenderLayout
        private let lock = NSLock()
        private var track: Track
        private var queuedTrack: Track?
        let crossfadeFrames: Int
        let crossfadeScratch: UnsafeMutablePointer<Float>

        init(format: AVAudioFormat, layout: RenderLayout, track: Track) {
            self.format = format
            self.layout = layout
            self.track = track
            crossfadeFrames = max(1, Int(format.sampleRate * 0.12))
            crossfadeScratch = .allocate(capacity: crossfadeFrames * Int(format.channelCount))
        }

        deinit { crossfadeScratch.deallocate() }

        func currentTrack() -> Track { lock.withLock { track } }
        func nextTrack() -> Track? { lock.withLock { queuedTrack } }
        func queueTrack(_ next: Track) { lock.withLock { queuedTrack = next } }
        func advanceIfDrained() -> Track? {
            lock.withLock {
                guard track.state.lock.withLock({ track.state.ended && track.state.drained }),
                      let next = queuedTrack else { return nil }
                track = next
                queuedTrack = nil
                return next
            }
        }
    }
    /// 直通模式使用的 AVPlayer：把原始 E-AC-3 JOC 交给系统解码。
    private var passthroughRenderer: PlayerAudioPlayback?
    private var systemMultichannel: SystemMultichannelPlayback?
    private var allowsSystemMultichannel = true
    private var passthroughExitTask: Task<Void, Never>?
    private var passthroughFadeGain: Float = 1
    private var fadeInNextEngine = false
    private var passthroughPreparation: Task<Void, Never>?
    private var passthroughTimer: Timer?
    private var passthroughWrapTask: Task<Void, Never>?
    private var passthroughWrapFile: URL?
    private var passthroughWrappedNextURL: URL?
    private var passthroughTemporaryDirectory: URL?
    private var isPreparingPassthrough = false
    /// 当前输出布局的说明，显示在状态里便于用户确认走的是多声道还是下混。
    @Published var outputLayoutNote = ""
    /// 直通模式下的系统播放器时间。时钟、监视器、对象位置统一以它为准。
    private var passthroughClock = 0.0
    private var passthroughStatusLabel = ""
    private var playingWithoutLayoutPCM = false
    @Published var gainTest = PlaybackGainTest.playbackDefaults {
        didSet {
            pcm?.applyGainTest(gainTest)
            objectPCM?.applyGainTest(gainTest)
        }
    }

    var activeGainSource: BinauralPlaybackSource? {
        guard let pcm, playing else { return nil }
        if pcm.lock.withLock({ pcm.followsADM }), let objectPCM { return objectPCM.playbackSource }
        return pcm.playbackSource
    }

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
    var names: [String] {
        if isTrueHDBase { return TrueHDInput.baseChannelNames(layout) }
        return channelAudioInfo?.names ?? (isMPEGH ? mpegHLayout.playbackNames : layout.exportChannelNames)
    }
    var meterNames: [String] {
        if isADMBWF { return admBedChannels.map(\.name) }
        if isMPEGH { return mpegHLayout.channelLabels }
        if isAudioVivid, let info = vividInputInfo {
            return Array(info.sourceChannelNames.prefix(max(0, info.channels - (info.objectCount ?? 0))))
        }
        return names
    }
    var meterLayout: RenderLayout {
        if isTrueHDBase { return layout }
        if let channelAudioInfo { return channelAudioInfo.layout }
        if isMPEGH { return mpegHLayout.playbackLayout }
        if isAudioVivid, let info = vividInputInfo { return info.bedLayout }
        // 直通：用户选的扬声器布局就是要显示的通道集合。
        // 不能走下面的「从声床反推」分支，否则 5.1 的声床会盖掉用户选的
        // 9.1.6，电平表就只剩 6 路而不是 16 路。
        if audioOutput == .atmosPassthrough { return layout }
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
    var outputChannelLayout: RenderLayout {
        if audioOutput == .speakerLayout, ac4PresentationRoute != .objectDialoguePresentation {
            return meterLayout
        }
        return RenderLayout(name: "2.0", channels: 2, channelOrder: "L, R", hasStandardWaveMask: false)
    }

    func meterNames(for360RA: Bool) -> [String] {
        if for360RA { return mpegHLayout.channelLabels }
        if isTrueHDBase { return TrueHDInput.baseChannelNames(layout) }
        // 直通：电平表按所选扬声器布局的通道显示（如 9.1.6 的 16 路），
        // 与 ADM 里逐个对象的通道无关。
        if audioOutput == .atmosPassthrough, !isChannelAudio {
            return meterLayout.exportChannelNames
        }
        if isADMBWF { return admBedChannels.map(\.name) }
        if let channelAudioInfo { return channelAudioInfo.names }
        if isAudioVivid { return meterNames }
        return layout.exportChannelNames
    }

    func meterLayout(for360RA: Bool) -> RenderLayout {
        for360RA ? mpegHLayout.playbackLayout : (isMPEGH ? layout : meterLayout)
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
            if self.isMPEGH {
                if self.mpegHEngine == .mpegh3ddc {
                    for session in self.decodedSessions where session.file == self.file && session.mpegHEngine == .mpegh3ddc {
                        session.setNativeObjects(muted: self.objectMonitor.muted, solo: self.objectMonitor.solo)
                    }
                    self.objectWillChange.send()
                }
                return
            }
            if self.isTrueHDAtmos {
                self.objectWillChange.send()
                self.updateTrueHDListeningControls()
                return
            }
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
        panel.allowedContentTypes = [.audio, .movie] + (["ec3", "eac3", "eb3", "ac4", "bwf", "bw64", "rf64", "mhas", "mpegh", "mhm", "av3a", "avs3a", "ts", "m2ts", "mts"] + TrueHDInput.rawExtensions).compactMap {
            UTType(filenameExtension: $0, conformingTo: .audio)
        }
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.prompt = "添加"
        if panel.runModal() == .OK { addFiles(panel.urls) }
    }

    func addFiles(_ urls: [URL]) {
        importFiles(urls)
    }

    func playAppleMusicFile(_ file: URL) async {
        let task = importFiles([file], playingAppleMusic: file.standardizedFileURL)
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    func appendCachedAppleMusicTrack(_ url: URL, relativeTo anchor: URL, after: Bool) async -> Bool {
        let url = url.standardizedFileURL
        guard files.contains(anchor) else { return false }
        if url == anchor { return true }
        if metadata[url] == nil {
            let info = await PlaybackMetadataReader.read(url, resources: resources)
            guard !Task.isCancelled, files.contains(anchor) else { return false }
            metadata[url] = info
            if artwork[url] == nil, let data = info.artworkData { artwork[url] = NSImage(data: data) }
        }
        guard !Task.isCancelled, let index = files.firstIndex(of: anchor) else { return false }
        if files.contains(url) {
            movePlaylistFile(url, to: anchor, afterTarget: after)
        } else {
            files.insert(url, at: index + (after ? 1 : 0))
            filesImported.send()
        }
        if let passthroughRenderer {
            queueNextPassthroughTrack(on: passthroughRenderer)
        }
        prepareNextTrack()
        return true
    }

    @discardableResult
    private func importFiles(_ urls: [URL], playingAppleMusic: URL? = nil) -> Task<Void, Never> {
        let importGeneration = playlistGeneration
        importsInFlight += 1
        isImporting = true
        return Task {
            defer { importsInFlight -= 1; isImporting = importsInFlight > 0 }
            let candidates = await Task.detached {
                var found: [URL] = []
                let extensions: Set<String> = ["m4a", "mp4", "mov", "ac4", "eac3", "ec3", "eb3", "ac3", "wav", "wave", "bwf", "bw64", "rf64", "flac", "aif", "aiff", "aifc", "mp3", "aac", "ogg", "oga", "opus", "caf", "wma", "ape", "wv", "av3a", "avs3a", "ts", "m2ts", "mts", "mhas", "mpegh", "mhm"]
                let supportedExtensions = extensions.union(TrueHDInput.rawExtensions)
                for url in urls {
                    if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                        if let items = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) {
                            while let item = items.nextObject() as? URL {
                                guard !PlaybackMetadataReader.isAnimatedArtwork(item) else { continue }
                                if supportedExtensions.contains(item.pathExtension.lowercased()) || PlaybackMetadataReader.hasMHASSync(item) || AudioVividDecoder.isCandidate(item) { found.append(item) }
                            }
                        }
                    } else if !PlaybackMetadataReader.isAnimatedArtwork(url), FileManager.default.fileExists(atPath: url.path),
                              supportedExtensions.contains(url.pathExtension.lowercased()) || PlaybackMetadataReader.hasMHASSync(url) || AudioVividDecoder.isCandidate(url) {
                        found.append(url)
                    }
                }
                return found.sorted { $0.path < $1.path }
            }.value
            guard !Task.isCancelled, playlistGeneration == importGeneration else { return }
            var known = Set(files.map(\.standardizedFileURL))
            let added = candidates.map(\.standardizedFileURL).filter { known.insert($0).inserted }
            files.append(contentsOf: added)
            let requests = added.map { url in
                let id = UUID()
                metadataRequests[url] = id
                return (url, id)
            }
            if let target = playingAppleMusic, known.contains(target) {
                appleMusicPlaybackFile = target
                if file != target || !playing { select(target) }
            } else if !playing, let first = added.first {
                select(first)
            }
            if !added.isEmpty { filesImported.send() }
            let metadataResources = resources
            let metadataTask = Task {
                await withTaskGroup(of: (URL, UUID, PlaybackTrackMetadata).self) { group in
                    var next = 0
                    for _ in 0..<min(4, requests.count) {
                        let (url, id) = requests[next]; next += 1
                        group.addTask { (url, id, await PlaybackMetadataReader.read(url, resources: metadataResources)) }
                    }
                    while let (url, id, info) = await group.next() {
                        if metadataRequests[url] == id, files.contains(url) {
                            metadata[url] = info
                            metadataRequests[url] = nil
                            if artwork[url] == nil, let data = info.artworkData { artwork[url] = NSImage(data: data) }
                            if file == url, info.duration > 0 { duration = info.duration }
                        }
                        if next < requests.count {
                            let (url, id) = requests[next]; next += 1
                            group.addTask { (url, id, await PlaybackMetadataReader.read(url, resources: metadataResources)) }
                        }
                    }
                }
            }
            if playingAppleMusic == nil { await metadataTask.value }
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
        let newSelection = url != file
        stop()
        if url != file {
            if isMPEGH { objectMonitor.clear() }
            discardDecodeSessions(keeping: [url])
        }
        clearTrueHDSpatialCapture()
        currentOutputOverride = nil
        mpegHSignalKind = .channels; file = url; elapsed = 0; duration = 0; muted = []; solo = []; outputMuted = []; outputSolo = []
        isADMBWF = ADMBWFInput.containsADM(url)
        isAudioVivid = !isADMBWF && (metadata[url]?.audioFormat == "Audio Vivid" || AudioVividDecoder.isCandidate(url))
        isMPEGH = !isADMBWF && !isAudioVivid && (metadata[url]?.audioFormat == "MPEG-H 3D" || PlaybackMetadataReader.hasMHASSync(url))
        isAC4 = !isADMBWF && !isMPEGH && !isAudioVivid && metadata[url]?.audioFormat == "AC-4"
        classifiedAudioFormat = metadata[url]?.audioFormat
        classifiedAudioTrackIndex = metadata[url]?.audioTrackIndex ?? 0
        ac4MinimalCompatibilityLevel = isAC4 ? metadata[url]?.ac4MinimalCompatibilityLevel : nil
        ac4PresentationLabels = isAC4 ? metadata[url]?.ac4PresentationLabels ?? [] : []
        ac4DialogueOutput = isAC4 ? metadata[url]?.ac4DialogueOutput : nil
        ac4ChannelLayout = metadata[url]?.ac4ChannelLayout
        channelAudioInfo = isAC4
            ? ac4ChannelInfo(for: ac4MinimalCompatibilityLevel, dialogueOutput: ac4DialogueOutput, nativeLayout: ac4ChannelLayout)
            : !isADMBWF && !isMPEGH && !isAudioVivid ? metadata[url]?.channelAudioInfo : nil
        vividInputInfo = isAudioVivid ? metadata[url]?.audioVividInfo : nil
        if isTrueHDCBI || isTrueHDBase {
            layout = Self.trueHDCBIDefaultLayout
        } else if isAudioVivid || isAC4 {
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
                let info = await PlaybackMetadataReader.read(url, resources: resources)
                guard metadataRequests[url] == requestID, files.contains(url) || file == url else { return }
                metadataRequests[url] = nil
                metadata[url] = info
                if artwork[url] == nil, let data = info.artworkData { artwork[url] = NSImage(data: data) }
                if file == url, info.duration > 0 { duration = info.duration }
            }
        }
        // Resolve the format and Audio Vivid source speakers before decoding.
        if duration <= 0, TrueHDInput.rawExtensions.contains(url.pathExtension.lowercased()) {
            Task {
                let seconds = await Task.detached(priority: .userInitiated) {
                    TrueHDInput.rawDuration(url)
                }.value
                if file == url, let seconds { duration = seconds }
            }
        }
        // The first-frame check runs independently from artwork/tag loading.
        classificationID = UUID()
        let request = classificationID
        let vividNeedsProbe = isAudioVivid && vividInputInfo == nil
        let needsProbe = vividNeedsProbe || isAC4 || (!isADMBWF && !isSpeakerOnly && metadata[url] == nil)
        let ac4PresentationIndex = ac4DecoderOptions.presentationIndex
        let metadataResources = resources
        isClassifyingInput = needsProbe
        if needsProbe {
            pendingClassifiedPlayback = autoplay ? (nil, initiallyPaused) : nil
            Task {
                let vivid = vividNeedsProbe ? await Task.detached(priority: .userInitiated) { AudioVividDecoder.inspect(url) }.value : nil
                let input = vividNeedsProbe ? nil : await Task.detached(priority: .userInitiated) {
                    PlaybackMetadataReader.audioInput(url, ac4PresentationIndex: ac4PresentationIndex, defaultPBDE: newSelection,
                                                      resources: metadataResources)
                }.value
                guard classificationID == request, file == url else { return }
                if newSelection, input?.ac4DialogueOutput != nil, ac4PresentationIndex != 0 {
                    // This probe already classified presentation 1.
                    isAC4 = false
                    ac4DecoderOptions.presentationIndex = 0
                }
                classifiedAudioFormat = input?.format ?? metadata[url]?.audioFormat
                classifiedAudioTrackIndex = input?.audioTrackIndex ?? metadata[url]?.audioTrackIndex ?? 0
                if vividNeedsProbe {
                    vividInputInfo = vivid
                    layout = availableSpeakerLayouts.max { $0.channels < $1.channels }!
                } else {
                    isAudioVivid = input?.format == "Audio Vivid"
                    isMPEGH = input?.format == "MPEG-H 3D"
                    isAC4 = input?.format == "AC-4"
                    ac4MinimalCompatibilityLevel = isAC4 ? input?.ac4MinimalCompatibilityLevel : nil
                    ac4PresentationLabels = input?.ac4PresentationLabels ?? []
                    ac4DialogueOutput = input?.ac4DialogueOutput
                    ac4ChannelLayout = input?.ac4ChannelLayout
                    channelAudioInfo = isAC4
                        ? ac4ChannelInfo(for: input?.ac4MinimalCompatibilityLevel, dialogueOutput: ac4DialogueOutput, nativeLayout: ac4ChannelLayout)
                        : !isMPEGH && !isAudioVivid ? input?.channels : nil
                    if isAudioVivid {
                        vividInputInfo = await Task.detached(priority: .userInitiated) { AudioVividDecoder.inspect(url) }.value
                        guard classificationID == request, file == url else { return }
                        layout = availableSpeakerLayouts.max { $0.channels < $1.channels }!
                    } else if isTrueHDCBI || isTrueHDBase {
                        layout = Self.trueHDCBIDefaultLayout
                    } else if isAC4 {
                        layout = availableSpeakerLayouts.max { $0.channels < $1.channels }!
                    }
                }
                isClassifyingInput = false
                levels = Array(repeating: 0, count: meterNames.count)
                clearPeaks()
                if isTrueHDAtmos { prewarmTrueHDDecoders(for: url) }
                let pending = pendingClassifiedPlayback
                pendingClassifiedPlayback = nil
                if let pending { play(from: pending.position, initiallyPaused: pending.paused) }
            }
        } else {
            if isTrueHDAtmos { prewarmTrueHDDecoders(for: url) }
            if autoplay { play(initiallyPaused: initiallyPaused) }
        }
    }

    @Published private(set) var pbdeCatalogue: PBDECatalogue?
    @Published private(set) var pbdeMuted: Set<String> = []
    @Published private(set) var pbdeSolo: PBDEStream?
    @Published private(set) var pbdeBedSolo: Set<String> = []
    private var pbdeFile: URL?

    func loadPBDECatalogue(for file: URL) async {
        if pbdeFile != file {
            pbdeFile = file
            pbdeCatalogue = nil
            pbdeWaveforms = [:]
            pbdeCompletedWaveforms = []
            pbdeMuted = []
            pbdeSolo = nil
            pbdeBedSolo = []
        }
        guard pbdeCatalogue == nil, let resources else { return }
        let catalogue = await Task.detached(priority: .utility) {
            try? PBDECatalogue.read(file: file, resources: resources)
        }.value
        guard !Task.isCancelled, self.file == file, pbdeFile == file else { return }
        pbdeCatalogue = catalogue
    }

    @Published private(set) var pbdeWaveforms: [String: PlaybackWaveformOverview] = [:]

    private var pbdeCompletedWaveforms: Set<String> = []

    func analyzePBDEStreams(file: URL, duration: Double) async {
        guard duration.isFinite, duration > 0, let resources else { return }
        await loadPBDECatalogue(for: file)
        guard let catalogue = pbdeCatalogue, !Task.isCancelled, self.file == file else { return }
        let sharedIDs = Set(catalogue.presentations.first?.members.filter { stream in
            catalogue.presentations.allSatisfy { $0.members.contains { $0.id == stream.id } }
        }.map(\.id) ?? [])
        await withTaskGroup(of: Void.self) { group in
            // Leave CPU capacity for playback and the active decoder.
            let limit = min(5, max(1, ProcessInfo.processInfo.activeProcessorCount - 3))
            var running = 0
            var scheduled = Set<String>()
            for presentation in catalogue.presentations where presentation.selectable {
                guard !Task.isCancelled, self.file == file, pbdeFile == file else { return }
                let independent = Set(presentation.members.map(\.id)).subtracting(sharedIDs)
                let ids = independent.subtracting(pbdeCompletedWaveforms).subtracting(scheduled)
                guard !ids.isEmpty else { continue }
                scheduled.formUnion(ids)
                if running == limit { await group.next() } else { running += 1 }
                guard !Task.isCancelled else { return }
                // A-JOC exports the shared bed alongside dialogue. Use the
                // source-ID path even when there is only one independent stream.
                let dialogueOnly = !self.isAC4AJOC && independent.count == 1
                group.addTask(priority: .background) {
                    await self.analyzePresentation(presentation, file: file, resources: resources,
                        duration: duration, ids: ids, dialogueOnly: dialogueOnly)
                }
            }
        }
    }

    private func analyzePresentation(_ presentation: PBDECatalogue.Presentation, file: URL, resources: URL,
                                     duration: Double, ids: Set<String>, dialogueOnly: Bool) async {
        do {
            // All objects in a single dialogue stream share its envelope.
            // Multiple independent streams require the window decoder's source IDs.
            if dialogueOnly, let id = ids.first {
                try await PlaybackWaveformOverview.scanDialogue(file: file, resources: resources,
                    presentation: presentation.index, duration: duration, id: id) { preview in
                    guard !Task.isCancelled, self.file == file, self.pbdeFile == file else { return }
                    self.pbdeWaveforms[id] = preview
                }
                if !Task.isCancelled, self.file == file, pbdeFile == file {
                    pbdeCompletedWaveforms.insert(id)
                }
                return
            }
            let source = ADMVisualizationSession(file: file, renderer: .dolbyAJOC, resources: resources,
                sourceDuration: duration, ac4AJOC: true, ac4PresentationIndex: presentation.index,
                qualityOfService: .background)
            defer { source.cancel() }
            source.requestPlayback(until: duration + 1)
            var previous: Int64 = 0
            while !Task.isCancelled {
                let snapshot = source.snapshot(at: 0)
                if let error = snapshot.error { logPlayback(error); break }
                let frames = source.audio.snapshot.frames
                if frames > previous || snapshot.finished, let overview = try await WaveformAnalyzer.shared.analyzeDecoded(source, duration: duration) {
                    guard !Task.isCancelled, self.file == file, pbdeFile == file else { return }
                    var streams: [String: PlaybackWaveformOverview] = [:]
                    for (index, id) in source.waveformStreamIDs.enumerated()
                        where ids.contains(id) && overview.peaks.indices.contains(index) {
                        let peaks = streams[id]?.peaks.first
                        let channel = overview.peaks[index]
                        let combined = peaks.map { zip($0, channel).map { max($0.0, $0.1) } } ?? channel
                        streams[id] = PlaybackWaveformOverview(names: [id], peaks: [combined], duration: duration)
                    }
                    pbdeWaveforms.merge(streams, uniquingKeysWith: { _, latest in latest })
                    previous = frames
                    if snapshot.finished { pbdeCompletedWaveforms.formUnion(streams.keys) }
                }
                if snapshot.finished { break }
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch is CancellationError { return }
        catch { logPlayback("独立流波形加载失败 · " + error.localizedDescription) }
    }

    func selectPBDEPresentation(_ index: Int) {
        guard index != activeAC4PresentationIndex,
              let target = pbdeCatalogue?.presentations.first(where: { $0.index == index && $0.selectable })
        else { return }
        if let pbdeSolo, !target.members.contains(pbdeSolo) {
            self.pbdeSolo = nil
        }
        ac4DecoderOptions.presentationIndex = index
    }

    func togglePBDEBed(_ key: String, solo: Bool) {
        if solo {
            if pbdeBedSolo.remove(key) == nil {
                pbdeSolo = nil
                pbdeMuted.remove(key)
                pbdeBedSolo.insert(key)
            }
        } else if pbdeMuted.remove(key) == nil {
            pbdeMuted.insert(key)
            pbdeBedSolo.remove(key)
        }
        refreshObjects(at: elapsed)
    }

    func togglePBDEStream(_ stream: PBDEStream, solo: Bool) {
        if solo {
            if pbdeSolo == stream {
                pbdeSolo = nil
            } else {
                let available = pbdeCatalogue?.presentations.filter { $0.selectable && $0.members.contains(stream) } ?? []
                guard let target = available.first(where: { $0.index == activeAC4PresentationIndex }) ?? available.first else { return }
                pbdeMuted.remove(stream.id)
                pbdeBedSolo.removeAll()
                pbdeSolo = stream
                if target.index != activeAC4PresentationIndex {
                    ac4DecoderOptions.presentationIndex = target.index
                    return
                }
            }
        } else if pbdeMuted.contains(stream.id) {
            pbdeMuted.remove(stream.id)
        } else {
            pbdeMuted.insert(stream.id)
            if pbdeSolo == stream { pbdeSolo = nil }
        }
        refreshObjects(at: elapsed)
    }

    private func applyPBDEControls(beds: [ADMObjectPosition], objects: [ADMObjectPosition]) {
        guard ac4PresentationRoute == .objectDialoguePresentation, pbdeFile == file,
              let presentation = pbdeCatalogue?.presentations.first(where: { $0.index == activeAC4PresentationIndex }) else { return }
        let effectiveSolo = pbdeSolo.flatMap { presentation.members.contains($0) ? $0 : nil }
        var muted: Set<String> = []
        var solo: Set<String> = []
        let bedIDs = Set(beds.map { $0.id })
        let sharedBed = presentation.members.first { $0.role == "music_and_effects" }
        for row in beds + objects {
            let stream = bedIDs.contains(row.id) ? sharedBed :
                presentation.members.first { $0.label == row.sourceStream } ??
                (row.sourceStream == nil ? sharedBed : nil)
            guard let stream else { continue }
            let bedKey = stream.id + "/" + row.name
            let isBed = bedIDs.contains(row.id)
            if pbdeMuted.contains(stream.id) || (isBed && pbdeMuted.contains(bedKey)) { muted.insert(row.id) }
            if effectiveSolo == stream || (isBed && pbdeBedSolo.contains(bedKey)) { solo.insert(row.id) }
        }
        if effectiveSolo != nil, solo.isEmpty {
            // The newly selected stream may not have published its first object yet.
            muted.formUnion((beds + objects).map(\.id))
        }
        if objectMonitor.muted != muted { objectMonitor.muted = muted }
        if objectMonitor.solo != solo { objectMonitor.solo = solo }
    }

    private func classifyAC4Presentation(restartingPlayback: Bool, position: Double, paused: Bool) {
        guard let file else { return }
        classificationID = UUID()
        let request = classificationID
        let index = ac4DecoderOptions.presentationIndex
        let metadataResources = resources
        isClassifyingInput = true
        cancelObjectSessions(preservingRows: ac4PresentationRoute == .objectDialoguePresentation)
        Task {
            let input = await Task.detached(priority: .userInitiated) {
                PlaybackMetadataReader.audioInput(file, ac4PresentationIndex: index, resources: metadataResources)
            }.value
            guard classificationID == request, self.file == file else { return }
            ac4MinimalCompatibilityLevel = input.ac4MinimalCompatibilityLevel
            classifiedAudioFormat = input.format ?? metadata[file]?.audioFormat
            ac4PresentationLabels = input.ac4PresentationLabels
            ac4DialogueOutput = input.ac4DialogueOutput
            ac4ChannelLayout = input.ac4ChannelLayout
            channelAudioInfo = ac4ChannelInfo(for: input.ac4MinimalCompatibilityLevel, dialogueOutput: ac4DialogueOutput, nativeLayout: ac4ChannelLayout)
            if isAC4IMS || isAC4ChannelBased { layout = availableSpeakerLayouts.max { $0.channels < $1.channels }! }
            isClassifyingInput = false
            let pending = pendingClassifiedPlayback
            pendingClassifiedPlayback = nil
            if restartingPlayback {
                play(from: position, initiallyPaused: paused, preservingObjects: ac4PresentationRoute == .objectDialoguePresentation)
            } else if let pending {
                play(from: pending.position, initiallyPaused: pending.paused)
            }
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
        downloadedLyrics[url] = nil
        catalogAnimatedArtwork[url] = nil
        portraitArtwork[url] = nil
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
            classifiedAudioFormat = nil
            isAC4 = false
            ac4PresentationLabels = []
            ac4DialogueOutput = nil
            ac4MinimalCompatibilityLevel = nil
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
        clearTrueHDSpatialCapture()
        cancelDecodedSessions()
        cancelObjectSessions()
        files = []
        metadata = [:]
        artwork = [:]
        downloadedLyrics = [:]
        catalogAnimatedArtwork = [:]
        portraitArtwork = [:]
        metadataRequests = [:]
        file = nil
        isADMBWF = false
        isMPEGH = false
        isAudioVivid = false
        classifiedAudioFormat = nil
        isAC4 = false
        ac4PresentationLabels = []
        ac4DialogueOutput = nil
        ac4MinimalCompatibilityLevel = nil
        channelAudioInfo = nil
        classificationID = UUID(); isClassifyingInput = false
        admBedChannels = []
        admHasSolo = false
        levels = Array(repeating: 0, count: meterNames.count)
        clearPeaks()
        duration = 0
        elapsed = 0
        startupTimings = [:]
        status = "导入歌曲，选择声床布局后播放。"
    }

    func title(for url: URL) -> String {
        metadata[url]?.title ?? bufferingTitle ?? url.deletingPathExtension().lastPathComponent
    }

    /// 把下载器已拿到的封面直接挂到音频文件上。
    /// 已下载过的老文件可能没有内嵌封面，这条路径保证播放条一定有图。
    func setArtwork(_ image: NSImage, for url: URL) {
        artwork[url.standardizedFileURL] = image
    }

    struct PortraitArtwork {
        let poster: URL?
        let video: URL?
    }
    @Published var portraitArtwork: [URL: PortraitArtwork] = [:]
    @Published private var catalogAnimatedArtwork: [URL: URL] = [:]

    func setAnimatedArtwork(_ motionURL: URL, for file: URL) {
        let key = file.standardizedFileURL
        if catalogAnimatedArtwork[key] != motionURL { catalogAnimatedArtwork[key] = motionURL }
    }

    func animatedArtwork(for file: URL) -> URL? {
        metadata[file]?.animatedArtworkURL ?? catalogAnimatedArtwork[file.standardizedFileURL]
    }

    // MARK: - 下载器播放缓冲占位

    /// 下载器点播时先落一个占位，让播放条立刻显示曲目信息与封面，
    /// 进度条则充当缓冲指示器，直到真实文件接管。
    @Published private(set) var bufferingTitle: String?
    @Published private(set) var bufferingArtist: String?
    @Published private(set) var bufferingAlbum: String?
    /// 0...1；nil 表示进度未知，用不确定态展示。
    @Published private(set) var bufferingProgress: Double?
    @Published private(set) var bufferingMessage: String?
    @Published var appleMusicLyricsErrorFile: URL?
    /// 缓冲期间播放条要展示的封面。独立字段，不依赖 artwork 字典的键。
    @Published private(set) var bufferingArtwork: NSImage?
    var isBufferingTrack: Bool { bufferingTitle != nil }

    private var bufferingArtworkTask: Task<Void, Never>?

    /// 登记一个正在下载的曲目，让播放条立刻显示信息与封面。
    func beginBuffering(title: String, artist: String?, album: String?,
                        artworkURL: URL?) {
        bufferingTitle = title
        bufferingArtist = artist
        bufferingAlbum = album
        bufferingProgress = nil
        status = "正在获取音源：\(title)"

        bufferingArtworkTask?.cancel()
        bufferingArtwork = artworkURL.flatMap { AlbumArtworkCache.image(for: $0) }
        guard bufferingArtwork == nil, let artworkURL else { return }
        bufferingArtworkTask = Task { [weak self] in
            guard let image = await AlbumArtworkCache.load(artworkURL), !Task.isCancelled,
                  let self, self.bufferingTitle == title else { return }
            self.bufferingArtwork = image
        }
    }

    func updateBufferingProgress(_ value: Double?, message: String?) {
        bufferingProgress = value.map { min(max($0, 0), 1) }
        bufferingMessage = message
    }

    func endBuffering() {
        bufferingArtworkTask?.cancel()
        bufferingArtworkTask = nil
        bufferingTitle = nil
        bufferingArtist = nil
        bufferingAlbum = nil
        bufferingProgress = nil
        bufferingArtwork = nil
        bufferingMessage = nil
    }

    /// Prepare only the decoder state required by monitor-video export.
    /// Export must not start the PCM playback pipeline or advance the song.
    @MainActor
    func prepareMonitorExportSource(_ url: URL) async throws {
        if file != url {
            select(url, autoplay: false)
        }
        for _ in 0..<200 {
            try Task.checkCancellation()
            if !isClassifyingInput { break }
            try await Task.sleep(for: .milliseconds(25))
        }
        guard !isClassifyingInput else {
            throw NSError(domain: "MonitorVideoExport", code: -11,
                          userInfo: [NSLocalizedDescriptionKey: "等待音频格式识别超时"])
        }
        if isAudioVivid {
            if currentVividSession() == nil { _ = decodedSession(for: url) }
            return
        }
        if isMPEGH || isChannelAudio || isTrueHDInput { return }
        guard let preparedSession = objectSession(for: url) else {
            throw NSError(domain: "MonitorVideoExport", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "无法准备监视器 Object 解码会话"])
        }
        // `objectSession(for:)` caches the decoder but does not make it the
        // active playback session when the song is paused. Export needs an
        // explicit session reference because it must work without playback.
        objectSession = preparedSession
        monitorExportSession = preparedSession
        // `select(..., autoplay: false)` intentionally avoids starting audio,
        // but it also clears the normal playback provider. Keep the monitor
        // usable and render a deterministic paused frame until playback starts
        // again or the exporter installs its own frame provider.
        objectMonitor.frameProvider = { [weak self] in
            guard let self, let session = self.objectSession else { return [] }
            let snapshot = session.snapshot(at: max(0, self.elapsed))
            return self.objectMonitor.applyingControls(snapshot.positions)
        }
        objectMonitor.updateLevels(objectMonitor.frameProvider?() ?? [])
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
            for index in state.peaks.indices { state.peaks[index] *= 0.7 }
            for index in state.outputPeaks.indices { state.outputPeaks[index] *= 0.7 }
            return result
        }
        #if BINAURAL_APP
        if finished { finished = state.lock.withLock { !state.binauralPending } }
        #endif
        var outputs = speakerOutputs, deviceAlarms = speakerAlarms
        if inputFormat == "E-AC-3 JOC" {
            let at = objectPlaybackStart + Double(frames) / max(sampleRate, 1)
            peaks = decodedDolbyMeterLevels(at: at)
        } else if isTrueHDAtmos && monitoringCore {
            let at = objectPlaybackStart + Double(frames) / max(sampleRate, 1)
            peaks = meterWaveformSession?.peakLevels(endingAt: at, windowDuration: SpatialAudioRefresh.interval)
                ?? Array(repeating: 0, count: meterNames.count)
        } else if !isAC4AJOC, let session = objectSession {
            let at = objectPlaybackStart + Double(frames) / max(sampleRate, 1)
            let mapped = layoutChannelLevels(at: at, session: session)
            let count = max(meterNames.count, 1)
            peaks = mapped.count > count
                ? Array(mapped.prefix(count))
                : mapped + Array(repeating: Float(0), count: count - mapped.count)
        } else if isAudioVivid { peaks = Array(peaks.prefix(meterNames.count)) }
        if let objectPCM {
            objectPCM.lock.withLock {
                if isADMBWF || audioOutput == .admBWF { outputs = objectPCM.outputPeaks; deviceAlarms = objectPCM.outputAlarms }
                // 这里不再用 objectPCM.peaks 覆盖 peaks。
                //
                // 那是对象的源通道峰值，既没有层增益 1/√(n/2)，也不含声像
                // 分摊与扬声器求和。覆盖上去会让电平表显示「素材电平」
                // 而不是「扬声器收到的电平」——实测同一素材对象源 −4.00 dBFS，
                // 补上层增益后是 −12.75，DRP 渲染到 9.1.6 的 L 是 −17.14。
                // 布局电平由上面的 layoutChannelLevels 提供，已含层增益。
                objectPCM.outputPeaks = objectPCM.outputPeaks.map { $0 * 0.7 }
                objectPCM.peaks = objectPCM.peaks.map { $0 * 0.7 }
            }
        }
        applyMeterLevels(peaks: peaks, outputs: outputs, deviceAlarms: deviceAlarms)
        return (frames, finished)
    }

    /// 把一组峰值写进电平表，并推进峰值保持（白色上限条）。
    /// 引擎路径与直通路径共用：直通不跑引擎，若不显式调用这里，
    /// levels 会更新但 heldPeaks 永远不动，白色条就不会出现。
    private func applyMeterLevels(peaks: [Float], outputs: [Float], deviceAlarms: Set<Int>) {
        if levels != peaks { levels = peaks }
        if outputLevels != outputs { outputLevels = outputs }
        if outputAlarms != deviceAlarms { outputAlarms = deviceAlarms }
        var nextPeaks = heldPeaks, nextAlarms = alarms, nextOutputPeaks = outputHeldPeaks
        for (index, peak) in peaks.enumerated() where nextPeaks.indices.contains(index) {
            nextPeaks[index] = decayedPeak(nextPeaks[index], signal: peak)
            if peak >= 1 { nextAlarms.insert(index) }
        }
        for (index, peak) in outputs.enumerated() where nextOutputPeaks.indices.contains(index) {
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
        // 电平表的 M/S 属于扬声器布局渲染：点它就切回该模式。
        // 从直通切回时需要重建引擎，由 switchOutput 统一处理。
        if !isADMObjectInput, audioOutput != .speakerLayout {
            switchOutput(to: .speakerLayout)
        }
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

    private func discardDecodeSessions(keeping urls: Set<URL>) {
        if decodedSessions.contains(where: { !urls.contains($0.file) }) {
            decodedSessions.filter { !urls.contains($0.file) }.forEach { $0.cancel() }
            decodedSessions.removeAll { !urls.contains($0.file) }
        }
        if objectSessions.contains(where: { !urls.contains($0.file) }) {
            objectSessions.filter { !urls.contains($0.file) }.forEach { $0.cancel() }
            objectSessions.removeAll { !urls.contains($0.file) }
        }
    }

    func cancelDecodedSessions() {
        if let meterDecodeSession,
           !decodedSessions.contains(where: { $0 === meterDecodeSession }) {
            meterDecodeSession.cancel()
        }
        decodedSessions.forEach { $0.cancel() }
        decodedSessions = []
        meterDecodeSession = nil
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

    private func decodedSession(for url: URL, at seconds: Double = 0,
                                using requestedDecoder: RenderEngine? = nil,
                                preparationSeconds: Double? = nil) -> PlaybackDecodeSession? {
        let format = url == file ? inputFormat : metadata[url]?.audioFormat
        let trueHDCBI = format == TrueHDInput.cbiFormat
        let trueHDAtmos = format == TrueHDInput.atmosFormat || trueHDCBI
        let audioTrackIndex = url == file ? classifiedAudioTrackIndex : metadata[url]?.audioTrackIndex ?? 0
        let selectedDecoder = (trueHDAtmos || format == RenderEngine.dolbyTrueHD.title) ? .dolbyTrueHD : (requestedDecoder ?? decoder)
        let isRA = (url == file && isMPEGH) || metadata[url]?.audioFormat == "MPEG-H 3D" || PlaybackMetadataReader.hasMHASSync(url)
        let isVivid = (url == file && isAudioVivid) || metadata[url]?.audioFormat == "Audio Vivid" || AudioVividDecoder.isCandidate(url)
        let isAC4 = (url == file && self.isAC4) || metadata[url]?.audioFormat == "AC-4"
        let ac4Level = url == file ? ac4MinimalCompatibilityLevel : metadata[url]?.ac4MinimalCompatibilityLevel
        let dialogueOutput = url == file ? ac4DialogueOutput : metadata[url]?.ac4DialogueOutput
        let nativeLayout = url == file ? ac4ChannelLayout : metadata[url]?.ac4ChannelLayout
        let presentationIndex = isAC4 && url == file ? activeAC4PresentationIndex : 0
        let ac4Route = AC4PresentationRoute(minimalCompatibilityLevel: ac4Level, hasDialogue: dialogueOutput != nil)
        let isAC4IMS = isAC4 && ac4Route == .immersiveStereo
        let ac4Output = isAC4
            ? (ac4Route.supportsAJOCAudio ? (availableSpeakerLayouts.contains(layout) ? layout.name : "9.1.6")
               : dialogueOutput ?? AC4PresentationRoute.channelOutput(for: ac4Level, nativeLayout: nativeLayout)?.config)
            : nil
        guard !isAC4 || isAC4IMS || ac4Output != nil else { return nil }
        let isJOC = (url == file ? inputFormat : metadata[url]?.audioFormat) == "E-AC-3 JOC"
        let channels = isAC4
            ? ac4ChannelInfo(for: ac4Level, dialogueOutput: dialogueOutput, nativeLayout: nativeLayout)
            : !isJOC && selectedDecoder != .dolbyTrueHD && !isRA && !isVivid && !ADMBWFInput.containsADM(url)
                ? (url == file ? channelAudioInfo : metadata[url]?.channelAudioInfo) : nil
        let target: RenderLayout
        if isVivid {
            let info = url == file ? vividInputInfo : metadata[url]?.audioVividInfo
            let available: [RenderLayout] = info?.playbackLayouts ?? RenderLayout.supported
            target = available.contains(layout) ? layout : available.max { $0.channels < $1.channels }!
        } else {
            let spatialLayout = url != file && (trueHDCBI || (selectedDecoder == .dolbyTrueHD && !trueHDAtmos))
                ? Self.trueHDCBIDefaultLayout
                : (url == file ? layout : atmosLayout)
            target = channels?.layout ?? (isRA ? mpegHLayout.playbackLayout : spatialLayout)
        }
        let speakerRenderer: AC4SpeakerRenderer = isAC4 && ac4Route.supportsAJOCAudio &&
            ac4Output == "9.1.6" && target.name == "9.1.6" ? ac4SpeakerRenderer : .dolbyAC4
        let supportsRange = speakerRenderer == .ajoctest || (!trueHDAtmos && !isRA && !isVivid &&
            channels == nil && !isAC4 && selectedDecoder == .dolbyReferencePlayer)
        if let cached = decodedSessions.reversed().first(where: {
            guard $0.file == url, (isRA || isVivid || channels != nil || $0.decoder == selectedDecoder), $0.layout == target,
                  $0.isAC4IMS == isAC4IMS,
                  $0.ac4OutputConfig == ac4Output, $0.trueHDAtmos == trueHDAtmos,
                  $0.ac4SpeakerRenderer == speakerRenderer,
                  $0.ac4PresentationIndex == presentationIndex,
                  $0.channelAudioInfo == channels, $0.audioTrackIndex == audioTrackIndex,
                  (!isRA || $0.mpegHEngine == mpegHEngine), $0.mpegHLayout == (isRA ? mpegHLayout : nil), $0.isAudioVivid == isVivid,
                  !$0.isCancelled else { return false }
            let snapshot = $0.snapshot
            guard snapshot.error == nil else { return false }
            return !supportsRange || ($0.startSeconds == seconds && !snapshot.finished) ||
                (snapshot.rate > 0 && Double(snapshot.origin) / snapshot.rate <= seconds &&
                    Double(snapshot.frames) / snapshot.rate > seconds)
        }) {
            cached.requestPlayback(until: seconds + (preparationSeconds ?? pcmPlaybackLookahead))
            return cached
        }
        guard let resources else { return nil }
        let onLog: (@Sendable (String, OutputLogLevel) -> Void)?
        let log = outputLog
        let module = isAC4 ? "AC-4 播放" : isVivid ? "Audio Vivid 播放" : channels != nil ? "普通音频播放" : "空间音频播放"
        onLog = { [weak log] message, level in
            Task { @MainActor in
                log?.append(message, module: "\(module) · \(url.lastPathComponent)", level: level)
            }
        }
        let session = PlaybackDecodeSession(file: url, decoder: selectedDecoder, layout: target,
                                            duration: metadata[url]?.duration ?? (file == url ? duration : 0), resources: resources,
                                            startSeconds: supportsRange ? seconds : 0,
                                            mpegHLayout: isRA ? mpegHLayout : nil, mpegHEngine: mpegHEngine, isAudioVivid: isVivid,
                                            rawAudioVividSource: isVivid && ((url == file ? vividInputInfo : metadata[url]?.audioVividInfo)?.objectCount ?? 0) > 0,
                                            isAC4IMS: isAC4IMS,
                                            ac4OutputConfig: ac4Output,
                                            ac4SpeakerRenderer: speakerRenderer,
                                            ac4PresentationIndex: presentationIndex,
                                            channelAudioInfo: channels, trueHDAtmos: trueHDAtmos, audioTrackIndex: audioTrackIndex,
                                            qualityOfService: preparationSeconds == nil ? .userInitiated : .utility,
                                            onLog: onLog)
        session.requestPlayback(until: seconds + (preparationSeconds ?? pcmPlaybackLookahead))
        decodedSessions.append(session)
        return session
    }

    func prepareTrueHDMeterWaveforms() async {
        guard isTrueHDInput, let file, let session = decodedSession(for: file, at: elapsed) else { return }
        let track = classifiedAudioTrackIndex
        guard duration <= 0 else { return }
        // Raw TrueHD can lack a duration in its probe data. Extend demand in
        // small steps while resolving the end of the stream.
        var requested = 15.0
        session.requestWaveform(until: requested)
        while !Task.isCancelled {
            let snapshot = session.snapshot
            if snapshot.error != nil { return }
            if snapshot.finished {
                if self.file == file, classifiedAudioTrackIndex == track, duration <= 0, snapshot.rate > 0 {
                    duration = Double(snapshot.frames) / snapshot.rate
                }
                return
            }
            if snapshot.rate > 0, Double(snapshot.frames) / snapshot.rate >= requested {
                requested += 2
                session.requestWaveform(until: requested)
            }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        }
    }

    var meterWaveformSession: PlaybackDecodeSession? {
        if (inputFormat == "E-AC-3 JOC" || isAC4AJOC), let meterDecodeSession { return meterDecodeSession }
        if isTrueHDInput {
            return decodedSessions.last {
                $0.file == file && $0.decoder == .dolbyTrueHD && $0.layout == meterLayout &&
                    $0.audioTrackIndex == classifiedAudioTrackIndex && $0.snapshot.error == nil
            }
        }
        return decodedSessions.last {
            $0.file == file && $0.snapshot.error == nil &&
                (!isAC4 || $0.ac4PresentationIndex == activeAC4PresentationIndex)
        }
    }

    private func releaseMeterDecodeSession(keeping session: PlaybackDecodeSession? = nil) {
        guard let existing = meterDecodeSession, existing !== session,
              !decodedSessions.contains(where: { $0 === existing }) else { return }
        existing.cancel()
    }

    private func configureDolbyMeterSession(for url: URL, at seconds: Double,
                                            reusing playbackSession: PlaybackDecodeSession? = nil) {
        guard inputFormat == "E-AC-3 JOC" else {
            let session = isAC4AJOC ? playbackSession : nil
            releaseMeterDecodeSession(keeping: session)
            meterDecodeSession = session
            return
        }
        let session: PlaybackDecodeSession?
        if let playbackSession,
           playbackSession.decoder == .dolbyReferencePlayer,
           playbackSession.layout == meterLayout {
            session = playbackSession
        } else if let current = meterDecodeSession,
                  current.file == url,
                  current.layout == meterLayout,
                  current.snapshot.error == nil,
                  current.snapshot.rate > 0,
                  Double(current.snapshot.origin) / current.snapshot.rate <= seconds,
                  Double(current.snapshot.frames) / current.snapshot.rate > seconds {
            session = current
        } else {
            session = decodedSession(for: url, at: seconds, using: .dolbyReferencePlayer)
        }
        releaseMeterDecodeSession(keeping: session)
        meterDecodeSession = session
        session?.requestPlayback(until: seconds + max(15, pcmPlaybackLookahead))
    }

    private func decodedDolbyMeterLevels(at seconds: Double) -> [Float] {
        let count = max(meterNames.count, 1)
        guard let session = meterDecodeSession,
              let levels = session.peakLevels(endingAt: seconds, windowDuration: SpatialAudioRefresh.interval) else {
            return Array(repeating: 0, count: count)
        }
        let levelsByName = Dictionary(uniqueKeysWithValues: zip(session.layout.exportChannelNames, levels))
        return meterNames.map { levelsByName[$0] ?? 0 }
    }

    private var nextTrackForPreparation: URL? {
        guard playing, !paused, !isDecoding, !objectMonitor.isPreparingSeek,
              let file, let index = files.firstIndex(of: file), index + 1 < files.count else { return nil }
        let next = files[index + 1]
        let musicCache: (URL) -> Bool = { url in
            url.pathComponents.contains { $0.hasPrefix("SpatialAudioTools-Playback-") }
        }
        guard (musicCache(file) && musicCache(next)) ||
                (duration > 10 && duration - elapsed <= 10) else { return nil }
        if let passthroughRenderer {
            guard passthroughRenderer.isPlaying else { return nil }
        } else {
            guard let pcm, sampleRate > 0,
                  pcm.availableFrames >= Int(sampleRate * 0.5) ||
                    pcm.lock.withLock({ pcm.ended }) else { return nil }
        }
        return next
    }

    private func prepareNextTrack() {
        guard let file, let next = nextTrackForPreparation else { return }
        discardDecodeSessions(keeping: [file, next])
        let preparationSeconds = 5.0
        if metadata[next]?.audioFormat == "Audio Vivid" || AudioVividDecoder.isCandidate(next) {
            if metadata[next]?.audioVividInfo != nil,
               !decodedSessions.contains(where: { $0.file == next && $0.isAudioVivid }) { _ = decodedSession(for: next, preparationSeconds: preparationSeconds) }
            return
        }
        if metadata[next]?.audioFormat == "MPEG-H 3D" || PlaybackMetadataReader.hasMHASSync(next) {
            if !decodedSessions.contains(where: { $0.file == next && $0.mpegHLayout == mpegHLayout && $0.mpegHEngine == mpegHEngine }) { _ = decodedSession(for: next, preparationSeconds: preparationSeconds) }
            return
        }
        if metadata[next]?.audioFormat == "AC-4" {
            if AC4PresentationRoute(minimalCompatibilityLevel: metadata[next]?.ac4MinimalCompatibilityLevel,
                                    hasDialogue: metadata[next]?.ac4DialogueOutput != nil).supportsAJOCAudio {
                if !objectSessions.contains(where: { $0.file == next }) {
                    _ = objectSession(for: next, preparationSeconds: preparationSeconds)
                }
            } else if !decodedSessions.contains(where: { $0.file == next }) {
                _ = decodedSession(for: next, preparationSeconds: preparationSeconds)
            }
            return
        }
        guard metadata[next] != nil else {
            // Resolve an unscanned next track before it becomes current, so
            // ordinary PCM never enters an object decoder during lookahead.
            if metadataRequests[next] == nil {
                let request = UUID()
                metadataRequests[next] = request
                Task {
                    let info = await PlaybackMetadataReader.read(next, resources: resources)
                    guard metadataRequests[next] == request, files.contains(next) else { return }
                    metadataRequests[next] = nil
                    metadata[next] = info
                    if let data = info.artworkData { artwork[next] = NSImage(data: data) }
                    if file == next { duration = info.duration }
                }
            }
            return
        }
        if metadata[next]?.audioFormat == "ALAC", metadata[next]?.audioTrackIndex == 0,
           passthroughSourceURL(next) { return }
        if metadata[next]?.audioFormat == "E-AC-3 JOC" {
            // Selecting a new track clears the per-track override. Prepare
            // PCM only when the next track will actually use a PCM output.
            guard preferredAudioOutput != .atmosPassthrough else { return }
            if !decodedSessions.contains(where: { $0.file == next && $0.decoder == decoder && $0.layout == atmosLayout }) {
                _ = decodedSession(for: next, preparationSeconds: preparationSeconds)
            }
            if !objectSessions.contains(where: { $0.file == next && $0.renderer == objectRenderer }) {
                _ = objectSession(for: next, preparationSeconds: preparationSeconds)
            }
            return
        }
        if metadata[next]?.audioFormat == TrueHDInput.atmosFormat {
            if !decodedSessions.contains(where: { $0.file == next && $0.layout == atmosLayout }) { _ = decodedSession(for: next, preparationSeconds: preparationSeconds) }
            return
        }
        if metadata[next]?.channelAudioInfo != nil, !ADMBWFInput.containsADM(next) {
            if !decodedSessions.contains(where: { $0.file == next && $0.channelAudioInfo != nil }) { _ = decodedSession(for: next, preparationSeconds: preparationSeconds) }
            return
        }
        if !objectSessions.contains(where: { $0.file == next && $0.renderer == objectRenderer }) {
            _ = objectSession(for: next, preparationSeconds: preparationSeconds)
        }
        // A failed speculative decode is retried on explicit playback, never on
        // every meter tick. It must not disturb the current song.
        guard !decodedSessions.contains(where: { $0.file == next && $0.decoder == decoder && $0.layout == layout }) else { return }
        if !ADMBWFInput.containsADM(next) { _ = decodedSession(for: next, preparationSeconds: preparationSeconds) }
    }

    private func objectSession(for url: URL, at seconds: Double = 0,
                               preparationSeconds: Double? = nil) -> ADMVisualizationSession? {
        let ac4Level = url == file ? ac4MinimalCompatibilityLevel : metadata[url]?.ac4MinimalCompatibilityLevel
        let dialogue = url == file ? ac4DialogueOutput : metadata[url]?.ac4DialogueOutput
        let route = AC4PresentationRoute(minimalCompatibilityLevel: ac4Level, hasDialogue: dialogue != nil)
        let ac4AJOC = route.supportsAJOCAudio
        let eac3JOC = (url == file ? inputFormat : metadata[url]?.audioFormat) == "E-AC-3 JOC"
        let eb3JOC = eac3JOC && url.pathExtension.lowercased() == "eb3"
        let selectedRenderer: ADMVisualizationEngine = ac4AJOC ? .dolbyAJOC : .dolby
        let presentation = ac4AJOC && url == file ? activeAC4PresentationIndex : 0
        let lookahead = eb3JOC ? ADMVisualizationSession.priorityDuration : 20
        if let cached = objectSessions.reversed().first(where: {
            guard $0.file == url, $0.renderer == selectedRenderer,
                  $0.ac4PresentationIndex == presentation, !$0.isCancelled else { return false }
            let snapshot = $0.snapshot(at: seconds)
            guard snapshot.error == nil else { return false }
            if !eb3JOC && !ac4AJOC && (selectedRenderer != .dolby || isADMObjectInput) { return true }
            let audio = $0.audio.snapshot
            if !snapshot.finished && $0.startSeconds == seconds && audio.rate == 0 { return true }
            return audio.rate > 0 && Double(audio.origin) / audio.rate <= seconds &&
                Double(audio.frames) / audio.rate > seconds
        }) {
            cached.requestPlayback(until: seconds + (preparationSeconds ?? lookahead))
            return cached
        }
        guard let resources else { return nil }
        let priorityDuration = ADMVisualizationSession.priorityDuration
        logPlayback("对象解码 · \(selectedRenderer.rawValue) · \(url.lastPathComponent)")
        let session = ADMVisualizationSession(file: url, renderer: selectedRenderer, resources: resources,
                                             priorityUntil: priorityDuration,
                                             sourceDuration: metadata[url]?.duration ?? (file == url ? duration : 0),
                                             researchCompatibility: dolbyResearchCompatibility,
                                             startSeconds: (eb3JOC || ac4AJOC || (selectedRenderer == .dolby && !isADMObjectInput)) ? seconds : 0,
                                             ac4AJOC: ac4AJOC,
                                             jocOrdinal: eac3JOC ? (url == file ? classifiedAudioTrackIndex : metadata[url]?.audioTrackIndex ?? 0) : 0,
                                             forceForgeADM: eb3JOC,
                                             allowsForgeADMOnFailure: eac3JOC,
                                             ac4PresentationIndex: presentation,
                                             qualityOfService: preparationSeconds == nil ? .userInitiated : .utility)
        session.requestPlayback(until: seconds + (preparationSeconds ?? lookahead))
        objectSessions.append(session)
        return session
    }

    private func monitorObjectFrame(_ positions: [ADMObjectPosition]) -> [ADMObjectPosition] {
        guard isAC4MultiPresentation, pbdeFile == file,
              let presentations = pbdeCatalogue?.presentations,
              let current = presentations.first(where: { $0.index == activeAC4PresentationIndex }),
              let bed = current.members.first(where: { stream in
                  stream.role == "music_and_effects"
                      && presentations.allSatisfy { $0.members.contains(stream) }
              }) else { return objectMonitor.applyingControls(positions) }

        let activeStreams = Set(current.members.filter { $0 != bed }.map(\.label))
        return objectMonitor.applyingControls(positions.filter { object in
            guard let source = object.sourceStream else { return true }
            return activeStreams.contains(source)
        })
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
            guard let self, let session = self.objectSession else { return [] }
            // 直通：位置取系统播放器的当前时间，且没有 pcm 环可数。
            let at: Double
            let usesPassthroughClock = self.passthroughRenderer != nil
            if usesPassthroughClock {
                at = self.passthroughClock
            } else {
                guard !self.isDecoding, let pcm = self.pcm else {
                    return self.monitorObjectFrame(self.objectPositions)
                }
                let frames = pcm.lock.withLock { pcm.frames }
                at = self.objectPlaybackStart + Double(frames) / self.sampleRate
            }
            let snapshot = session.snapshot(at: at)
            // 直通时解码进度可能落后于系统播放位置，这个时刻还没有数据；
            // 此时保留上一次的对象位置，否则 3D 视图会整片清空。
            if at > snapshot.availableUntil + 0.00002 || snapshot.availableUntil == 0 {
                return self.monitorObjectFrame(self.objectPositions)
            }
            return self.monitorObjectFrame(snapshot.positions)
        }
        if !objectMonitor.isPreparingSeek { refreshObjects(at: elapsed) }
    }

    /// Supplies deterministic monitor frames to the video exporter without
    /// moving the live playback head or interrupting the current song.
    @MainActor
    func monitorObjects(at seconds: Double) -> [ADMObjectPosition] {
        if isAudioVivid, let session = currentVividSession(),
           let frame = session.vividTimeline?.frame(at: seconds) {
            return objectMonitor.applyingControls(frame.objects)
        }
        if let session = objectSession {
            let snapshot = session.snapshot(at: max(0, seconds))
            return monitorObjectFrame(snapshot.positions)
        }
        return objectMonitor.frameProvider?() ?? []
    }

    @MainActor
    func beginMonitorExportDecode(duration: Double) throws {
        let state = ADMMonitorState()
        state.muted = objectMonitor.muted
        state.solo = objectMonitor.solo
        state.muteBedObjects = objectMonitor.muteBedObjects
        monitorExportState = state
        monitorExportRetried = false
        guard !isAudioVivid && !isMPEGH && !isChannelAudio else { return }
        guard var session = monitorExportSession ?? objectSession else {
            throw NSError(domain: "MonitorVideoExport", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "监视器当前没有已准备好的 Object 会话"])
        }
        if session.startSeconds > 0.00002 || session.wasInterrupted || session.isCancelled {
            guard let resources else {
                throw CocoaError(.fileReadNoSuchFile)
            }
            // A seek-origin session cannot supply the beginning of the song.
            // Decode with the same engine and options without replacing the
            // paused playback session or borrowing objects from another time.
            session = ADMVisualizationSession(file: session.file, renderer: session.renderer,
                resources: resources, sourceDuration: duration,
                researchCompatibility: dolbyResearchCompatibility, startSeconds: 0,
                ac4AJOC: session.ac4AJOC, jocOrdinal: session.jocOrdinal,
                ac4PresentationIndex: session.ac4AJOC ? activeAC4PresentationIndex : 0)
        }
        monitorExportSession = session
        if let error = session.snapshot(at: 0).error {
            throw NSError(domain: "MonitorVideoExport", code: -1,
                          userInfo: [NSLocalizedDescriptionKey: error])
        }
        session.reserveMonitorExport(until: duration + 0.1)
    }

    @MainActor
    func monitorExportDiagnostic(duration: Double) -> String {
        let source = file?.lastPathComponent ?? "未知文件"
        let format = isADMBWF ? "ADM BWF" : isAudioVivid ? "Audio Vivid" : isMPEGH ? "MPEG-H" : isChannelAudio ? "普通多声道音频" : "ADM/JOC Object"
        if isAudioVivid {
            let session = currentVividSession()
            let state = session?.snapshot
            let timeline = session?.vividTimeline
            let first = timeline?.frame(at: 0)?.visible.count ?? 0
            let last = timeline?.frame(at: max(0, duration - 1 / 30))?.visible.count ?? 0
            return "源=\(source)，格式=\(format)，时间线声道=\(timeline?.sourceChannelCount ?? 0)，首帧可见对象=\(first)，末帧可见对象=\(last)，解码PCM=\(state?.frames ?? 0)帧@\(state?.rate ?? 0)Hz，结束=\(state?.finished ?? false)，错误=\(state?.error ?? "无")"
        }
        guard let session = monitorExportSession ?? objectSession else {
            return "源=\(source)，格式=\(format)，Object会话=不存在"
        }
        let end = session.snapshot(at: max(0, duration - 1 / 30))
        let audio = session.audio.snapshot
        let sampleTimes = [0.0, min(0.5, duration), min(1.0, duration), max(0, duration - 1 / 30)]
        let positions = sampleTimes.map { String(format: "%.2f:%d", $0, session.snapshot(at: $0).positions.count) }
            .joined(separator: ",")
        return "源=\(source)，格式=\(format)，引擎=\(session.renderer.rawValue)，Object轨道=\(end.objectCount)，覆盖=\(String(format: "%.2f", end.availableUntil))s/\(String(format: "%.2f", duration))s，采样位置数[秒:对象数]=[\(positions)]，Object PCM=\(audio.frames)帧@\(audio.rate)Hz，结束=\(end.finished)，错误=\(end.error ?? "无")"
    }

    @MainActor
    func monitorExportFrames(startFrame: Int, count: Int, duration: Double, fps: Int) async throws -> [[ADMObjectPosition]] {
        guard let exportState = monitorExportState else {
            throw NSError(domain: "MonitorVideoExport", code: -10,
                          userInfo: [NSLocalizedDescriptionKey: "视频导出状态未初始化"])
        }
        if isAudioVivid {
            var frames: [[ADMObjectPosition]] = []
            frames.reserveCapacity(count)
            for frame in startFrame..<(startFrame + count) {
                try Task.checkCancellation()
                let seconds = Double(frame) / Double(fps)
                let objects = currentVividSession()?.vividTimeline?.frame(at: seconds)?.visible ?? []
                exportState.updateLevels(objects, interval: 1 / Double(fps))
                frames.append(exportState.applyingControls(objects))
                await Task.yield()
            }
            stabilizeInitialExportFrames(&frames, startFrame: startFrame)
            return frames
        }
        if isMPEGH || isChannelAudio {
            return Array(repeating: [], count: count)
        }
        guard var session = monitorExportSession else {
            throw NSError(domain: "MonitorVideoExport", code: -3,
                          userInfo: [NSLocalizedDescriptionKey: "监视器当前没有已准备好的 Object 会话"])
        }
        let lastFrameTime = min(duration, Double(startFrame + count - 1) / Double(fps))
        var deadline = Date.timeIntervalSinceReferenceDate + 180
        while true {
            try Task.checkCancellation()
            let snapshot = session.snapshot(at: lastFrameTime)
            if let error = snapshot.error {
                if session.wasInterrupted, !monitorExportRetried, let resources {
                    // An externally interrupted decoder has no codec error to
                    // fix. Rebuild its real timeline once with the same engine
                    // and options, retaining sequential presentation state.
                    monitorExportRetried = true
                    let replacement = ADMVisualizationSession(file: session.file, renderer: session.renderer,
                        resources: resources, sourceDuration: duration,
                        researchCompatibility: dolbyResearchCompatibility, startSeconds: 0,
                        ac4AJOC: session.ac4AJOC, jocOrdinal: session.jocOrdinal,
                        ac4PresentationIndex: session.ac4AJOC ? activeAC4PresentationIndex : 0)
                    session.reserveMonitorExport(until: nil)
                    if session !== objectSession { session.cancel() }
                    session = replacement
                    monitorExportSession = replacement
                    replacement.reserveMonitorExport(until: duration + 0.1)
                    deadline = Date.timeIntervalSinceReferenceDate + 180
                    continue
                }
                throw NSError(domain: "MonitorVideoExport", code: -1,
                              userInfo: [NSLocalizedDescriptionKey: error])
            }
            let audio = session.audio.snapshot
            let audioReady = audio.rate > 0 && Double(audio.frames) / audio.rate + 0.00002 >= lastFrameTime
            if snapshot.availableUntil + 0.00002 >= lastFrameTime && audioReady { break }
            if snapshot.finished {
                throw NSError(domain: "MonitorVideoExport", code: -4,
                              userInfo: [NSLocalizedDescriptionKey: "对象解码提前结束，仅覆盖到 \(String(format: "%.2f", snapshot.availableUntil)) 秒"])
            }
            if Date.timeIntervalSinceReferenceDate >= deadline {
                throw NSError(domain: "MonitorVideoExport", code: -5,
                              userInfo: [NSLocalizedDescriptionKey: "等待 Object 自动化片段解码超时"])
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        var frames: [[ADMObjectPosition]] = []
        frames.reserveCapacity(count)
        for frame in startFrame..<(startFrame + count) {
            try Task.checkCancellation()
            let seconds = Double(frame) / Double(fps)
            let objects = session.snapshot(at: seconds).positions
            exportState.updateLevels(objects, interval: 1 / Double(fps))
            frames.append(exportState.applyingControls(objects))
            await Task.yield()
        }
        stabilizeInitialExportFrames(&frames, startFrame: startFrame)
        return frames
    }

    /// Decoder engines can publish their first automation block a few frames
    /// after time zero. The monitor video must begin with a stable model state;
    /// otherwise every camera view opens on an empty room and then pops in.
    private func stabilizeInitialExportFrames(_ frames: inout [[ADMObjectPosition]], startFrame: Int) {
        let hasVisibleObject: ([ADMObjectPosition]) -> Bool = { frame in
            !frame.isEmpty && frame.contains { ($0.visibility ?? 1) > 0.001 }
        }
        guard startFrame == 0, let firstVisible = frames.firstIndex(where: hasVisibleObject), firstVisible > 0 else { return }
        let initial = frames[firstVisible]
        for index in 0..<firstVisible { frames[index] = initial }
        Logger(subsystem: "com.xiaoliya.spatools", category: "MonitorVideoExport")
            .info("Primed (firstVisible, privacy: .public) initial monitor frames from first decoded Object state")
    }

    @MainActor
    func endMonitorExport() {
        monitorExportSession?.reserveMonitorExport(until: nil)
        if let session = monitorExportSession, session !== objectSession { session.cancel() }
        monitorExportSession = nil
        monitorExportState = nil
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

    func mpegHObjectPositions() -> [ADMObjectPosition] {
        guard isMPEGH, let file,
              let session = decodedSessions.first(where: { $0.file == file && $0.mpegHLayout == mpegHLayout && $0.mpegHEngine == mpegHEngine })
        else { return [] }
        let time = pcm.map { state in
            objectPlaybackStart + Double(state.lock.withLock { state.frames }) / max(1, sampleRate)
        } ?? elapsed
        let points = session.mpegHObjectTimeline?.positions(at: time) ?? []
        guard mpegHEngine == .mpegh3ddc else { return points }
        return points.map { point in
            var item = point
            let key = "mpegH.\(point.ordinal)"
            if objectMonitor.muted.contains(key) || (!objectMonitor.solo.isEmpty && !objectMonitor.solo.contains(key)) {
                item.bedMuted = true
                item.level = 0
                item.visibility = 0
            }
            return item
        }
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
        // 直通下解码偶尔滞后会给出空位置，不要因此清空画面。
        if !(visible.isEmpty && audioOutput == .atmosPassthrough), objectPositions != visible {
            objectPositions = visible
        }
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
            // ADM BWF 就是按对象位置实时出声：必须让 spatialPan 生效，
            // 否则每个通道都退回相同的 baseLeft/baseRight（admPCM 的通道名
            // 全是 "Object"，匹配不到 L/R 前缀），声音会全部挤在中间。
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
        guard seconds <= snapshot.availableUntil + 0.00002, snapshot.availableUntil > 0 else {
            if let error = snapshot.error {
                if objectStatus != error { objectStatus = error }
            } else if snapshot.finished {
                let message = "此播放位置没有可用的 ADM 对象数据"
                if objectStatus != message { objectStatus = message }
            }
            return
        }
        let visible = snapshot.positions
        if isADMObjectInput {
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
        applyPBDEControls(beds: beds + (snapshot.lfe.map { [$0] } ?? []), objects: visible)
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
            let implementation = objectSession.ac4AJOC ? " · \(objectSession.renderer.rawValue)" : objectSession.renderer == .dolby
                ? " · 公开规范实验实现" + (dolbyResearchCompatibility ? " · 兼容模式" : "") : ""
            message = "\(snapshot.objectCount) 个对象 · ADM 可视化 · 声音由 PCM 输出\(implementation)" +
                (snapshot.trimNotice.map { " · \($0)" } ?? "")
        }
        if objectStatus != message { objectStatus = message }
        objectPCM?.lock.withLock { objectPCM?.setObjects(snapshot.mixPositions, muted: objectMonitor.effectiveMuted(in: snapshot.mixPositions), solo: objectMonitor.solo, rate: sampleRate) }
    }

    func cancelObjectSessions(preservingRows: Bool = false) {
        objectSessions.forEach { $0.cancel() }
        objectSessions = []; objectSession = nil
        if !preservingRows { objectMonitor.clear() }
        objectMonitor.frameProvider = nil
        objectStatus = "添加音频后显示 ADM 对象运动"
    }


    func setChannel(_ channel: Int, soloMode: Bool, enabled: Bool) {
        if isADMBWF {
            guard admBedChannels.indices.contains(channel) else { return }
            guard !objectMonitor.isAutomaticallyMuted(admBedChannels[channel].id) else { return }
            // 点对象的 M/S 说明要听 ADM 声道本身，切到跟随 ADM BWF。
            if audioOutput != .admBWF { switchOutput(to: .admBWF) }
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
        // 电平表的 M/S 属于扬声器布局渲染，点它即切回该模式。
        if audioOutput != .speakerLayout { switchOutput(to: .speakerLayout) }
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
        guard file != nil, duration > 0, seconds.isFinite else { return }
        let target = min(max(0, seconds), max(0, duration - 0.05))
        logPlayback(String(format: "定位 %.2f 秒", target))
        objectMonitor.beginSeek()
        if playing {
            decodedSessions.filter { $0.file == file }.forEach { $0.requestPlayback(until: 0) }
            objectSessions.filter { $0.file == file }.forEach { $0.requestPlayback(until: 0) }
            play(from: target, initiallyPaused: paused, preservingObjects: true)
        }
        else {
            elapsed = target; refreshObjects(at: target)
            objectMonitor.isPreparingSeek = false
        }
    }

    func pause() {
        paused.toggle()
        logPlayback(paused ? "暂停播放" : "继续播放")
        // 暂停直通时同时暂停电平与对象监视器的数据源。
        if let renderer = passthroughRenderer {
            if paused { renderer.pause() } else { renderer.play() }
            pcm?.lock.withLock { pcm?.paused = paused }
            objectPCM?.lock.withLock { objectPCM?.paused = paused }
            status = paused ? "已暂停" : passthroughStatusLabel
            return
        }
        if paused { systemMultichannel?.pause() }
        let frames = pcm.map { state in state.lock.withLock { state.paused = paused; return state.frames } }
        objectPCM?.lock.withLock { objectPCM?.paused = paused }
        if let frames = systemMultichannel?.playedFrames ?? frames {
            elapsed = objectPlaybackStart + Double(frames) / sampleRate
            if duration > 0 { elapsed = min(elapsed, duration) }
            refreshObjects(at: elapsed)
        }
        status = paused
            ? "已暂停"
            : "播放中 · \(isSpeakerOnly ? playbackFormatTitle : playbackEngineTitle)" +
              (outputLayoutNote.isEmpty ? "" : " · \(outputLayoutNote)")
    }

    func stop(preservingObjects: Bool = false) {
        passthroughExitTask?.cancel()
        passthroughExitTask = nil
        passthroughFadeGain = 1
        fadeInNextEngine = false
        if playing || isDecoding { logPlayback("停止当前播放会话") }
        monitoringCore = false
        monitoringTrueHDElements = false
        monitoringCompatibilityCore = false
        trueHDHeadphoneTask?.cancel()
        trueHDHeadphoneTask = nil
        classificationID = UUID()
        isClassifyingInput = false
        pendingClassifiedPlayback = nil
        objectMonitor.requiresDolbyCompatibility = false
        generation = UUID()
        systemMultichannel?.stop()
        systemMultichannel = nil
        if !retainingPCMEngine {
            pcm?.lock.withLock { pcm?.stopped = true }
            objectPCM?.lock.withLock { objectPCM?.stopped = true }
            #if BINAURAL_APP
            headphoneOutput?.cancel()
            headphoneOutput = nil
            deviceSubscription = nil
            #endif
            engine?.stop()
            engine = nil
            source = nil
            pcmRenderInput = nil
        }
        objectPCM = nil
        outputLayoutNote = ""
        passthroughPreparation?.cancel()
        passthroughPreparation = nil
        setSystemFilmRoom(-2)
        filmRoomResult = .pending
        passthroughRenderer?.stop()
        passthroughRenderer = nil
        clearNextPassthroughContainer()
        passthroughTimer?.invalidate(); passthroughTimer = nil
        isPreparingPassthrough = false
        if let directory = passthroughTemporaryDirectory {
            try? FileManager.default.removeItem(at: directory)
            passthroughTemporaryDirectory = nil
        }
        timer?.invalidate(); timer = nil; pcm = nil
        playingWithoutLayoutPCM = false
        preparationTimer?.invalidate(); preparationTimer = nil
        objectSession = nil
        releaseMeterDecodeSession()
        meterDecodeSession = nil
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

    func play(from position: Double? = nil, initiallyPaused: Bool = false, preservingObjects: Bool = false, fadeIn: Bool = false,
              useSystemMultichannel: Bool = true) {
        guard let file else { return }
        if isClassifyingInput {
            pendingClassifiedPlayback = (position, initiallyPaused)
            return
        }
        if isAC4 && !isAC4AJOC && !isAC4IMS && !isAC4ChannelBased {
            stop()
            status = "无法识别所选 AC-4 呈现，请检查呈现索引。"
            objectStatus = status
            return
        }
        let start = position ?? (duration > 0 && elapsed >= duration - 0.05 ? 0 : elapsed)
        decodedSessions.filter { $0.file == file }.forEach { $0.requestWaveform(until: 0) }
        stop(preservingObjects: preservingObjects); elapsed = start; clearPeaks(); clearAlarms()
        fadeInNextEngine = fadeIn
        allowsSystemMultichannel = useSystemMultichannel
        startupTimings = ["requested": Date.timeIntervalSinceReferenceDate]
        logPlayback(String(format: "请求播放 · 起点 %.2f 秒 · %@", start, audioOutputTitle))
        if isAC4 { logPlayback("AC-4 呈现 #\(activeAC4PresentationIndex + 1)") }
        if isTrueHDAtmos, let capture = trueHDCompleteCapture, usesTrueHDElementListening {
            startCorePlayback(capture.elements, at: start, paused: initiallyPaused, elementMonitoring: true)
            return
        }
        if (isTrueHDAtmos || isAC4AJOC || inputFormat == "E-AC-3 JOC"),
           !objectMonitor.coreMuted.isEmpty || !objectMonitor.coreSolo.isEmpty,
           let samples = cachedCore(file: file, presentation: isAC4AJOC ? activeAC4PresentationIndex : nil) {
            startCorePlayback(samples, at: start, paused: initiallyPaused)
            return
        }
        #if !BINAURAL_APP
        if isTrueHDAtmos && trueHDHeadphoneOutput {
            playTrueHDHeadphones(from: start, initiallyPaused: initiallyPaused)
            return
        }
        #endif
        if usesSystemALACPlayback {
            playing = true
            isDecoding = true
            status = "正在准备 ALAC 系统播放…"
            startPassthroughAudio(file: file, start: start, initiallyPaused: initiallyPaused)
            return
        }
        if isALAC {
            playSpeakerStream(file: file, start: start, initiallyPaused: initiallyPaused)
            return
        }
        if audioOutput == .atmosPassthrough && !isADMObjectInput && !isSpeakerOnly {
            paused = initiallyPaused
            playing = true
            attachPassthroughTimers(file: file, start: start)
            return
        }
        if isSpeakerOnly && (!isAC4 || isAC4IMS || isAC4ChannelBased) {
            playSpeakerStream(file: file, start: start, initiallyPaused: initiallyPaused)
            return
        }
        let directADM = isADMBWF || (supportsAtmosPassthrough && audioOutput == .admBWF)
        playingWithoutLayoutPCM = directADM && supportsAtmosPassthrough
        let sourceIsADMBWF = isADMBWF
        let objects = objectSession(for: file, at: start)
        let session = directADM ? nil : decodedSession(for: file, at: start)
        if !directADM, session == nil, objects != nil,
           fallBackFromSpeakerLayout("无法建立扬声器布局解码会话。") { return }
        guard (directADM || session != nil), let admSession = objects else {
            objectMonitor.isPreparingSeek = false
            status = "无法读取解码引擎资源。"; return
        }
        if !directADM { configureDolbyMeterSession(for: file, at: start, reusing: session) }
        session?.requestPlayback(until: start + playbackLookahead)
        admSession.requestPlayback(until: start + playbackLookahead)
        isDecoding = true
        paused = initiallyPaused
        seeking = start > 0
        let id = generation
        let state = PlaybackPCM(names: names, playbackSource: .rendered)
        state.setChannels(muted: muted, solo: solo)
        state.volume = Float(volume)
        state.outputGain = isAC4AJOC ? 1 : PlaybackAudioOutput.playbackGain(for: audioOutput)
        state.outputMuted = outputMuted; state.outputSolo = outputSolo
        state.paused = initiallyPaused
        pcm = state; playing = true
        state.followsADM = directADM || audioOutput == .admBWF
        objectPlaybackStart = start
        beginObjectVisualization(using: admSession)
        beginPreparationProgress(session: session, adm: admSession, id: id)
        let expectsDirectPCM = sourceIsADMBWF
        if admSession.ac4AJOC {
            status = "正在渲染 · \(session?.ac4SpeakerRenderer.rawValue ?? admSession.renderer.rawValue)…"
        } else if sourceIsADMBWF {
            status = start > 0 ? "正在定位 ADM BWF PCM · \(Int(start)) 秒…" : "正在准备 ADM BWF PCM…"
        } else {
            status = start > 0 ? "正在定位到 \(Int(start)) 秒…" : "正在解码…"
        }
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
                let directADMSource = admSession.admBWFPlaybackSource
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
                        if session != nil, self.fallBackFromSpeakerLayout(error) { return }
                        self.stop(); self.status = error
                    }
                    return
                }
                guard snapshot.rate > 0 else { Thread.sleep(forTimeInterval: 0.005); continue }
                if !positioned, objectAudio.rate > 0 {
                    cursor = max(Int64(start * snapshot.rate), objectAudio.origin, snapshot.origin)
                    positioned = true
                }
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
                guard positioned else { continue }
                if expectsDirectPCM && directADMSource == nil {
                    Thread.sleep(forTimeInterval: 0.005); continue
                }
                guard objectAudio.rate == snapshot.rate else {
                    Task { @MainActor in
                        guard let self, self.generation == id else { return }
                        if self.fallBackFromSpeakerLayout("ADM 与扬声器 PCM 采样率不一致。") { return }
                        self.stop(); self.status = "ADM 与扬声器 PCM 采样率不一致。"
                    }
                    return
                }
                if admPCM == nil {
                    let names = Array(repeating: "Object", count: objectAudio.channels - (objectAudio.hasLFE ? 1 : 0)) + (objectAudio.hasLFE ? ["LFE"] : [])
                    let stream = PlaybackPCM(names: names, playbackSource: .objects)
                    #if BINAURAL_APP
                    let origin = cursor
                    let rate = snapshot.rate
                    stream.binauralTimeline = { [admSession] frame in
                        admSession.binauralPositions(at: Double(origin + frame) / rate)
                    }
                    #endif
                    admPCM = stream
                }
                let available = min(Int64(4096), snapshot.frames - cursor, objectAudio.frames - cursor)
                if available <= 0 {
                    if snapshot.finished && adm.finished {
                        if audioStarted {
                            Task { @MainActor in
                                guard let self, self.generation == id else { return }
                                let seconds = Double(min(snapshot.frames, objectAudio.frames)) / snapshot.rate
                                if self.duration > 0, seconds + 0.25 < self.duration {
                                    let message = String(format: "解码不完整：源文件 %.3f 秒，PCM 仅 %.3f 秒。", self.duration, seconds)
                                    if session != nil, snapshot.frames < objectAudio.frames,
                                       self.fallBackFromSpeakerLayout(message) { return }
                                    self.stop()
                                    self.status = message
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
                        try reader?.seek(toOffset: UInt64((cursor - snapshot.origin) * Int64(state.channels * 4)))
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
                    let objectValues: [Float]
                    if let directADMSource {
                        objectValues = try directADMSource.readFrames(startFrame: cursor, count: Int(available))
                        admSession.audio.updateDirectSourcePeaks(objectValues, startingAt: cursor)
                    } else {
                        if objectReader == nil { objectReader = try FileHandle(forReadingFrom: admSession.audio.url) }
                        try objectReader?.seek(toOffset: UInt64((cursor - objectAudio.origin) * Int64(objectAudio.channels * 4)))
                        let objectSize = Int(available) * objectAudio.channels * 4
                        let objectData = try objectReader?.read(upToCount: objectSize) ?? Data()
                        guard objectData.count == objectSize else { throw CocoaError(.fileReadCorruptFile) }
                        objectValues = objectData.withUnsafeBytes { raw in
                            stride(from: 0, to: objectSize, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
                        }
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
                                    if session?.snapshot.error != nil, self.fallBackFromSpeakerLayout(failure) { return }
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

    /// 判断系统播放器能直接打开的容器。
    private func passthroughSourceURL(_ file: URL) -> Bool {
        switch file.pathExtension.lowercased() {
        case "mp4", "m4a", "m4v", "mov": return true
        default: return false
        }
    }

    /// 切换音频输出模式。
    /// - 直通切换到其它模式：直接切并重建引擎，AVPlayer 持有文件句柄会拖慢起播。
    /// - 直通与扬声器布局 / ADM BWF 之间：两者共用 AVAudioEngine 的源节点，
        //  只需要改 PCM 的 followsADM 与增益，不必重建，避免卡顿。
    /// 音量补偿：扬声器布局走 +10 dB 增益，ADM BWF 没有，
    /// 切到 ADM BWF 时把用户音量补上去，保证听感接近。
    /// 用户点按钮或 M/S 时的统一切换入口。
    /// 与 didSet 的区别：这里先用 force 绕开「值已相同就返回」的保护，
    /// 否则从按钮赋值（didSet 已把值改掉）再进来时会被 guard 挡掉，
    /// 表现为「只有第一次点生效，之后再也切不动」。
    func switchOutput(to mode: PlaybackAudioOutput) {
        guard !isADMBWF || mode == .admBWF,
              mode != .speakerLayout || supportsSpeakerLayoutPlayback,
              mode != .atmosPassthrough || supportsAtmosPassthrough else { return }
        logPlayback("切换输出 · \(mode.title)")
        if !isADMBWF { currentOutputOverride = mode }
        reconcileOutputPath(mode)
    }

    /// 按目标模式对齐实际引擎状态（系统播放器 / AVAudioEngine 二选一）。
    private func reconcileOutputPath(_ mode: PlaybackAudioOutput) {
        guard !isALAC else { return }
        let wasPassthrough = passthroughRenderer != nil || isPreparingPassthrough
        let willPassthrough = mode == .atmosPassthrough

        if mode == .speakerLayout, playingWithoutLayoutPCM, playing {
            play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
            return
        }

        pcm?.lock.withLock {
            pcm?.followsADM = !isMPEGH && !isChannelAudio &&
                (isADMBWF || audioVividHasObjects || mode == .admBWF)
        }

        // 存在 AVPlayer 或 AVAudioEngine 任一时，尽量不重建引擎，
        // 只切换输出路径与增益，避免切模式时的明显卡顿。
        if willPassthrough {
            if let task = passthroughExitTask, let renderer = passthroughRenderer {
                task.cancel()
                passthroughExitTask = nil
                passthroughFadeGain = 1
                renderer.setVolume(Float(volume))
                return
            }
            // 切到直通：先静音自研引擎（保留其可视化），再由系统播放器出声。
            if let pcm { pcm.lock.withLock { pcm.outputGain = 0 } }
            passthroughRenderer?.pause()
            guard file != nil else {
                // 没有音源时允许先选模式：记住选择，等加载音频后按它播放。
                // 不要回退，否则按钮会弹回去，看起来像功能消失。
                status = "已选择杜比全景声直通，加载音频后生效"
                return
            }
            play(from: elapsed, initiallyPaused: paused)
            return
        }
        if wasPassthrough {
            if let renderer = passthroughRenderer, !paused {
                guard passthroughExitTask == nil else { return }
                passthroughExitTask = Task { @MainActor [weak self, weak renderer] in
                    let clock = ContinuousClock()
                    let start = clock.now
                    for step in 1...12 {
                        do { try await clock.sleep(until: start + .milliseconds(step * 10)) }
                        catch { return }
                        guard let self, let renderer, !Task.isCancelled,
                              self.passthroughRenderer === renderer else { return }
                        self.passthroughFadeGain = 1 - Float(step) / 12
                        renderer.setVolume(Float(self.volume) * self.passthroughFadeGain)
                    }
                    guard let self, let renderer, !Task.isCancelled else { return }
                    let position = renderer.currentTime.seconds
                    self.play(from: position.isFinite ? position : self.elapsed,
                              initiallyPaused: self.paused, preservingObjects: true, fadeIn: true)
                }
            } else {
                play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
            }
            return
        }
        if playing && (systemMultichannel != nil || (mode == .speakerLayout && outputChannelLayout.channels > 2)) {
            play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
            return
        }
        applyOutputGain()
    }

    /// 按当前输出路由设置补偿增益。
    private func applyOutputGain() {
        let gain: Float = isChannelAudio
            ? PlaybackAudioOutput.systemMultichannelGain
            : PlaybackAudioOutput.playbackGain(for: audioOutput)
        pcm?.lock.withLock { pcm?.outputGain = gain }
        // ADM BWF 从 objects 环出声，切换模式时同样要跟上。
        objectPCM?.lock.withLock { objectPCM?.outputGain = gain }
    }

    /// 只负责「出声」：把原文件交给系统解码器。
    /// 电平与对象可视化由渲染引擎继续供给，两者互不干涉。
    /// 直通模式的全部驱动：系统播放器出声，ADM 可视化会话供电平与对象位置。
    /// 不启动 AVAudioEngine，避免引擎的 frames 比实际出声跑得快。
    private func fallBackFromPassthrough(_ reason: String) {
        if isALAC {
            logPlayback(reason)
            currentOutputOverride = .speakerLayout
            play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
            return
        }
        guard audioOutput == .atmosPassthrough else { return }
        logPlayback(reason)
        currentOutputOverride = .speakerLayout
        play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
    }

    @discardableResult
    private func fallBackFromSpeakerLayout(_ reason: String) -> Bool {
        guard supportsAtmosPassthrough, audioOutput == .speakerLayout else { return false }
        logPlayback(reason + " · 切换到对象解码")
        currentOutputOverride = .admBWF
        play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
        return true
    }

    private func attachPassthroughTimers(file: URL, start: Double) {
        let ordinal = classifiedAudioTrackIndex
        if passthroughSourceURL(file) && ordinal == 0 {
            startPassthroughAudio(file: file, start: start, initiallyPaused: paused)
            return
        }
        guard passthroughSourceURL(file) || ["ec3", "eac3", "eb3"].contains(file.pathExtension.lowercased()),
              let ffmpeg = resources?.appendingPathComponent("FFmpeg/ffmpeg") else {
            fallBackFromPassthrough("此文件无法使用杜比全景声直通。")
            return
        }

        let id = generation
        isPreparingPassthrough = true
        isDecoding = true
        status = "正在封装 E-AC-3 直通音轨…"
        Task {
            let result = await Task.detached(priority: .userInitiated) {
                Result { try Self.wrapEAC3ForPassthrough(file, ffmpeg: ffmpeg, ordinal: ordinal) }
            }.value
            guard generation == id else {
                if case .success(let url) = result {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                }
                return
            }
            isPreparingPassthrough = false
            isDecoding = false
            switch result {
            case .success(let url):
                passthroughTemporaryDirectory = url.deletingLastPathComponent()
                startPassthroughAudio(file: url, start: start, initiallyPaused: paused)
            case .failure(let error):
                fallBackFromPassthrough("无法封装 E-AC-3 直通音轨：" + error.localizedDescription)
            }
        }
    }

    nonisolated static func wrapEAC3ForPassthrough(_ file: URL, ffmpeg: URL, ordinal: Int = 0) throws -> URL {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("Atmos-Passthrough-\(UUID().uuidString)")
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        let output = directory.appendingPathComponent("audio.mp4")
        do {
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            let process = Process()
            let diagnostics = Pipe()
            process.executableURL = ffmpeg
            let input: URL
            if PlaybackMetadataReader.eb3Duration(file) != nil {
                input = directory.appendingPathComponent("audio.ec3")
                try EB3Burst.unwrap(file, to: input)
            } else {
                input = file
            }
            defer { if input != file { try? manager.removeItem(at: input) } }
            let raw = ["ec3", "eac3", "eb3"].contains(input.pathExtension.lowercased())
            process.arguments = ["-v", "error", "-nostdin"] + (raw ? ["-f", "eac3"] : [])
                + ["-i", input.path, "-map", "0:a:\(ordinal)", "-c:a", "copy", output.path]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = diagnostics
            try process.run()
            let data = diagnostics.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let message = String(decoding: data.suffix(1024), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                throw NSError(domain: "AtmosPassthrough", code: Int(process.terminationStatus),
                              userInfo: [NSLocalizedDescriptionKey: message])
            }
            return output
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    private func preparePassthroughVisuals(file: URL, at start: Double) {
        // 直通不跑引擎，但电平与对象位置仍然依赖可视化会话。
        // 会话原本在 startAudio 里建立，而直通已提前返回，必须在这里补建，
        // 否则 objectSession 为 nil，电平表拿到空数组、读数不跳动。
        if let admSession = objectSession(for: file, at: start) {
            beginObjectVisualization(using: admSession)
            admSession.requestPlayback(until: start + playbackLookahead)
        }
        configureDolbyMeterSession(for: file, at: start)
    }

    private func clearNextPassthroughContainer() {
        passthroughWrapTask?.cancel()
        passthroughWrapTask = nil
        passthroughWrapFile = nil
        if let url = passthroughWrappedNextURL {
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
            passthroughWrappedNextURL = nil
        }
    }

    private func queueNextPassthroughTrack(on renderer: PlayerAudioPlayback) {
        let next: URL?
        if let file, let index = files.firstIndex(of: file), index + 1 < files.count {
            let candidate = files[index + 1]
            let format = metadata[candidate]?.audioFormat
            let isSystemALAC = format == "ALAC" && metadata[candidate]?.audioTrackIndex == 0 &&
                passthroughSourceURL(candidate)
            let isPassthroughAtmos = preferredAudioOutput == .atmosPassthrough && format == "E-AC-3 JOC"
            guard isSystemALAC || isPassthroughAtmos else {
                renderer.queueNext(nil)
                clearNextPassthroughContainer()
                return
            }
            guard candidate == renderer.queuedSuccessor || candidate == passthroughWrapFile ||
                    candidate == nextTrackForPreparation else {
                renderer.queueNext(nil)
                clearNextPassthroughContainer()
                return
            }
            next = candidate
        } else {
            next = nil
        }

        if next == passthroughWrapFile, next != nil {
            if let url = passthroughWrappedNextURL { renderer.queueNext(next, playbackURL: url) }
            return
        }

        if passthroughWrapFile != nil {
            renderer.queueNext(nil)
            clearNextPassthroughContainer()
        }
        guard let next else { renderer.queueNext(nil); return }
        let ordinal = metadata[next]?.audioTrackIndex ?? 0
        if passthroughSourceURL(next) && ordinal == 0 {
            renderer.queueNext(next)
            return
        }
        guard passthroughSourceURL(next) || ["ec3", "eac3", "eb3"].contains(next.pathExtension.lowercased()),
              let ffmpeg = resources?.appendingPathComponent("FFmpeg/ffmpeg") else {
            renderer.queueNext(nil)
            return
        }

        renderer.queueNext(nil)
        passthroughWrapFile = next
        passthroughWrapTask = Task { [weak self, weak renderer] in
            let url = await Task.detached(priority: .utility) {
                try? Self.wrapEAC3ForPassthrough(next, ffmpeg: ffmpeg, ordinal: ordinal)
            }.value
            guard let url else { return }
            guard let self, let renderer, !Task.isCancelled,
                  self.passthroughRenderer === renderer, self.passthroughWrapFile == next else {
                try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                return
            }
            self.passthroughWrappedNextURL = url
            renderer.queueNext(next, playbackURL: url)
        }
    }

    private func adoptQueuedPassthroughTrack(_ file: URL, renderer: PlayerAudioPlayback) {
        let wasPaused = paused
        // Transfer the active queue before select tears down the old track's bookkeeping.
        passthroughRenderer = nil
        let nextContainer = passthroughWrappedNextURL
        passthroughWrappedNextURL = nil
        select(file, autoplay: false)
        passthroughTemporaryDirectory = nextContainer?.deletingLastPathComponent()
        paused = wasPaused
        playing = true
        let seconds = renderer.currentTime.seconds
        let start = seconds.isFinite ? max(0, seconds) : 0
        activatePassthroughRenderer(renderer, start: start, visualStart: 0)
    }

    private func startPassthroughAudio(file: URL, start: Double, initiallyPaused: Bool) {
        isPreparingPassthrough = true
        paused = initiallyPaused
        let id = generation
        passthroughPreparation = Task { [weak self] in
            let asset = AVURLAsset(url: file)
            do {
                guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
                    throw PlayerAudioPlayback.Failure.unreadableTrack
                }
                let descriptions = try await track.load(.formatDescriptions)
                let description = descriptions.first
                let channels = description.flatMap {
                    CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame
                }
                guard let self, self.generation == id, !Task.isCancelled else { return }
                let renderer = PlayerAudioPlayback(asset: asset, channelCount: channels, start: start)
                self.passthroughPreparation = nil
                self.isPreparingPassthrough = false
                self.activatePassthroughRenderer(renderer, start: start)
            } catch {
                guard let self, self.generation == id, !Task.isCancelled else { return }
                self.fallBackFromPassthrough((self.isALAC ? "ALAC 系统播放失败：" : "杜比全景声直通失败：") + error.localizedDescription)
            }
        }
    }

    private func activatePassthroughRenderer(_ renderer: PlayerAudioPlayback, start: Double, visualStart: Double? = nil) {
        setSystemFilmRoom(supportsFilmRoomSelection ? filmRoomPreset.roomID : -2)
        renderer.setVolume(Float(volume))
        passthroughRenderer = renderer
        seeking = false
        isDecoding = false
        objectMonitor.isPreparingSeek = false
        decodeProgress = 1
        // 时钟起点与播放位置对齐：定时器第一拍之前 UI 就会读这个值，
        // 若停在 0，界面会显示成从头开始（相对其它模式看起来「提前」）。
        passthroughClock = start
        elapsed = start
        if !paused { renderer.play() }
        queueNextPassthroughTrack(on: renderer)
        if !isALAC, let file {
            let id = generation
            Task { [weak self, weak renderer] in
                guard let self, let renderer, self.generation == id,
                      self.passthroughRenderer === renderer else { return }
                let decodeStart = visualStart ?? start
                self.preparePassthroughVisuals(file: file, at: decodeStart)
            }
        }

        let passthroughTimer = Timer(timeInterval: SpatialAudioRefresh.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let current = self.passthroughRenderer else { return }
                if let file = current.takeAdvancedFile() {
                    self.adoptQueuedPassthroughTrack(file, renderer: current)
                    return
                }
                if let error = current.failure {
                    self.fallBackFromPassthrough((self.isALAC ? "ALAC 系统播放失败：" : "杜比全景声直通失败：") + error.localizedDescription)
                    return
                }
                if self.supportsFilmRoomSelection,
                   let result = FilmRoomResult(rawValue: systemFilmRoomResult()),
                   result != self.filmRoomResult {
                    self.filmRoomResult = result
                }
                if current.finished, !self.paused {
                    self.passthroughTimer?.invalidate(); self.passthroughTimer = nil
                    if self.canPlayNext { self.nextTrack() }
                    else { self.stop(); self.status = "播放结束" }
                    return
                }
                let seconds = current.currentTime.seconds
                guard seconds.isFinite, seconds >= 0 else { return }
                // 直通的时钟以系统播放时钟为准，并同步给监视器与对象位置。
                self.passthroughClock = seconds
                self.elapsed = self.duration > 0 ? min(seconds, self.duration) : seconds
                // 让解码持续跟上，避免缓冲用完后 peaks 停更。
                self.objectSession?.requestPlayback(until: seconds + self.playbackLookahead)
                self.meterDecodeSession?.requestPlayback(until: seconds + self.pcmPlaybackLookahead)
                // 没有引擎就不再有 render 回调更新 peaks，电平在这里直接按
                // 播放位置从可视化会话取，并推动对象位置。
                if !self.isALAC { self.refreshPassthroughVisuals(at: seconds) }
                let now = CACurrentMediaTime()
                if now - self.lastPlaybackMaintenance >= 0.25 {
                    self.lastPlaybackMaintenance = now
                    self.queueNextPassthroughTrack(on: current)
                    self.prepareNextTrack()
                }
            }
        }
        self.passthroughTimer?.invalidate()
        self.passthroughTimer = passthroughTimer
        RunLoop.main.add(passthroughTimer, forMode: .common)

        if inputFormat == "E-AC-3 JOC" {
            outputLayoutNote = "Dolby Atmos · 系统空间音频"
        } else if inputFormat == "ALAC" {
            outputLayoutNote = "ALAC · 系统解码"
        } else {
            switch renderer.channelCount {
            case 1: outputLayoutNote = "单声道 · 系统解码"
            case 2: outputLayoutNote = "2.0 立体声 · 系统解码"
            case 6: outputLayoutNote = "5.1 多声道音轨 · 系统空间音频"
            case 8: outputLayoutNote = "7.1 多声道音轨 · 系统空间音频"
            case let channels? where channels >= 3:
                outputLayoutNote = "多声道音轨（\(channels) 声道）· 系统空间音频"
            default: outputLayoutNote = "系统解码"
            }
        }
        passthroughStatusLabel = outputLayoutNote
        status = paused ? "已暂停" : passthroughStatusLabel
        logPlayback("系统播放器已就绪 · \(outputLayoutNote)")
    }

    /// Maps ADM bed and object levels to the selected speaker layout.
    /// This fallback is used when a decoded speaker PCM meter is unavailable.
    private func layoutChannelLevels(at seconds: Double, session: ADMVisualizationSession? = nil) -> [Float] {
        let layoutNames = meterLayout.exportChannelNames
        guard !layoutNames.isEmpty else { return [] }
        guard let session = session ?? objectSession else {
            return Array(repeating: 0, count: layoutNames.count)
        }
        let snapshot = session.snapshot(at: max(0, seconds))

        if isADMBWF {
            let bedLevels = snapshot.beds + [snapshot.lfe].compactMap { $0 }
            return admBedChannels.map { channel in
                bedLevels.first(where: { $0.id == channel.id })?.level ?? 0
            }
        }

        // 9.1.6 等标准布局的扬声器在 ADM 归一化坐标下的位置。
        let bedCoordinates: [String: SIMD3<Double>] = [
            "L": .init(-1, 1, 0), "R": .init(1, 1, 0), "C": .init(0, 1, 0),
            "Ls": .init(-1, 0, 0), "Rs": .init(1, 0, 0),
            "Lrs": .init(-1, -1, 0), "Rrs": .init(1, -1, 0),
            "Lw": .init(-1, 61.0 / 90.0, 0), "Rw": .init(1, 61.0 / 90.0, 0),
            "Ltf": .init(-1, 1, 1), "Rtf": .init(1, 1, 1),
            "Ltm": .init(-1, 0, 1), "Rtm": .init(1, 0, 1),
            "Ltr": .init(-1, -1, 1), "Rtr": .init(1, -1, 1)
        ]

        var result = Array(repeating: Float(0), count: layoutNames.count)

        // 层增益：真实出声时 PlaybackPCM.setObjects 会先乘 1/√(max(1, n/2))，
        // n 是参与混音的对象数。电平表必须用同一个系数，否则读数系统性偏高。
        //
        // 这是「表比实际听到的响」的直接原因：15 个对象时该系数是 −8.75 dB，
        // 对象源峰值 −4.00 dBFS 在表上显示 −4.00，而实际送到扬声器的只有
        // −12.75 dBFS，与实测的立体声渲染 −12.43 dBFS 吻合到 0.3 dB。
        //
        // 注意：这仍不是 Dolby 参考播放器的 9.1.6 渲染电平（其实测 L 为
        // −17.14 dBFS）。差值来自 DRP 的 VBAP 分摊、OAMD trim 和扬声器求和，
        // 样本级 VBAP 复算与 DRP 相差可达 ±26 dB，说明无法用坐标反推。
        // 这里显示的是本应用立体声渲染链的真实电平，口径与出声一致。
        let layerGain = Float(1 / sqrt(Double(max(1, snapshot.mixPositions.count / 2))))

        // 声床通道本身就是扬声器，按名字直接对上。
        // 同样要乘层增益：setObjects 给声床的 baseLeft/baseRight 里已经含
        // 这个系数，表上若用原始峰值就会与出声不一致。
        for bed in snapshot.beds {
            if let index = layoutNames.firstIndex(of: bed.name) {
                result[index] = max(result[index], min(max(bed.level, 0), 1) * layerGain)
            }
        }
        if let lfe = snapshot.lfe, let index = layoutNames.firstIndex(of: "LFE") {
            result[index] = max(result[index], min(max(lfe.level, 0), 1) * layerGain)
        }

        // 在舞台中轴线上的对象（x 接近 0）不应被判给左或右：
        // 最近邻在中点会左右等距，按「先遇到」会一律归到左侧。
        // 这类对象优先归到中置/中上方的 C，没有 C 才按最近邻。
        let centerNames: Set<String> = ["C"]

        // 对象按位置落到最近的扬声器；找不到坐标定义时按左右声像兜底。
        // level 已含层增益，与 setObjects 的混音口径一致。
        for object in snapshot.positions {
            let level = min(max(object.level, 0), 1) * layerGain
            guard level > 0.0001 else { continue }
            let point = SIMD3(object.x, object.y, object.z)

            // 中轴对象直接给 C，避免左右等距时偏到一侧。
            if abs(object.x) < 0.08,
               let centerIndex = layoutNames.firstIndex(where: centerNames.contains) {
                result[centerIndex] = max(result[centerIndex], level)
                continue
            }

            var best: (index: Int, distance: Double)?
            for (index, name) in layoutNames.enumerated() {
                guard let target = bedCoordinates[name] else { continue }
                let d = target - point
                let distance = d.x * d.x + d.y * d.y + d.z * d.z
                if best == nil || distance < best!.distance { best = (index, distance) }
            }
            if let best {
                result[best.index] = max(result[best.index], level)
            } else if let left = layoutNames.firstIndex(of: "L"), let right = layoutNames.firstIndex(of: "R") {
                // 没有坐标表时退化成左右声像，至少不丢信号。
                let pan = Float(min(max((object.x + 1) / 2, 0), 1))
                result[left] = max(result[left], level * (1 - pan))
                result[right] = max(result[right], level * pan)
            }
        }
        return result
    }

    /// Refreshes levels and object positions during passthrough.
    /// E-AC-3 JOC levels come from the parallel Dolby Reference Player decode.
    /// ADM visualization continues to supply object positions and fallback levels.
    private func refreshPassthroughVisuals(at seconds: Double) {
        // 对象位置：与普通播放共用同一条路径。
        refreshObjects(at: seconds)

        var mapped: [Float]
        if inputFormat == "E-AC-3 JOC" {
            // AVPlayer does not expose its decoded speaker PCM, so meter the
            // parallel Dolby Reference Player decode directly.
            mapped = decodedDolbyMeterLevels(at: seconds)
        } else {
            mapped = layoutChannelLevels(at: seconds)
        }
        let count = max(meterNames(for360RA: false).count, 1)
        if mapped.count != count {
            mapped = mapped.count > count
                ? Array(mapped.prefix(count))
                : mapped + Array(repeating: Float(0), count: count - mapped.count)
        }
        // 回落与峰值保持交给 applyMeterLevels 统一处理，这里不再手写衰减，
        // 否则会和 decayedPeak 叠加，读数偏低。
        applyMeterLevels(peaks: mapped,
                         outputs: Array(repeating: Float(0), count: 2),
                         deviceAlarms: [])
    }

    @Published var trueHDCompatibilityLayout = "7.1" {
        didSet {
            guard oldValue != trueHDCompatibilityLayout else { return }
            objectMonitor.coreMuted = []
            objectMonitor.coreSolo = []
            if isTrueHDAtmos, monitoringCompatibilityCore, playing {
                play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
            }
        }
    }

    struct CoreSource: Hashable, Sendable {
        let file: URL
        let presentation: Int?
        let trueHDLayout: String?
        let audioTrack: Int?
    }
    @Published private(set) var coreMeterPreviews: [CoreSource: CoreMeterSamples] = [:]
    private var coreMeterGeneration = UUID()
    @Published private var coreCache: [CoreSource: CoreMeterSamples] = [:]
    private var coreDecodeTasks: [CoreSource: Task<CoreMeterSamples, Error>] = [:]
    private var monitoringCore = false
    private var monitoringTrueHDElements = false
    private var monitoringCompatibilityCore = false

    func coreSource(file: URL, presentation: Int?) -> CoreSource {
        CoreSource(file: file, presentation: presentation,
                   trueHDLayout: isTrueHDAtmos ? trueHDCompatibilityLayout : nil,
                   audioTrack: isTrueHDAtmos ? classifiedAudioTrackIndex : nil)
    }

    func cachedCore(file: URL, presentation: Int?) -> CoreMeterSamples? {
        coreCache[coreSource(file: file, presentation: presentation)]
    }

    func coreMeterPreview(file: URL, presentation: Int?) -> CoreMeterSamples? {
        coreMeterPreviews[coreSource(file: file, presentation: presentation)]
    }

    func loadCore(file: URL, presentation: Int?) async throws -> CoreMeterSamples {
        let source = coreSource(file: file, presentation: presentation)
        guard self.file == file else { throw CancellationError() }
        if let cached = coreCache[source] { return cached }
        if let pending = coreDecodeTasks[source] { return try await pending.value }
        let resources = self.resources
        let duration = self.duration
        let generation = coreMeterGeneration
        let publish: @Sendable (CoreMeterSamples) -> Void = { [weak self] samples in
            Task { @MainActor in
                guard let self, self.coreMeterGeneration == generation,
                      self.coreDecodeTasks[source] != nil, self.coreCache[source] == nil,
                      samples.peaks.count > (self.coreMeterPreviews[source]?.peaks.count ?? 0) else { return }
                self.coreMeterPreviews[source] = samples
            }
        }
        let task = Task(priority: .utility) { @MainActor [weak self] in
            defer {
                if !Task.isCancelled { self?.coreDecodeTasks[source] = nil }
            }
            let samples = try await PlaybackCoreMeters.decode(file: file, presentation: presentation, trueHDTrack: source.audioTrack, trueHDLayout: source.trueHDLayout,
                                                            resources: resources, duration: duration, onProgress: publish)
            try Task.checkCancellation()
            guard let self, self.file == file else { throw CancellationError() }
            self.coreCache[source] = samples
            self.coreMeterPreviews.removeValue(forKey: source)
            return samples
        }
        coreDecodeTasks[source] = task
        return try await task.value
    }

    private func coreMask(_ ids: Set<String>, names: [String]) -> Set<Int> {
        Set(names.indices.filter { index in
            let name = names[index]
            return ids.contains(name == "LFE" ? ADMObjectPosition.lfeID : "CoreMeter." + name)
        })
    }

    func applyCoreMonitoring() {
        guard let file, let samples = cachedCore(file: file, presentation: isAC4AJOC ? activeAC4PresentationIndex : nil) else { return }
        let muted = coreMask(objectMonitor.coreMuted, names: samples.names)
        let solo = coreMask(objectMonitor.coreSolo, names: samples.names)
        if monitoringCompatibilityCore && (!muted.isEmpty || !solo.isEmpty) {
            if let pcm {
                pcm.lock.withLock {
                    pcm.setChannels(muted: muted, solo: solo)
                    pcm.coreDisabledChannels = Set(samples.names.indices.filter { muted.contains($0) || (!solo.isEmpty && !solo.contains($0)) })
                }
            }
        } else if playing {
            play(from: elapsed, initiallyPaused: paused, preservingObjects: true)
        }
    }

    private func playTrueHDHeadphones(from start: Double, initiallyPaused: Bool) {
        let state = PlaybackPCM(names: ["L", "R"], playbackSource: .rendered)
        state.volume = Float(volume)
        state.outputMuted = outputMuted
        state.outputSolo = outputSolo
        state.paused = initiallyPaused
        pcm = state
        playing = true
        paused = initiallyPaused
        isDecoding = true
        monitoringCore = true
        objectPlaybackStart = start
        status = "正在渲染 TrueHD 双耳音频…"
        let id = generation
        trueHDHeadphoneTask = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                guard let capture = try await self?.sharedTrueHDSpatialCapture() else { return }
                let rate = capture.elements.sampleRate
                let startFrame = Int64(start * rate)
                let startPlayback: @Sendable () -> Void = { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.generation == id else { return }
                        if self.duration <= 0 { self.duration = capture.elements.overview.duration }
                        self.startAudio(state, objects: nil, session: nil, rate: rate, id: id, start: start, forceStereo: true)
                    }
                }
                var renderedFrames: Int64 = 0
                var started = false
                try TrueHDHeadphoneRenderer.render(capture) { buffer in
                    let frames = Int(buffer.frameLength)
                    let skip = Int(min(Int64(frames), max(0, startFrame - renderedFrames)))
                    renderedFrames += Int64(frames)
                    guard skip < frames else { return }
                    let channels = buffer.floatChannelData!
                    var values = [Float](repeating: 0, count: (frames - skip) * 2)
                    for frame in skip..<frames {
                        let offset = (frame - skip) * 2
                        values[offset] = channels[0][frame]
                        values[offset + 1] = channels[1][frame]
                    }
                    while !state.push(values) {
                        try Task.checkCancellation()
                        if state.lock.withLock({ state.stopped }) { throw CancellationError() }
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    if !started && state.availableFrames >= Int(rate * 0.2) {
                        started = true
                        startPlayback()
                    }
                }
                guard state.availableFrames > 0 || started else { throw CocoaError(.fileReadCorruptFile) }
                state.lock.withLock { state.ended = true }
                if !started { startPlayback() }
            } catch is CancellationError {
                return
            } catch {
                let message = error.localizedDescription
                await MainActor.run { [weak self] in
                    guard let self, self.generation == id else { return }
                    self.stop(preservingObjects: true)
                    self.status = "TrueHD 双耳渲染失败：" + message
                }
            }
        }
    }

    private func startCorePlayback(_ samples: CoreMeterSamples, at start: Double, paused initiallyPaused: Bool, elementMonitoring: Bool = false) {
        let state = PlaybackPCM(names: samples.names, playbackSource: elementMonitoring ? .objects : .core)
        let muted = elementMonitoring ? effectiveTrueHDElementMute : coreMask(objectMonitor.coreMuted, names: samples.names)
        let solo = elementMonitoring ? trueHDElementSolo : coreMask(objectMonitor.coreSolo, names: samples.names)
        state.setChannels(muted: muted, solo: solo)
        state.coreDisabledChannels = Set(samples.names.indices.filter { muted.contains($0) || (!solo.isEmpty && !solo.contains($0)) })
        state.volume = Float(volume)
        state.outputMuted = outputMuted
        state.outputSolo = outputSolo
        state.paused = initiallyPaused
        pcm = state
        playing = true
        paused = initiallyPaused
        monitoringCore = true
        monitoringTrueHDElements = elementMonitoring
        monitoringCompatibilityCore = !elementMonitoring
        objectPlaybackStart = start
        let id = generation
        let compatibilityLayout = isTrueHDAtmos && !elementMonitoring
            ? RenderLayout.supported.first { $0.name == trueHDCompatibilityLayout } : nil
        let bytesPerFrame = samples.names.count * 4
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let reader = try FileHandle(forReadingFrom: samples.pcm.url)
                defer { try? reader.close() }
                try reader.seek(toOffset: UInt64(start * samples.sampleRate) * UInt64(bytesPerFrame))
                var started = false
                while !state.lock.withLock({ state.stopped }) {
                    let data = reader.readData(ofLength: 4096 * bytesPerFrame)
                    if data.isEmpty {
                        guard started else { throw CocoaError(.fileReadCorruptFile) }
                        state.lock.withLock { state.ended = true }
                        return
                    }
                    let values = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
                    while !state.push(values) {
                        if state.lock.withLock({ state.stopped }) { return }
                        Thread.sleep(forTimeInterval: 0.005)
                    }
                    if !started {
                        started = true
                        Task { @MainActor in
                            self?.startAudio(state, objects: nil, session: nil, rate: samples.sampleRate, id: id, start: start, forceStereo: elementMonitoring,
                                             monitoringLayout: compatibilityLayout)
                        }
                    }
                }
            } catch {
                Task { @MainActor in
                    guard let self, self.generation == id else { return }
                    self.stop()
                    self.status = "基础层监听失败：" + error.localizedDescription
                }
            }
        }
    }

    private func playSpeakerStream(file: URL, start: Double, initiallyPaused: Bool,
                                   using decoder: RenderEngine? = nil) {
        guard let session = decodedSession(for: file, at: start, using: decoder) else { status = "内置空间音频解码引擎缺失。"; return }
        session.requestPlayback(until: start + pcmPlaybackLookahead)
        let state = PlaybackPCM(names: names, playbackSource: .rendered)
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
        let nativeObjects = session.mpegHLayout != nil && session.mpegHEngine == .mpegh3ddc
        if nativeObjects { session.setNativeObjects(muted: objectMonitor.muted, solo: objectMonitor.solo) }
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
                    let source = PlaybackPCM(names: sourceNames, playbackSource: .objects)
                    source.setChannels(muted: initialMuted, solo: initialSolo)
                    source.volume = initialVolume
                    source.paused = initiallyPaused
                    source.outputMuted = initialOutputMuted; source.outputSolo = initialOutputSolo
                    sourceState = source
                }
                if cursor == nil { cursor = max(snapshot.origin, Int64(start * snapshot.rate)) }
                let position = cursor!
                if nativeObjects && state.availableFrames >= 2048 {
                    Thread.sleep(forTimeInterval: 0.003)
                    continue
                }
                let available = min(Int64(nativeObjects ? 1024 : 4096), snapshot.frames - position)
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
                    try reader?.seek(toOffset: UInt64((position - snapshot.origin) * Int64(state.channels * 4)))
                    let data = try reader?.read(upToCount: Int(available) * state.channels * 4) ?? Data()
                    guard data.count == Int(available) * state.channels * 4 else { throw CocoaError(.fileReadCorruptFile) }
                    var values = data.withUnsafeBytes { bytes in
                        if session.isIntegerPCM {
                            return bytes.bindMemory(to: Int32.self).map { Float(Int32(littleEndian: $0)) / 2_147_483_648 }
                        }
                        return Array(bytes.bindMemory(to: Float.self))
                    }
                    if nativeObjects {
                        let (objectMute,objectSolo) = session.selectedObjects
                        try session.applyObjectControls(&values, at: position, muted: objectMute, solo: objectSolo)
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

    private func startAudio(_ state: PlaybackPCM, objects: PlaybackPCM?, session: PlaybackDecodeSession?, rate: Double, id: UUID, start: Double, forceStereo: Bool = false,
                            monitoringLayout: RenderLayout? = nil) {
        guard generation == id else { return }
        if let session { startupTimings.merge(session.startupTimings) { _, latest in latest } }
        if isADMObjectInput, let objectSession {
            let availableDuration = objectSession.snapshot(at: start).availableUntil
            // AC-4 publishes a short playable prefix before the complete A-JOC
            // timeline has been buffered. Preserve the container duration so
            // transport seeks can target samples beyond that initial window.
            if duration <= 0, objectSession.snapshot(at: start).finished { duration = availableDuration }
        }
        startupTimings["engineSetup"] = Date.timeIntervalSinceReferenceDate
        let audio = AVAudioEngine()
        let requestedLayout = monitoringLayout ?? outputChannelLayout
        let channelMap = Self.outputChannelMap(from: state.names, to: requestedLayout.exportChannelNames)
        let useSystem = allowsSystemMultichannel && !forceStereo && audioOutput == .speakerLayout
            && !isAC4AJOC && requestedLayout.channels > 2 && channelMap.allSatisfy { $0 >= 0 }
            && !state.lock.withLock { state.followsADM }
        let systemOutput = useSystem ? SystemMultichannelPlayback(layout: requestedLayout, rate: rate) : nil
        if useSystem && systemOutput == nil {
            state.lock.withLock { state.paused = true; state.stopped = true }
            playing = false
            paused = true
            isDecoding = false
            status = "Apple 系统空间音频渲染器初始化失败"
            logPlayback("系统空间音频渲染器初始化失败 · \(requestedLayout.name)", level: .error)
            return
        }
        let stereoLayout = RenderLayout(name: "2.0", channels: 2,
                                        channelOrder: "L, R", hasStandardWaveMask: false)
        #if BINAURAL_APP
        let outLayout = stereoLayout
        let controller = BinauralAudioController.shared
        state.lock.withLock { state.binauralPending = true }
        #else
        if offersAC4SpeakerRenderer && ac4SpeakerDevice != 0 && !forceStereo {
            var device = ac4SpeakerDevice
            guard let unit = audio.outputNode.audioUnit,
                  AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global,
                                       0, &device, UInt32(MemoryLayout<AudioDeviceID>.size)) == noErr else {
                stop()
                status = "无法连接所选多声道输出设备。"
                return
            }
        }
        let deviceChannels = audio.outputNode.outputFormat(forBus: 0).channelCount
        let outLayout = forceStereo || requestedLayout.channels > deviceChannels ? stereoLayout : requestedLayout
        if offersAC4SpeakerRenderer && !forceStereo {
            logPlayback("Core Audio 设备输出 \(deviceChannels) 路 · 请求 \(requestedLayout.channels) 路")
        }
        #endif
        guard let format = Self.makeLayoutFormat(channels: outLayout.channels, rate: rate) else {
            status = "无法创建 \(outLayout.channels) 声道输出格式。"
            isDecoding = false
            return
        }
        state.applyGainTest(gainTest)
        objects?.applyGainTest(gainTest)
        objectPCM = objects
        objects?.lock.withLock {
            objects?.paused = paused; objects?.volume = Float(volume)
            objects?.outputMuted = outputMuted; objects?.outputSolo = outputSolo
            // ADM BWF 实际是从这个环出声的，必须一并设置增益。
            // 之前只给 state 设了 outputGain，这里保持默认 1.0，
            // 所以调整增益对 ADM BWF 完全无效。
            objects?.outputGain = PlaybackAudioOutput.playbackGain(for: audioOutput)
        }
        sampleRate = rate
        if isAudioVivid || !isSpeakerOnly { refreshObjects(at: start) }
        if fadeInNextEngine {
            state.fadeInFrames = max(1, Int(rate * 0.15))
            state.fadeInRemaining = state.fadeInFrames
            fadeInNextEngine = false
        }
        func track(for layout: RenderLayout) -> PCMRenderInput.Track {
            PCMRenderInput.Track(state: state, objects: objects,
                                 channelMap: Self.outputChannelMap(from: state.names, to: layout.exportChannelNames))
        }
        var outputLayout = outLayout
        if let systemOutput {
            engine?.stop()
            engine = nil
            source = nil
            pcmRenderInput = nil
            #if BINAURAL_APP
            headphoneOutput?.cancel()
            headphoneOutput = nil
            deviceSubscription = nil
            state.lock.withLock { state.binauralPending = false }
            #endif
            // System multichannel PCM uses the requested +13 dB compensation.
            state.lock.withLock { state.outputGain = PlaybackAudioOutput.systemMultichannelGain }
            systemMultichannel = systemOutput
            outputLayout = requestedLayout
        } else if let current = pcmRenderInput, engine?.isRunning == true,
           current.layout == outLayout, current.format.isEqual(format) {
            current.queueTrack(track(for: outLayout))
        } else {
            #if BINAURAL_APP
            headphoneOutput?.cancel()
            headphoneOutput = nil
            deviceSubscription = nil
            #endif
            engine?.stop()
            let input = PCMRenderInput(format: format, layout: outLayout, track: track(for: outLayout))
            #if BINAURAL_APP
            let output = PlayerBinauralOutput(rate: Int(rate))
            let node = output.node(format)
            if controller.config.device != 0 {
                do { try PlayerBinauralOutput.route(audio.outputNode, controller.config.device) }
                catch { controller.config.device = 0; controller.message = "所选设备不可用，已恢复系统默认输出。" }
            }
            audio.attach(node)
            audio.connect(node, to: audio.mainMixerNode, format: format)
            do { try audio.start() }
            catch { stop(); status = error.localizedDescription; return }
            engine = audio
            source = node
            headphoneOutput = output
            pcmRenderInput = input
            deviceSubscription = controller.$config.map(\.device).removeDuplicates().dropFirst().sink { [weak self, weak audio] device in
                guard let self, let audio, self.engine === audio else { return }
                do {
                    try PlayerBinauralOutput.route(audio.outputNode, device)
                    if !audio.isRunning { try audio.start() }
                } catch { controller.message = error.localizedDescription }
            }
            output.start(sources: {
                let current = input.advanceIfDrained() ?? input.currentTrack()
                let next = input.nextTrack()
                return ((current.state, current.objects), next.map { ($0.state, $0.objects) })
            }, failure: { [weak self, weak output] reason in
                guard let self, let output, self.headphoneOutput === output else { return }
                self.stop()
                self.status = "双耳渲染失败：" + reason
            })
            #else
            var selectedInput = input
            var node = Self.makeSourceNode(input: input)
            audio.attach(node)
            audio.connect(node, to: outLayout.channels > 2 ? audio.outputNode : audio.mainMixerNode, format: format)
            do {
                try audio.start()
            } catch {
                guard outLayout.channels > 2,
                      let stereoFormat = Self.makeLayoutFormat(channels: 2, rate: rate) else {
                    stop()
                    status = error.localizedDescription
                    return
                }
                audio.stop()
                audio.detach(node)
                selectedInput = PCMRenderInput(format: stereoFormat, layout: stereoLayout, track: track(for: stereoLayout))
                node = Self.makeSourceNode(input: selectedInput)
                audio.attach(node)
                audio.connect(node, to: audio.mainMixerNode, format: stereoFormat)
                do {
                    try audio.start()
                } catch {
                    stop()
                    status = error.localizedDescription
                    return
                }
                outputLayout = stereoLayout
            }
            engine = audio
            source = node
            pcmRenderInput = selectedInput
            #endif
        }
        startupTimings["engineReady"] = Date.timeIntervalSinceReferenceDate
        seeking = false
        if systemOutput != nil {
            outputLayoutNote = "\(outputLayout.name) 多声道 PCM · 系统空间音频"
        } else {
            #if BINAURAL_APP
            outputLayoutNote = "双耳渲染 · 2.0"
            #else
            if outputLayout.channels > 2 {
                outputLayoutNote = "\(outputLayout.name) 多声道 PCM（\(outputLayout.channels) 声道）"
            } else if requestedLayout.channels > 2 {
                outputLayoutNote = deviceChannels < requestedLayout.channels
                    ? "设备支持 \(deviceChannels) 路 · 已下混为 2.0"
                    : "所选 \(requestedLayout.name) · 已下混为 2.0 立体声"
            } else {
                outputLayoutNote = "2.0 立体声"
            }
            #endif
        }
        // 解码阶段在首个可播放 PCM 到达后结束；后续状态属于播放/缓冲。
        isDecoding = false
        objectMonitor.isPreparingSeek = false
        preparationTimer?.invalidate(); preparationTimer = nil
        status = paused
            ? "已暂停"
            : "播放中 · \(isSpeakerOnly ? playbackFormatTitle : playbackEngineTitle) · \(outputLayoutNote)"
        logPlayback("PCM 输出已就绪 · \(Int(rate)) Hz · \(outputLayoutNote)")
        lastPlaybackMaintenance = -Double.infinity
        lastSystemMultichannelProgressAt = Date.timeIntervalSinceReferenceDate
        lastSystemMultichannelPlayedFrames = -1
        didLogSystemMultichannelStall = false
        var didLogSystemMultichannelFlow = false
        let systemMultichannelStartedAt = Date.timeIntervalSinceReferenceDate
        let meterTimer = Timer(timeInterval: SpatialAudioRefresh.interval, repeats: true) { [weak self] _ in
            // This timer is registered only on RunLoop.main. Execute in that
            // callback, rather than queuing a second actor task for each tick.
            MainActor.assumeIsolated {
                guard let self, self.generation == id else { return }
                if let system = self.systemMultichannel {
                    do {
                        try system.update(paused: self.paused) { count, buffers in
                            Self.renderPCM(
                                .init(state: state, objects: objects, channelMap: channelMap),
                                count: count, into: buffers
                            )
                        }
                    } catch {
                        self.logPlayback("系统多声道播放失败 · " + error.localizedDescription)
                        self.elapsed = start + Double(system.playedFrames) / rate
                        system.stop()
                        self.systemMultichannel = nil
                        state.lock.withLock { state.paused = true; state.stopped = true }
                        self.timer?.invalidate()
                        self.timer = nil
                        self.playing = false
                        self.paused = true
                        self.status = "系统空间音频播放失败 · " + error.localizedDescription
                        return
                    }
                }
                let (renderedFrames, sourceFinished) = self.refreshMeters(from: state)
                let frames = self.systemMultichannel?.playedFrames ?? renderedFrames
                if let system = self.systemMultichannel {
                    let now = Date.timeIntervalSinceReferenceDate
                    if !didLogSystemMultichannelFlow && now - systemMultichannelStartedAt >= 1 {
                        let source = state.lock.withLock {
                            "源已消费=\(state.frames)帧，暂停=\(state.paused)，停止=\(state.stopped)，输出峰值=\(String(format: "%.5f", state.outputPeaks.max() ?? 0))，削波通道=\(state.outputAlarms.count)"
                        }
                        self.logPlayback("系统多声道链路诊断 · \(system.diagnosticSummary) · PCM环剩余=\(state.availableFrames)帧 · \(source)")
                        didLogSystemMultichannelFlow = true
                    }
                    if frames > self.lastSystemMultichannelPlayedFrames {
                        self.lastSystemMultichannelPlayedFrames = frames
                        self.lastSystemMultichannelProgressAt = now
                        self.didLogSystemMultichannelStall = false
                    } else if system.playedFrames > 0, !self.paused,
                              now - self.lastSystemMultichannelProgressAt > 0.5,
                              !self.didLogSystemMultichannelStall {
                        let source = state.lock.withLock {
                            "PCM已消费=\(state.frames)帧，暂停=\(state.paused)，停止=\(state.stopped)，结束=\(state.ended)，输出峰值=\(String(format: "%.4f", state.outputPeaks.max() ?? 0))，削波通道=\(state.outputAlarms.count)"
                        }
                        self.logPlayback("系统多声道停滞 · \(system.diagnosticSummary) · 源环剩余=\(state.availableFrames)帧 · \(source)", level: .error)
                        self.didLogSystemMultichannelStall = true
                    }
                }
                let finished = sourceFinished && (self.systemMultichannel?.isDrained ?? true)
                let elapsed = start + Double(frames) / rate
                let uiTime = self.duration > 0 ? min(elapsed, self.duration) : elapsed
                self.elapsed = uiTime
                if self.monitoringTrueHDElements && self.objectMonitor.muteBedObjects {
                    let muted = self.effectiveTrueHDElementMute
                    let solo = self.trueHDElementSolo
                    state.lock.withLock { state.setChannels(muted: muted, solo: solo) }
                }
                if self.isMPEGH, let timeline = session?.mpegHObjectTimeline {
                    let positions = timeline.positions(at: uiTime)
                    if !positions.isEmpty {
                        let kind: MPEGHSignalKind = timeline.hasBed ? .mixed : .objects
                        if self.mpegHSignalKind != kind { self.mpegHSignalKind = kind }
                        if session?.mpegHEngine == .mpegh3ddc {
                            self.objectMonitor.updateLevels(positions)
                            self.objectMonitor.isPreparingSeek = false
                        }
                        self.objectMonitor.positions = positions
                    }
                }
                if self.isAudioVivid || !self.isSpeakerOnly { self.refreshObjects(at: uiTime) }
                if frames > 0, self.startupTimings["firstOutput"] == nil {
                    self.startupTimings["firstOutput"] = Date.timeIntervalSinceReferenceDate
                }
                // 直通时引擎只供电平，它的缓冲耗尽不代表歌曲结束，
                // 结束判定交给 AVPlayer 那条定时器。
                let canQueuePCM: Bool
                if let file = self.file, let index = self.files.firstIndex(of: file),
                   index + 1 < self.files.count {
                    let next = self.files[index + 1]
                    canQueuePCM = !self.paused && self.systemMultichannel == nil
                        && self.inputFormat == "E-AC-3 JOC"
                        && self.metadata[next]?.audioFormat == "E-AC-3 JOC"
                        && self.preferredAudioOutput != .atmosPassthrough
                        && self.decodedSessions.contains { $0.file == next && $0.snapshot.frames > 4096 }
                        && self.objectSessions.contains { $0.file == next && $0.audio.snapshot.frames > 4096 }
                } else {
                    canQueuePCM = false
                }
                // The decoder can finish up to a full ring ahead of the
                // speakers. Keep the current page until its audible tail.
                let handoffLeadFrames = (self.pcmRenderInput?.crossfadeFrames ?? 0) + Int(rate * 0.08)
                if canQueuePCM && state.availableFrames <= handoffLeadFrames
                    && state.lock.withLock({ state.ended }) {
                    self.retainingPCMEngine = true
                    defer { self.retainingPCMEngine = false }
                    self.nextTrack()
                    return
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
                if self.monitoringCore {
                    self.prepareNextTrack()
                    return
                }
                let objects = self.objectSession?.audio.snapshot
                let metadata = session == nil ? self.objectSession?.snapshot(at: elapsed) : nil
                let decoded = session?.snapshot ?? PlaybackDecodeSession.Snapshot(rate: objects?.rate ?? rate, frames: objects?.frames ?? 0,
                                                                                  finished: metadata?.finished ?? false, error: metadata?.error)
                let progress = decoded.finished && decoded.error == nil ? 1 :
                    (self.duration > 0 ? min(1, Double(decoded.frames) / rate / self.duration) : 0)
                if self.decodeProgress != progress { self.decodeProgress = progress }
                if self.isSpeakerOnly && decoded.finished && decoded.error == nil && (!self.isTrueHDInput || self.duration <= 0) {
                    let duration = Double(decoded.frames) / rate
                    if self.duration != duration { self.duration = duration }
                }
                session?.requestPlayback(until: elapsed + self.pcmPlaybackLookahead)
                self.meterDecodeSession?.requestPlayback(until: elapsed + self.pcmPlaybackLookahead)
                self.objectSession?.requestPlayback(until: elapsed + self.playbackLookahead)
                self.prepareNextTrack()
            }
        }
        timer = meterTimer
        RunLoop.main.add(meterTimer, forMode: .common)
    }

    // Core Audio invokes this block on its render thread. Construct it outside
    // MainActor so Swift 6 does not insert a main-executor assertion there.
    /// 源通道到输出通道的映射：按通道名对上布局位置。
    /// 多声道输出时用它把每个源通道写到对应扬声器缓冲；
    /// 对不上的源通道在立体声下混时由 render 的权重处理。
    private nonisolated static func outputChannelMap(from sourceNames: [String],
                                                     to layoutNames: [String]) -> [Int] {
        layoutNames.map { name in
            sourceNames.firstIndex(of: name) ?? -1
        }
    }

    /// 按通道数生成带显式声道布局的格式。
    /// 多声道必须给出 layoutTag，否则 AVAudioEngine 不接受该格式。
    nonisolated static func makeLayoutFormat(channels: Int, rate: Double) -> AVAudioFormat? {
        guard channels > 0, channels <= Int(UInt32.max), rate.isFinite, rate > 0 else { return nil }
        let tag: AudioChannelLayoutTag?
        switch channels {
        case 1: tag = kAudioChannelLayoutTag_Mono
        case 2: tag = kAudioChannelLayoutTag_Stereo
        case 3: tag = kAudioChannelLayoutTag_MPEG_3_0_A
        case 4: tag = kAudioChannelLayoutTag_MPEG_4_0_A
        case 5: tag = kAudioChannelLayoutTag_MPEG_5_0_A
        case 6: tag = kAudioChannelLayoutTag_MPEG_5_1_A
        case 7: tag = kAudioChannelLayoutTag_MPEG_6_1_A
        case 8: tag = kAudioChannelLayoutTag_MPEG_7_1_C
        default: tag = nil
        }
        if let tag, let layout = AVAudioChannelLayout(layoutTag: tag) {
            return AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
        }
        // 非常规声道数（如 9.1.6 的 16 路）：按通道数分配描述数组再填，
        // 不能只传 mNumberChannelDescriptions = 0，那会让系统读到无效内存。
        let descriptions = (0..<channels).map { index in
            AudioChannelDescription(
                mChannelLabel: kAudioChannelLabel_Unknown,
                mChannelFlags: AudioChannelFlags(),
                mCoordinates: (0, 0, 0))
        }
        let byteSize = MemoryLayout<AudioChannelLayout>.size
            + (channels - 1) * MemoryLayout<AudioChannelDescription>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: byteSize,
                                                   alignment: MemoryLayout<AudioChannelLayout>.alignment)
        defer { raw.deallocate() }
        let header = raw.assumingMemoryBound(to: AudioChannelLayout.self)
        header.pointee.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions
        header.pointee.mNumberChannelDescriptions = UInt32(channels)
        let listStart = raw.advanced(by: MemoryLayout<AudioChannelLayout>.size
                                        - MemoryLayout<AudioChannelDescription>.size)
        let list = listStart.assumingMemoryBound(to: AudioChannelDescription.self)
        for (index, description) in descriptions.enumerated() {
            list.advanced(by: index).pointee = description
        }
        let desc = AVAudioChannelLayout(layout: header)
        return AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: desc)
    }

    private nonisolated static func makeSourceNode(input: PCMRenderInput) -> AVAudioSourceNode {
        AVAudioSourceNode(format: input.format) { _, _, count, list in
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            for buffer in buffers {
                if let data = buffer.mData { memset(data, 0, Int(buffer.mDataByteSize)) }
            }
            let track = input.advanceIfDrained() ?? input.currentTrack()
            let produced = renderPCM(track, count: Int(count), into: buffers)
            if let next = input.nextTrack(), produced > 0,
               track.state.lock.withLock({ track.state.ended }) {
                let remaining = track.state.availableFrames
                let overlap = min(produced, max(0, input.crossfadeFrames - remaining))
                if overlap > 0, next.state.availableFrames >= overlap {
                    let offset = produced - overlap
                    for channel in buffers.indices {
                        guard let samples = buffers[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
                        input.crossfadeScratch.advanced(by: channel * input.crossfadeFrames)
                            .update(from: samples.advanced(by: offset), count: overlap)
                    }
                    let mixed = renderPCM(next, count: overlap, into: buffers, offset: offset)
                    for channel in buffers.indices {
                        guard let samples = buffers[channel].mData?.assumingMemoryBound(to: Float.self) else { continue }
                        let previous = input.crossfadeScratch.advanced(by: channel * input.crossfadeFrames)
                        for frame in 0..<mixed {
                            let weight = Float(input.crossfadeFrames - remaining - overlap + frame + 1)
                                / Float(input.crossfadeFrames)
                            samples[offset + frame] = previous[frame] * (1 - weight) + samples[offset + frame] * weight
                        }
                    }
                }
            }
            if produced < Int(count), let next = input.advanceIfDrained() {
                _ = renderPCM(next, count: Int(count) - produced, into: buffers, offset: produced)
            }
            return noErr
        }
    }

    private nonisolated static func renderPCM(_ track: PCMRenderInput.Track, count: Int,
                                               into buffers: UnsafeMutableAudioBufferListPointer,
                                               offset: Int = 0) -> Int {
        let state = track.state
        let objects = track.objects
        let followsADM = objects != nil && state.lock.withLock { state.followsADM }
        let source = followsADM ? objects! : state
        let other = followsADM ? state : objects

        if offset == 0 {
            // Fade-in is only used when switching away from system playback.
            defer { state.applyPlaybackFade(to: buffers, frames: count, source: source) }
            return renderPCMSource(source, other: other, map: track.channelMap,
                                   count: count, into: buffers, offset: offset)
        }
        return renderPCMSource(source, other: other, map: track.channelMap,
                               count: count, into: buffers, offset: offset)
    }

    private nonisolated static func renderPCMSource(_ source: PlaybackPCM, other: PlaybackPCM?,
                                                     map: [Int], count: Int,
                                                     into buffers: UnsafeMutableAudioBufferListPointer,
                                                     offset: Int) -> Int {
        let produced: Int
        if buffers.count > 2, map.count == buffers.count {
            produced = source.renderMultichannel(count, buffers, map: map, offset: offset)
        } else {
            let ready = min(count, source.availableFrames, other?.availableFrames ?? count)
            guard ready > 0, !source.lock.withLock({ source.paused || source.stopped }) else { return 0 }
            source.render(ready, buffers, offset: offset)
            produced = ready
        }
        if produced > 0 { other?.discard(produced) }
        return produced
    }
}
