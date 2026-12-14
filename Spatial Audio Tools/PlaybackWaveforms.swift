import Accelerate
import Combine
import AVFoundation
import SwiftUI

struct PlaybackWaveformOverview: Sendable {
    let names: [String]
    let peaks: [[Float]]
    let duration: Double
    var objectIDs: [String] = []

    func adding(_ next: Self) -> Self {
        guard duration == next.duration, !objectIDs.isEmpty,
              peaks.first?.count == next.peaks.first?.count else { return next }
        var names = names
        var ids = objectIDs
        var peaks = peaks
        for (track, id) in next.objectIDs.enumerated() {
            if let existing = ids.firstIndex(of: id) {
                for bin in peaks[existing].indices {
                    peaks[existing][bin] = max(peaks[existing][bin], next.peaks[track][bin])
                }
            } else {
                ids.append(id)
                names.append(next.names[track])
                peaks.append(next.peaks[track])
            }
        }
        return Self(names: names, peaks: peaks, duration: duration, objectIDs: ids)
    }

    static func read(_ url: URL, channelNames: [String], onProgress: (@Sendable (Self) -> Void)? = nil) throws -> Self? {
        if let adm = try ADMBWFInput(url: url) {
            let pcm = try adm.preparePlayback()
            let names = pcm.timeline.tracks.map(\.name) + pcm.beds.map(\.name) + (pcm.hasLFE ? ["LFE"] : [])
            let ids = pcm.timeline.tracks.map(\.id) + pcm.beds.map(\.id) + (pcm.hasLFE ? [ADMObjectPosition.lfeID] : [])
            return try scan(names: names, frames: pcm.frameCount, rate: Double(pcm.sampleRate),
                            objectIDs: ids, onProgress: onProgress) { count, consume in
                let samples = try pcm.readFrames(startFrame: consume.frame, count: count)
                samples.withUnsafeBufferPointer { samples in
                    guard let base = samples.baseAddress else { return }
                    for channel in names.indices { consume.peak(channel, base + channel, names.count) }
                }
            }
        }
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let channels = Int(file.processingFormat.channelCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8192) else { return nil }
        let names = (0..<channels).map { channelNames.indices.contains($0) ? channelNames[$0] : "声道 \($0 + 1)" }
        return try scan(names: names, frames: file.length, rate: file.processingFormat.sampleRate, onProgress: onProgress) { count, consume in
            try file.read(into: buffer, frameCount: AVAudioFrameCount(count))
            guard buffer.frameLength == AVAudioFrameCount(count), let samples = buffer.floatChannelData else {
                throw CocoaError(.fileReadCorruptFile)
            }
            for channel in names.indices { consume.peak(channel, samples[channel], 1) }
        }
    }

    static func decoded(_ session: ADMVisualizationSession, duration: Double) throws -> Self? {
        let audio = session.audio.waveformWindows()
        guard duration.isFinite, duration > 0, audio.rate > 0,
              let channels = audio.peaks.first?.count, channels > 0 else { return nil }
        let tracks = session.waveformTracks
        let hasLFE = session.audio.snapshot.hasLFE
        let ids = tracks.map(\.id) + (hasLFE ? [ADMObjectPosition.lfeID] : [])
        let names = tracks.map(\.name) + (hasLFE ? ["LFE"] : [])
        guard ids.count == channels else { return nil }
        let bins = 900
        var peaks = Array(repeating: Array(repeating: Float.zero, count: bins), count: channels)
        for (window, values) in audio.peaks.enumerated() {
            try Task.checkCancellation()
            let seconds = (Double(audio.origin) + Double(window) * Double(audio.framesPerWindow)) / audio.rate
            guard seconds < duration else { break }
            let bin = min(bins - 1, Int(seconds / duration * Double(bins)))
            let end = min(bins - 1, Int(min(duration, seconds + Double(audio.framesPerWindow) / audio.rate) / duration * Double(bins)))
            for channel in values.indices {
                for column in bin...end {
                    peaks[channel][column] = max(peaks[channel][column], values[channel])
                }
            }
        }
        return Self(names: names, peaks: peaks, duration: duration, objectIDs: ids)
    }

