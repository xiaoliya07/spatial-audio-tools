import SwiftUI

struct TrueHDElementRows: View {
    @ObservedObject var player: PlaybackModel
    let active: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if player.isPreparingTrueHDElements || player.trueHDSpatialCaptureFailed {
                Text(player.trueHDSpatialCaptureFailed ? "空间元素提取失败" : "正在提取 TrueHD 空间元素…")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let capture = player.trueHDSpatialCapture {
                TrueHDElementGrid(player: player, clock: player.clock, capture: capture, active: active)
            }
        }
    }
}

private struct TrueHDElementGrid: View {
    @ObservedObject var player: PlaybackModel
    @ObservedObject var clock: PlaybackClockState
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("playbackObjectMonitorStyle") private var monitorStyle: ObjectMonitorStyle = .dolbyAtmosRenderer
    @AppStorage("playbackObjectMonitorShowsColors") private var showsObjectColors = false
    let capture: TrueHDSpatialCapture
    let active: Bool

    private func makeWaveformOverview() -> PlaybackWaveformOverview? {
        let source = capture.elements
        let timelineDuration = player.duration
        guard timelineDuration.isFinite, timelineDuration > 0 else { return nil }
        let binCount = 900
        var peaks = source.names.map { _ in Array(repeating: Float.zero, count: binCount) }
        for window in source.peaks.indices {
            let start = Double(window) * source.interval
            guard start < timelineDuration else { break }
            let firstBin = min(binCount - 1, Int(start / timelineDuration * Double(binCount)))
            let end = min(timelineDuration, start + source.interval)
            let lastBin = min(binCount - 1, Int(end / timelineDuration * Double(binCount)))
            for channel in source.names.indices where source.peaks[window].indices.contains(channel) {
                for bin in firstBin...lastBin {
                    peaks[channel][bin] = max(peaks[channel][bin], source.peaks[window][channel])
                }
            }
        }
        return PlaybackWaveformOverview(names: source.names, peaks: peaks, duration: timelineDuration)
    }

    @State private var waveformOverview: PlaybackWaveformOverview?

    var body: some View {
        let samples = capture.elements
        let orderedSlots = samples.names.indices.filter { !capture.lfeSlots.contains($0) }
            + samples.names.indices.filter { capture.lfeSlots.contains($0) }
        LazyVStack(spacing: 3) {
            ForEach(Array(orderedSlots.enumerated()), id: \.element) { objectOrdinal, index in
                let isLFE = capture.lfeSlots.contains(index)
                let displayName = isLFE ? "LFE" : String(format: "Object %02d", objectOrdinal + 1)
                let automaticMute = player.trueHDObjectAutomaticallyMuted(index, at: clock.elapsed)
                let muted = automaticMute || player.trueHDElementMuted.contains(index)
                let solo = !automaticMute && player.trueHDElementSolo.contains(index)
                let enabled = !muted && (player.trueHDElementSolo.isEmpty || solo)
                let level = enabled ? capture.level(at: clock.elapsed, slot: index) : 0
                let position = capture.position(at: clock.elapsed, slot: index)
                let color = Color(nsColor: ADMObjectColors.monitorColor(objectOrdinal + 1,
                    rendererRoom: monitorStyle.usesRendererRoom, rainbow: showsObjectColors,
                    level: level, muted: !enabled, dark: colorScheme == .dark))
                PlaybackTrackGridRow(number: isLFE ? "" : String(objectOrdinal + 1), name: displayName,
                                     projection: position.map { AnyView(ADMObjectXYView(object: $0, color: color)) },
                                     level: level, enabled: enabled) {
                    playbackTrackControl("M", id: "truehd-m-\(index)", active: muted, color: .red, disabled: automaticMute) {
                        player.toggleTrueHDElement(index, solo: false)
                    }
                    .accessibilityLabel(displayName + " 静音")
                    playbackTrackControl("S", id: "truehd-s-\(index)", active: solo, color: .yellow, disabled: automaticMute) {
                        player.toggleTrueHDElement(index, solo: true)
                    }
                    .accessibilityLabel(displayName + " 独奏")
                } plot: {
                    PlaybackWaveformTrackView(overview: waveformOverview, index: index, clock: clock, active: active, seek: player.seek(to:))
                }
            }
        }
        .modifier(PlaybackTrackControlSweep())
        .onChange(of: samples.pcm.url, initial: true) { waveformOverview = makeWaveformOverview() }
        .onChange(of: samples.peaks.count) { waveformOverview = makeWaveformOverview() }
        .onChange(of: player.duration) { waveformOverview = makeWaveformOverview() }
    }
}
