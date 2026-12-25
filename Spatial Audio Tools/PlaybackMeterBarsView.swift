import SwiftUI

/// Horizontal channel rows shared by the playback meter and the embedded
/// meter page in the object monitor.
struct PlaybackMeterBarsView: View {
    @ObservedObject var state: PlaybackMeterState
    @Environment(\.playbackWaveformContext) private var environmentWaveforms
    let names: [String]
    let enabled: [Bool]
    let matches: Bool
    let device: Bool
    var muted: Set<Int> = []
    var solo: Set<Int> = []
    var controlsDisabled: Set<Int> = []
    var controlsEnabled = false
    var onMute: ((Int) -> Void)?
    var onSolo: ((Int) -> Void)?
    var waveformContext: PlaybackWaveformContext? = nil
    var speakerPositions: [ADMObjectPosition] = []

    var body: some View {
        LazyVStack(spacing: 3) {
            ForEach(names.indices, id: \.self) { index in
                let level = matches ? (device
                    ? (state.outputLevels.indices.contains(index) ? state.outputLevels[index] : 0)
                    : (state.levels.indices.contains(index) ? state.levels[index] : 0)) : 0
                let alarm = matches && (device ? state.outputAlarms.contains(index) : state.alarms.contains(index))
                let waveforms = waveformContext ?? environmentWaveforms
                let waveformIndex = waveforms?.overview?.names.firstIndex(of: names[index])
                    ?? (waveforms?.overview?.peaks.indices.contains(index) == true ? index : nil)
                PlaybackTrackGridRow(number: String(index + 1), name: names[index],
                                     projection: AnyView(ChannelPanner(name: names[index], names: names,
                                                                      positions: speakerPositions, level: level)),
                                     level: level,
                                     alarm: alarm, enabled: enabled.indices.contains(index) ? enabled[index] : true) {
                    if controlsEnabled {
                        playbackTrackControl("M", id: (waveformContext == nil ? "render-" : "core-") + names[index] + String(index), active: muted.contains(index), color: .red, disabled: controlsDisabled.contains(index)) { onMute?(index) }
                        playbackTrackControl("S", id: (waveformContext == nil ? "render-" : "core-") + names[index] + String(index), active: solo.contains(index), color: .yellow, disabled: controlsDisabled.contains(index)) { onSolo?(index) }
                    }
                } plot: {
                    if let waveforms {
                        PlaybackWaveformTrackView(overview: waveforms.overview, index: waveformIndex,
                            clock: waveforms.clock, active: waveforms.active, seek: waveforms.seek)
                            .frame(minWidth: 80, minHeight: 24)
                    } else {
                        RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.055))
                            .frame(minWidth: 80, minHeight: 24)
                            .accessibilityHidden(true)
                    }
                }
            }
        }
    }

}

struct PlaybackTrackGridRow<Controls: View, Plot: View>: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localPeak: Float = 0
    let number: String
    let name: String
    var subtitle: String? = nil
    var selectName: (() -> Void)? = nil
    var projection: AnyView? = nil
    let level: Float
    var alarm = false
    var enabled = true
    @ViewBuilder var controls: () -> Controls
    @ViewBuilder var plot: () -> Plot

    var body: some View {
        HStack(spacing: 6) {
            Text(number).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .frame(width: 20, alignment: .trailing)
            HStack(spacing: 6, content: controls).frame(width: 50)
            VStack(alignment: .leading, spacing: 1) {
                if let selectName {
                    Button(action: selectName) {
                        Text(name).font(.system(size: 11)).lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("切换呈现")
                } else {
                    Text(name).font(.system(size: 11)).lineLimit(1)
                }
                if let subtitle {
                    Text(subtitle).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            .frame(width: 86, alignment: .leading)
            .help([name, subtitle].compactMap { $0 }.joined(separator: " · "))
            horizontalLevel(level, peak: max(localPeak, level), alarm: alarm, enabled: enabled).frame(width: 72)
            Group { if let projection { projection } else { Color.clear } }
                .frame(width: 24, height: 24)
            plot().frame(minWidth: 80, maxWidth: .infinity, minHeight: 27, maxHeight: 27)
        }
        .frame(height: 27)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: level)
        .onChange(of: level, initial: true) { _, value in
            if value > localPeak { localPeak = value }
        }
        .task(id: localPeak) {
            guard localPeak > 0 else { return }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
            localPeak = 0
        }
        .accessibilityElement(children: .contain)
    }

    private func horizontalLevel(_ value: Float, peak: Float, alarm: Bool, enabled: Bool) -> some View {
        let fillFraction = fraction(value)
        let peakFraction = fraction(peak)
        return GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.08))
                if fillFraction > 0 {
                    HStack(spacing: 0) {
                        Color.green.frame(width: geometry.size.width * 0.90)
                        Color.yellow.frame(width: geometry.size.width * 0.05)
                        Color.red.frame(width: geometry.size.width * 0.05)
                    }
                    .frame(width: geometry.size.width * fillFraction, height: 8, alignment: .leading)
                    .clipped()
                    .frame(width: geometry.size.width, alignment: .leading)
                    .clipShape(Capsule())
                }
                Rectangle().fill(alarm ? Color.red : Color.primary.opacity(0.85))
                    .frame(width: 2, height: 8)
                    .offset(x: min(max(0, geometry.size.width * peakFraction - 1), geometry.size.width - 2))
                    .opacity(peakFraction > 0 ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: peakFraction)
            }
            .frame(height: 8)
            .frame(maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity)
        .opacity(enabled ? 1 : 0.35)
        .accessibilityLabel(String(format: "%.1f dBFS", value > 0 ? 20 * log10(value) : -60))
    }

    private func fraction(_ value: Float) -> CGFloat {
        guard value.isFinite, value > 0.001 else { return 0 }
        return CGFloat(min(1, max(0, (20 * log10(value) + 60) / 60)))
    }

}