    private static func scan(names: [String], frames: Int64, rate: Double,
                             objectIDs: [String] = [],
                             onProgress: (@Sendable (Self) -> Void)? = nil,
                             read: (Int, (frame: Int64, peak: (Int, UnsafePointer<Float>, Int) -> Void)) throws -> Void) throws -> Self? {
        guard !names.isEmpty, frames > 0, rate > 0 else { return nil }
        let columns = min(900, Int(frames))
        // Cap work between cancellation checks for wide ADM files as well as stereo.
        let maxBatchFrames = max(1, min(8192, 65_536 / names.count))
        var peaks = Array(repeating: Array(repeating: Float.zero, count: columns), count: names.count)
        var frame: Int64 = 0
        var nextPreview = 0.5
        let duration = Double(frames) / rate
        for column in 0..<columns {
            let end = Int64(column + 1) * frames / Int64(columns)
            while frame < end {
                try Task.checkCancellation()
                let count = Int(min(Int64(maxBatchFrames), end - frame))
                try read(count, (frame, { channel, samples, stride in
                    var peak: Float = 0
                    vDSP_maxmgv(samples, stride, &peak, vDSP_Length(count))
                    if peak.isFinite { peaks[channel][column] = max(peaks[channel][column], min(1, peak)) }
                }))
                frame += Int64(count)
            }
            let coverage = Double(frame) / rate
            if let onProgress, coverage >= nextPreview {
                onProgress(Self(names: names, peaks: peaks, duration: duration, objectIDs: objectIDs))
                if coverage >= 15 { Thread.sleep(forTimeInterval: 0.1) }
                nextPreview = coverage < 15 ? min(15, coverage + 2) : coverage + 2
            }
        }
        return Self(names: names, peaks: peaks, duration: duration, objectIDs: objectIDs)
    }
}

struct PlaybackWaveformContext {
    let overview: PlaybackWaveformOverview?
    let clock: PlaybackClockState
    let active: Bool
    let seek: (Double) -> Void
}

@MainActor private struct PlaybackWaveformContextKey: EnvironmentKey {
    @MainActor static let defaultValue: PlaybackWaveformContext? = nil
}

@MainActor extension EnvironmentValues {
    var playbackWaveformContext: PlaybackWaveformContext? {
        get { self[PlaybackWaveformContextKey.self] }
        set { self[PlaybackWaveformContextKey.self] = newValue }
    }
}

actor WaveformAnalyzer {
    static let shared = WaveformAnalyzer()

    func analyzeDecoded(_ source: ADMVisualizationSession, duration: Double) throws -> PlaybackWaveformOverview? {
        try PlaybackWaveformOverview.decoded(source, duration: duration)
    }

    func analyze(_ file: URL, channelNames: [String],
                 onProgress: @escaping @Sendable (PlaybackWaveformOverview) -> Void) throws -> PlaybackWaveformOverview? {
        try Task.checkCancellation()
        return try PlaybackWaveformOverview.read(file, channelNames: channelNames, onProgress: onProgress)
    }
}

struct PlaybackWaveforms: View {
    let file: URL?
    let channelNames: [String]
    let objectState: ADMMonitorState
    let pages: [PlaybackTrackPage]
    var pbdePlayer: PlaybackModel?
    var spatialElements: AnyView?
    var lfeInObjects: Bool
    let decodedSource: ADMVisualizationSession?
    let duration: Double
    let active: Bool
    let playbackRunning: Bool
    let clock: PlaybackClockState
    let seek: (Double) -> Void
    let meters: AnyView
    var coreMeters: AnyView?
    var meterOnly = false
    var showsWaveformProgress = false
    var prefersStereoMeters = false
    var reorderGesture: AnyGesture<DragGesture.Value>?
    @State private var expanded = true
    @State private var showsAllChannels = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var group = PlaybackTrackPage.object
    private var visibleGroup: PlaybackTrackPage {
        pages.contains(group) ? group : (prefersStereoMeters && pages.contains(.core) ? .core : pages.first ?? .meters)
    }
    @State private var overviews: [URL: PlaybackWaveformOverview] = [:]
    @State private var unavailableFile: URL?
    private var overview: PlaybackWaveformOverview? { file.flatMap { overviews[$0] } }
    private struct AnalysisID: Equatable {
        let file: URL?
        let source: ObjectIdentifier?
        let duration: Double
    }

    private var analysisID: AnalysisID {
        AnalysisID(file: analysisFile, source: decodedSource.map(ObjectIdentifier.init),
                   duration: decodedSource == nil ? 0 : duration)
    }
    private var analysisFile: URL? { active && !meterOnly ? file : nil }
    @State private var analysisGeneration = UUID()
    @State private var analysisInProgress = false
    @State private var analyzedFiles: Set<URL> = []
    @AppStorage("playbackObjectMonitorStyle") private var monitorStyle: ObjectMonitorStyle = .dolbyAtmosRenderer
    @AppStorage("playbackObjectMonitorShowsColors") private var showsObjectColors = false
    private let nameWidth: CGFloat = 124

    private var status: String {
        guard let file else { return "选择音频后显示波形" }
        if decodedSource != nil { return "等待对象音频解码" }
        if unavailableFile == file { return "此音频暂无法读取波形" }
        return "正在读取音轨波形…"
    }

    var body: some View {
        PlaybackSection(title: "通道列表", expanded: $expanded, reorderGesture: reorderGesture,
                        headerAccessory: AnyView(trackModePicker), trailingAccessory: AnyView(channelDisclosure)) {
            if showsAllChannels {
                channelList
            } else {
                ScrollView { channelList }
                    .frame(height: 212)
            }
        }
        .modifier(PlaybackModuleSurface())
        .onChange(of: prefersStereoMeters, initial: true) { _, prefersStereo in
            if prefersStereo { group = .core }
        }
        .onChange(of: pbdePlayer != nil) { _, showsPBDE in
            if showsPBDE && !prefersStereoMeters { group = .object }
        }
        .onChange(of: lfeInObjects) { _, objectOnly in
            if objectOnly && group == .bed { group = .object }
        }
        .onChange(of: coreMeters != nil) { _, hasCore in
            if !hasCore && group == .core { group = .object }
        }
        .task(id: analysisID, priority: .background) {
            let generation = UUID()
            analysisGeneration = generation
            analysisInProgress = false
            guard let file = analysisFile else { return }
            if decodedSource == nil, analyzedFiles.contains(file) || unavailableFile == file { return }
            // Give auto-play and rapid track changes time to settle before reading PCM.
            do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
            if let decodedSource {
                var analyzedRange: Range<Int64>?
                while !Task.isCancelled {
                    let audio = decodedSource.audio.snapshot
                    let range = audio.origin..<audio.frames
                    if !range.isEmpty, range != analyzedRange,
                       let result = try? await WaveformAnalyzer.shared.analyzeDecoded(decodedSource, duration: duration) {
                        guard !Task.isCancelled else { return }
                        overviews[file] = overviews[file]?.adding(result) ?? result
                        analyzedRange = range
                    }
                    do { try await Task.sleep(for: .milliseconds(analyzedRange == nil ? 100 : 500)) } catch { return }
                }
                return
            }
            analysisInProgress = true
            let result = try? await WaveformAnalyzer.shared.analyze(file, channelNames: channelNames) { preview in
                Task { @MainActor in
                    guard analysisGeneration == generation, analysisInProgress else { return }
                    overviews[file] = preview
                }
            }
            guard !Task.isCancelled, analysisGeneration == generation else { return }
            analysisInProgress = false
            overviews[file] = result
            unavailableFile = result == nil ? file : nil
            if result != nil { analyzedFiles.insert(file) }
        }
    }

    @ViewBuilder private var channelList: some View {
        if visibleGroup == .object, let spatialElements {
            spatialElements
        } else {
            ADMObjectListView(group: visibleGroup, state: objectState, monitorStyle: monitorStyle, showsObjectColors: showsObjectColors,
                              hasFile: file != nil, heading: AnyView(panelHeading), showsWaveformProgress: showsWaveformProgress, meters: AnyView(meterContent),
                              coreMeters: coreMeters, pbdePlayer: pbdePlayer, lfeInObjects: lfeInObjects,
                              waveform: { object in
                AnyView(trackPlot(overview?.objectIDs.firstIndex(of: object.id)))
            })
        }
    }