private struct TrackControlKey: Hashable {
    let id: String
    let title: String
}

private struct TrackControlTarget: Equatable {
    let frame: CGRect
    let active: Bool
    let disabled: Bool
    let toggle: () -> Void

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.frame == rhs.frame && lhs.active == rhs.active && lhs.disabled == rhs.disabled
    }
}

private struct TrackControlTargets: PreferenceKey {
    static var defaultValue: [TrackControlKey: TrackControlTarget] { [:] }
    static func reduce(value: inout [TrackControlKey: TrackControlTarget], nextValue: () -> [TrackControlKey: TrackControlTarget]) {
        value.merge(nextValue()) { first, next in
            TrackControlTarget(frame: first.frame.union(next.frame), active: next.active,
                               disabled: first.disabled && next.disabled, toggle: next.toggle)
        }
    }
}

struct PlaybackTrackControlSweep: ViewModifier {
    @State private var targets: [TrackControlKey: TrackControlTarget] = [:]
    @GestureState private var dragging = false
    @State private var origin: TrackControlKey?
    @State private var desired = false
    @State private var visited: Set<TrackControlKey> = []

    func body(content: Content) -> some View {
        content
            .coordinateSpace(name: "playbackTrackControls")
            .onPreferenceChange(TrackControlTargets.self) { targets = $0 }
            .simultaneousGesture(DragGesture(minimumDistance: 4, coordinateSpace: .named("playbackTrackControls"))
                .updating($dragging) { _, state, _ in state = true }
                .onChanged { drag in
                    if origin == nil {
                        guard let hit = targets.first(where: { !$0.value.disabled && $0.value.frame.contains(drag.startLocation) }) else { return }
                        origin = hit.key
                        desired = !hit.value.active
                    }
                    guard let origin else { return }
                    let start = drag.startLocation.y, end = drag.location.y
                    let crossed = targets.filter { key, target in
                        key.title == origin.title && !target.disabled && !visited.contains(key) &&
                        target.frame.maxY >= min(start, end) && target.frame.minY <= max(start, end)
                    }.sorted { end >= start ? $0.value.frame.midY < $1.value.frame.midY : $0.value.frame.midY > $1.value.frame.midY }
                    for (key, target) in crossed {
                        visited.insert(key)
                        if target.active != desired { target.toggle() }
                    }
                })
            .onChange(of: dragging) { _, active in
                if !active { origin = nil; visited.removeAll() }
            }
    }
}

@MainActor
func playbackTrackControl(_ title: String, id: String, active: Bool, color: Color, disabled: Bool,
                          action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title).font(.system(size: 12, weight: .medium))
            .foregroundStyle(active ? Color.black : Color.secondary)
            .frame(width: 22, height: 22)
            .background(active ? color : Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .disabled(disabled)
    .accessibilityLabel(title == "M" ? "静音" : "独奏")
    .accessibilityValue(active ? "已启用" : "未启用")
    .background {
        GeometryReader { geometry in
            Color.clear.preference(key: TrackControlTargets.self, value: [
                TrackControlKey(id: id, title: title): TrackControlTarget(
                    frame: geometry.frame(in: .named("playbackTrackControls")),
                    active: active, disabled: disabled, toggle: action)
            ])
        }
    }
}

/// Read-only top-view panner showing the fixed loudspeaker direction.
struct ChannelPanner: View {
    let name: String
    let names: [String]
    var positions: [ADMObjectPosition] = []
    let level: Float

    private var position: ADMObjectPosition? {
        if let exact = positions.first(where: { $0.name == name }) { return exact }
        let layout = RenderLayout(name: "", channels: names.count, channelOrder: names.joined(separator: ", "), hasStandardWaveMask: false)
        return layout.sourceSpeakerPositions.first { $0.name == name }
    }

    var body: some View {
        if let position {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) / 2 - 3
                let circle = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
                context.fill(Path(ellipseIn: circle), with: .color(.primary.opacity(0.055)))
                context.stroke(Path(ellipseIn: circle), with: .color(.primary.opacity(0.38)), lineWidth: 1.8)
                for step in 0..<8 {
                    let angle = Double(step) * .pi / 4
                    let x = center.x + sin(angle) * (radius + 2)
                    let y = center.y - cos(angle) * (radius + 2)
                    context.fill(Path(ellipseIn: CGRect(x: x - 0.55, y: y - 0.55, width: 1.1, height: 1.1)), with: .color(.secondary))
                }
                let x = center.x + position.x / 0.92 * radius
                let y = center.y - position.y / 0.92 * radius
                context.fill(Path(ellipseIn: CGRect(x: x - 2.4, y: y - 2.4, width: 4.8, height: 4.8)),
                             with: .color(level > 0.001 ? .green : .secondary))
            }
            .help("\(name) · 扬声器位置")
            .accessibilityLabel("\(name) 扬声器位置")
        } else {
            Color.clear
        }
    }
}