    private var channelDisclosure: some View {
        let label = showsAllChannels ? "折叠完整列表" : "展开完整列表"
        return Button {
            withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) { showsAllChannels.toggle() }
        } label: {
            Label(label, systemImage: showsAllChannels ? "chevron.up" : "chevron.down")
                .font(.caption.weight(.medium))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(.quaternary, in: Capsule())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityIdentifier("playbackExpandAllChannels")
    }

    private var trackModePicker: some View {
        PlaybackTrackModePicker(selection: Binding(
            get: { pages.firstIndex(of: visibleGroup) ?? 0 },
            set: { if pages.indices.contains($0) { group = pages[$0] } }),
            labels: pages.map(\.rawValue))
            .fixedSize()
    }

    private var meterContent: some View {
        meters.environment(\.playbackWaveformContext,
            PlaybackWaveformContext(overview: overview, clock: clock, active: active, seek: seek))
    }

    private var panelHeading: some View {
        VStack(alignment: .leading, spacing: 3) {
            if pages.contains(.object), overview == nil || analysisInProgress {
                Text(status).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private func timeline(_ overview: PlaybackWaveformOverview) -> some View {
        VStack(spacing: 4) {
            HStack {
                ForEach(0..<5) { mark in
                    if mark > 0 { Spacer(minLength: 0) }
                    let seconds = Int(overview.duration * Double(mark) / 4)
                    Text(String(format: "%d:%02d", seconds / 60, seconds % 60))
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
            .padding(.leading, nameWidth + 8)

            channelRows(overview.names)
        }
    }

    private func channelRows(_ names: [String]) -> some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(names.indices, id: \.self) { track in
                    HStack(spacing: 8) {
                        Text("\(track + 1)  \(names[track])")
                            .font(.caption).lineLimit(1).help(names[track])
                            .frame(width: nameWidth, alignment: .leading)
                        trackPlot(track)
                    }
                    .frame(height: 30)
                }
            }
        }
    }

    @ViewBuilder private func trackPlot(_ index: Int?) -> some View {
        PlaybackWaveformTrackView(overview: overview, index: index, clock: clock, active: active, seek: seek)
    }
}

struct PlaybackWaveformTrackView: View {
    let overview: PlaybackWaveformOverview?
    let index: Int?
    let clock: PlaybackClockState
    let active: Bool
    let seek: (Double) -> Void
    var gain: Float = 1

    var body: some View {
        if let overview, let index, overview.peaks.indices.contains(index), overview.duration > 0 {
            GeometryReader { plot in
                waveform(overview.peaks[index])
                    .contentShape(.rect)
                    .gesture(SpatialTapGesture().onEnded { click in
                        guard plot.size.width > 0 else { return }
                        seek(overview.duration * min(1, max(0, click.location.x / plot.size.width)))
                    })
            }
            .overlay {
                if active {
                    WaveformPlayhead(clock: clock, duration: overview.duration)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityHidden(true)
        } else {
            RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.055))
                .accessibilityHidden(true)
        }
    }

    private func waveform(_ peaks: [Float]) -> some View {
        Canvas { context, size in
            var grid = Path()
            for tick in 1..<8 {
                let x = size.width * CGFloat(tick) / 8
                grid.move(to: CGPoint(x: x, y: 0))
                grid.addLine(to: CGPoint(x: x, y: size.height))
            }
            let middle = size.height / 2
            grid.move(to: CGPoint(x: 0, y: middle))
            grid.addLine(to: CGPoint(x: size.width, y: middle))
            context.stroke(grid, with: .color(.primary.opacity(0.12)))

            var signal = Path()
            for (index, peak) in peaks.enumerated() where peak > 0 {
                let x = size.width * (CGFloat(index) + 0.5) / CGFloat(peaks.count)
                let amplitude = CGFloat(min(1, peak * gain)).squareRoot() * (middle - 2)
                signal.move(to: CGPoint(x: x, y: middle - amplitude))
                signal.addLine(to: CGPoint(x: x, y: middle + amplitude))
            }
            context.stroke(signal, with: .color(.accentColor.opacity(0.85)))
        }
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 4))
    }
}

private struct WaveformPlayhead: View {
    @ObservedObject var clock: PlaybackClockState
    let duration: Double

    var body: some View {
        GeometryReader { plot in
            Rectangle()
                .fill(Color.accentColor)
                .frame(width: 1)
                .offset(x: max(0, plot.size.width - 1) * min(1, max(0, clock.elapsed / duration)))
        }
    }
}

// Read only newly committed frames. Playback and metering keep their own file handles.
actor MeterPCMReader {
    var frame: Int64 = 0
    var peaks: [[Float]] = []
    func advance(_ session: PlaybackDecodeSession, duration: Double, names: [String]) throws -> PlaybackWaveformOverview? {
        let state = session.snapshot, channels = session.layout.channels
        guard duration.isFinite, duration > 0, state.rate > 0, channels > 0,
              names.count <= channels, !names.isEmpty, state.frames > state.origin + frame else { return nil }
        let handle = try FileHandle(forReadingFrom: session.pcmURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(frame) * UInt64(channels * 4))
        if peaks.isEmpty { peaks = names.map { _ in Array(repeating: 0, count: 900) } }
        let end = min(state.frames - state.origin, frame + Int64(2_097_152 / channels))
        while frame < end {
            try Task.checkCancellation()
            let n = Int(min(end - frame, 8192))
            guard let data = try handle.read(upToCount: n * channels * 4), data.count == n * channels * 4 else { break }
            data.withUnsafeBytes { bytes in
                for f in 0..<n {
                    let bin = min(899, Int(Double(state.origin + frame + Int64(f)) / state.rate / duration * 900))
                    for ch in names.indices {
                        let offset = (f * channels + ch) * 4
                        let x = session.isIntegerPCM ? Float(bytes.loadUnaligned(fromByteOffset: offset, as: Int32.self)) / 2147483648 : bytes.loadUnaligned(fromByteOffset: offset, as: Float.self)
                        if x.isFinite { peaks[ch][bin] = max(peaks[ch][bin], abs(x)) }
                    }
                }
            }
            frame += Int64(n)
        }
        return PlaybackWaveformOverview(names: names, peaks: peaks, duration: duration)
    }
}
/// Keep analysis by source and render configuration, independently of subpage lifetime.
@MainActor
final class RenderMeterWaveformCache: ObservableObject {
    struct Source: Hashable {
        let file: URL
        let layout: RenderLayout
        let decoder: RenderEngine
        let presentation: Int
        let audioTrack: Int
        let duration: Double
        let names: [String]

        init(session: PlaybackDecodeSession, duration: Double, names: [String]) {
            file = session.file
            layout = session.layout
            decoder = session.decoder
            presentation = session.ac4PresentationIndex
            audioTrack = session.audioTrackIndex
            self.duration = duration
            self.names = names
        }
    }
    @Published private var overviews: [Source: PlaybackWaveformOverview] = [:]
    private var sessionID: ObjectIdentifier?
    private var readerSource: Source?
    private var reader = MeterPCMReader()

    func update(session: PlaybackDecodeSession, duration: Double, names: [String]) async {
        let key = Source(session: session, duration: duration, names: names)
        if sessionID != ObjectIdentifier(session) || readerSource != key {
            sessionID = ObjectIdentifier(session)
            readerSource = key
            reader = MeterPCMReader()
        }
        let currentReader = reader
        var requested = min(duration + 1, session.startSeconds + 15)
        while !Task.isCancelled {
            let snapshot = session.snapshot
            if snapshot.error == nil, !snapshot.finished {
                if snapshot.rate > 0, Double(snapshot.frames) / snapshot.rate >= requested {
                    requested = min(duration + 1, requested + 2)
                }
                session.requestWaveform(until: requested)
            }
            if let result = try? await currentReader.advance(session, duration: duration, names: names) {
                guard !Task.isCancelled, sessionID == ObjectIdentifier(session), readerSource == key else { return }
                if let previous = overviews[key], previous.peaks.count == result.peaks.count {
                    let merged = zip(previous.peaks, result.peaks).map { old, new in
                        zip(old, new).map { max($0.0, $0.1) }
                    }
                    overviews[key] = PlaybackWaveformOverview(names: names, peaks: merged, duration: duration)
                } else {
                    overviews[key] = result
                }
            }
            do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
        }
    }

    func overview(for session: PlaybackDecodeSession?, duration: Double, names: [String]) -> PlaybackWaveformOverview? {
        guard let session else { return nil }
        return overviews[Source(session: session, duration: duration, names: names)]
    }
}

struct DecodedMeterWaveforms<Content: View>: View {
    let session: PlaybackDecodeSession?
    let duration: Double
    let names: [String]
    let active: Bool
    let clock: PlaybackClockState
    let seek: (Double) -> Void
    @ObservedObject var cache: RenderMeterWaveformCache
    @ViewBuilder let content: () -> Content
    @State private var status: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if active, let status {
                Text(status).font(.callout).foregroundStyle(.secondary)
            }
            content().environment(\.playbackWaveformContext, PlaybackWaveformContext(
                overview: cache.overview(for: session, duration: duration, names: names),
                clock: clock, active: active, seek: seek))
        }
        .task(id: session.map(ObjectIdentifier.init)) {
            status = session == nil ? nil : "正在解码波形…"
            guard let session else { return }
            while !Task.isCancelled {
                let state = session.snapshot
                if state.error != nil {
                    status = "波形解码失败"
                    return
                }
                if state.finished || (duration > 0 && state.rate > 0 && Double(state.frames) / state.rate >= duration) {
                    status = nil
                    return
                }
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
        }
    }
}

extension PlaybackWaveformOverview {
    // Forge writes one mono Float32 WAV per object. Its RIFF lengths are
    // finalized on close, so scan complete samples up to the current EOF.
    static func scanDialogue(file: URL, resources: URL, presentation: Int, duration: Double,
                             id: String, publish: @MainActor @Sendable (Self) -> Void) async throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: directory) }
        let process = Process()
        process.executableURL = resources.appendingPathComponent("SpecAC4/forge")
        // Match the playback window's object automation and presentation gains.
        var environment = ProcessInfo.processInfo.environment
        environment["SPECAC4_PLAYBACK_OBJECT_GAIN"] = "1"
        process.environment = environment
        process.arguments = ["decode", file.path, "-", directory.path, "presentation=\(presentation)", "strict", "drcmode=off"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.qualityOfService = .background
        try Task.checkCancellation()
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        var cursors: [URL: Int] = [:]
        var peaks = [Float](repeating: 0, count: 900)
        while true {
            try Task.checkCancellation()
            let finished = !process.isRunning
            let files = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            var changed = false
            for url in files where url.pathExtension == "wav" {
                let reader = try FileHandle(forReadingFrom: url)
                defer { try? reader.close() }
                guard let header = try reader.read(upToCount: 44), header.count == 44 else {
                    if finished { throw CocoaError(.fileReadCorruptFile) }
                    continue
                }
                guard header[20..<24].elementsEqual([3, 0, 1, 0]), header[34] == 32,
                      header[36..<40].elementsEqual("data".utf8) else { throw CocoaError(.fileReadCorruptFile) }
                let rate = header.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 24, as: UInt32.self)) }
                guard rate > 0 else { throw CocoaError(.fileReadCorruptFile) }
                var cursor = cursors[url, default: 0]
                try reader.seek(toOffset: UInt64(44 + cursor * 4))
                let framesPerBin = max(1, duration * Double(rate) / Double(peaks.count))
                while let data = try reader.read(upToCount: 262144), data.count >= 4 {
                    try Task.checkCancellation()
                    data.withUnsafeBytes { raw in
                        let samples = raw.bindMemory(to: Float.self)
                        var index = 0
                        while index < samples.count {
                            let bin = min(peaks.count - 1, Int(Double(cursor) / framesPerBin))
                            let end = bin == peaks.count - 1 ? cursor + samples.count - index : Int(ceil(Double(bin + 1) * framesPerBin))
                            let count = min(samples.count - index, max(1, end - cursor))
                            var peak: Float = 0
                            vDSP_maxmgv(samples.baseAddress! + index, 1, &peak, vDSP_Length(count))
                            peaks[bin] = max(peaks[bin], min(1, peak))
                            index += count
                            cursor += count
                        }
                    }
                    changed = true
                    if data.count < 262144 && !finished { break }
                }
                cursors[url] = cursor
            }
            if finished && (process.terminationStatus != 0 || cursors.isEmpty || cursors.values.contains(0)) {
                throw CocoaError(.fileReadCorruptFile)
            }
            if changed { await publish(Self(names: [id], peaks: [peaks], duration: duration)) }
            if finished { return }
            try await Task.sleep(for: .milliseconds(120))
        }
    }
}
