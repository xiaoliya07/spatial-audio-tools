import SwiftUI

enum PlaybackTrackPage: String { case bed = "声床", object = "音频对象", meters = "渲染电平表", core = "基础层电平表" }

struct ADMObjectListView: View {
    let group: PlaybackTrackPage
    @ObservedObject var state: ADMMonitorState
    var monitorStyle: ObjectMonitorStyle = .logicPro
    var showsObjectColors = false
    var hasFile = true
    var heading: AnyView?
    var showsWaveformProgress = false
    var meters: AnyView?
    var coreMeters: AnyView?
    var pbdePlayer: PlaybackModel?
    var lfeInObjects = false
    var waveform: ((ADMObjectPosition) -> AnyView)?
    @Environment(\.colorScheme) private var colorScheme
    @State private var sharedExpanded = true
    @State private var independentExpanded = true
    private var isPBDEObjectPage: Bool { pbdePlayer != nil && group == .object }
    private var isBedPage: Bool { group == .bed }
    private var rows: [ADMObjectPosition] {
        if isBedPage { return state.bedRows }
        return state.positions + (lfeInObjects ? state.lfe.map { [$0] } ?? [] : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasFile, !isPBDEObjectPage, let heading,
               (group == .object && showsWaveformProgress && !rows.isEmpty) ||
               (isBedPage && showsWaveformProgress) {
                heading.frame(maxWidth: .infinity)
            }
            if !hasFile {
                Text("请选择音频文件").font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if group == .meters, let meters {
                meters
            } else if group == .core, let coreMeters {
                coreMeters
            } else if let pbdePlayer, isPBDEObjectPage {
                PBDEStreamList(player: pbdePlayer, state: state, meterWaveforms: pbdePlayer.renderMeterWaveforms,
                               sharedExpanded: $sharedExpanded,
                               independentExpanded: $independentExpanded, waveform: waveform)
            } else {
                LazyVStack(spacing: 3) {
                    if rows.isEmpty {
                        Text(isBedPage ? "没有声床轨道" : state.status)
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, object in
                        let coreLFE = lfeInObjects && object.id == ADMObjectPosition.lfeID
                        PlaybackTrackGridRow(number: coreLFE ? "" : String(isBedPage ? index + 1 : object.ordinal),
                                             name: displayName(object.name),
                                             projection: !isBedPage && !coreLFE ? AnyView(
                                                ADMObjectXYView(object: object, color: Color(nsColor:
                                                    ADMObjectColors.monitorColor(object.ordinal,
                                                        rendererRoom: monitorStyle.usesRendererRoom, rainbow: showsObjectColors,
                                                        level: state.displayLevels[object.id] ?? object.level,
                                                        muted: object.bedMuted, dark: colorScheme == .dark)))
                                             ) : nil, level: state.displayLevels[object.id] ?? 0) {
                            control(object, solo: false, core: coreLFE)
                            control(object, solo: true, core: coreLFE)
                        } plot: {
                            if object.id.hasPrefix("mpegH.") {
                                let az = atan2(-object.x,object.y) * 180 / Double.pi
                                let el = atan2(object.z,hypot(object.x,object.y)) * 180 / Double.pi
                                Text(String(format: "方位 %+.1f°   仰角 %+.1f°", az, el))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            } else if let waveform {
                                waveform(object)
                            }
                        }
                    }
                }
                .id(group)
            }
        }

        .modifier(PlaybackTrackControlSweep())
        .padding(waveform == nil ? 12 : 0)
    }

    private func displayName(_ name: String) -> String {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "未命名轨道" }
        return normalized.replacingOccurrences(of: "OpenJOC Reconstructed JOC Object ", with: "Object ")
            .replacingOccurrences(of: "OpenJOC Reconstructed Signal ", with: "Signal ")
    }

    private func control(_ object: ADMObjectPosition, solo: Bool, core: Bool = false) -> some View {
        let active = core
            ? (solo ? state.coreSolo.contains(object.id) : state.coreMuted.contains(object.id))
            : state.controlIsActive(object.id, soloMode: solo)
        return playbackTrackControl(solo ? "S" : "M", id: object.id, active: active,
                                    color: solo ? .yellow : .red, disabled: !core && state.isAutomaticallyMuted(object.id)) {
            if core {
                if solo {
                    if active { state.coreSolo.remove(object.id) } else { state.coreSolo.insert(object.id); state.coreMuted.remove(object.id) }
                } else {
                    if active { state.coreMuted.remove(object.id) } else { state.coreMuted.insert(object.id); state.coreSolo.remove(object.id) }
                }
            } else { state.setObject(object.id, soloMode: solo, enabled: !active) }
        }
        .accessibilityLabel(object.name + (solo ? " 独奏" : " 静音"))
    }
}

private struct PBDEStreamList: View {
    @ObservedObject var player: PlaybackModel
    @ObservedObject var state: ADMMonitorState
    @ObservedObject var meterWaveforms: RenderMeterWaveformCache
    @State private var retainedBeds: [ADMObjectPosition] = []

    private struct AnalysisInput: Equatable {
        let file: URL?
        let duration: Double
    }
    @Binding var sharedExpanded: Bool
    @Binding var independentExpanded: Bool
    let waveform: ((ADMObjectPosition) -> AnyView)?

    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 12) {
                if let catalogue = player.pbdeCatalogue {
                    let presentations = catalogue.presentations
                    let members = presentations.flatMap(\.members)
                    var seen = Set<String>()
                    let streams = members.filter { seen.insert($0.id).inserted }
                    let shared = streams.filter { stream in
                        presentations.allSatisfy { $0.members.contains { $0.id == stream.id } }
                    }
                    let independent = streams.filter { !shared.contains($0) }
                    PlaybackSection(title: "共用流", expanded: $sharedExpanded) {
                        streamRows(shared, presentations: presentations, shared: true)
                    }
                    PlaybackSection(title: "独立流", expanded: $independentExpanded) {
                        streamRows(independent, presentations: presentations, shared: false)
                    }
                } else {
                    Text("正在读取呈现的流信息…").foregroundStyle(.secondary)
                }
            }
            .padding(.trailing, 4)
        }
        .onChange(of: state.bedRows, initial: true) { _, beds in
            if !beds.isEmpty, retainedBeds.map({ $0.name }) != beds.map({ $0.name }) { retainedBeds = beds }
        }
        .task(id: player.file) {
            retainedBeds = state.bedRows
        }
        .task(id: AnalysisInput(file: player.file,
                                duration: player.duration), priority: .background) {
            guard let file = player.file, player.duration > 0 else { return }
            await player.analyzePBDEStreams(file: file, duration: player.duration)
        }
    }

    private func streamRows(_ streams: [PBDEStream], presentations: [PBDECatalogue.Presentation], shared: Bool) -> some View {
        LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(Array(streams.enumerated()), id: \.element.id) { index, stream in
                let owners = presentations.filter { $0.members.contains { $0.id == stream.id } }
                let current = owners.contains { $0.index == player.activeAC4PresentationIndex }
                let rows = stream.role == "music_and_effects" && shared ? retainedBeds :
                    current ? state.positions.filter { $0.sourceStream == stream.label } : []
                let title = shared ? "音乐与音效" : owners.map { "呈现 #\($0.index + 1)" }.joined(separator: "、")
                if shared && stream.role == "music_and_effects" && (player.isAC4ChannelBased || player.isAC4IMS) {
                    sharedPCMRows(stream)
                } else if stream.role == "music_and_effects", !rows.isEmpty {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { rowIndex, row in
                        streamRow(stream, number: rowIndex + 1, name: row.name, row: row,
                                  selectable: owners.contains(where: \.selectable),
                                  current: current, bedChannel: true)
                    }
                } else {
                    streamRow(stream, number: index + 1, name: title, row: rows.first,
                              selectable: owners.contains(where: \.selectable), current: current,
                              target: shared ? nil : owners.first(where: \.selectable)?.index)
                }
            }
        }
        .padding(.top, 6)
    }

    private func sharedPCMRows(_ stream: PBDEStream) -> some View {
        let names = player.meterNames
        let overview = meterWaveforms.overview(for: player.meterWaveformSession,
                                               duration: player.duration, names: names)
        let levels = player.levels
        return ForEach(Array(names.enumerated()), id: \.offset) { index, name in
            PBDEMeterRow(clock: player.clock, seek: player.seek(to:), number: index + 1,
                         name: name, selectName: nil, stream: stream, controlID: stream.id + "/\(index)",
                         row: nil, waveform: nil, cached: overview, cachedIndex: index,
                         liveLevel: levels.indices.contains(index) ? levels[index] : 0,
                         muted: player.muted.contains(index), solo: player.solo.contains(index),
                         enabled: player.channelEnabled(index), selectable: true, current: true) { solo in
                player.toggle(index, soloMode: solo)
            }
        }
    }

    private func streamRow(_ stream: PBDEStream, number: Int, name: String, row: ADMObjectPosition?,
                           selectable: Bool, current: Bool, target: Int? = nil, bedChannel: Bool = false) -> some View {
        let key = bedChannel ? stream.id + "/" + name : stream.id
        let muted = player.pbdeMuted.contains(key)
        let solo = bedChannel ? player.pbdeBedSolo.contains(key) : player.pbdeSolo?.id == stream.id
        return PBDEMeterRow(clock: player.clock, seek: player.seek(to:), number: number,
                            name: name, selectName: target.map { index in
                                { player.selectPBDEPresentation(index) }
                            }, stream: stream, controlID: key, row: row,
                            waveform: waveform, cached: player.pbdeWaveforms[stream.id],
                            waveformGain: Float(player.volume),
                            liveLevel: row.flatMap { row in
                                state.bedRows.first(where: { $0.name == row.name }).flatMap { state.displayLevels[$0.id] }
                                    ?? state.displayLevels[row.id]
                            }, muted: muted,
                            solo: solo, enabled: !muted && ((player.pbdeSolo == nil && player.pbdeBedSolo.isEmpty) || solo),
                            selectable: selectable, current: current) { solo in
            if bedChannel { player.togglePBDEBed(key, solo: solo) }
            else { player.togglePBDEStream(stream, solo: solo) }
        }
    }
}

private struct PBDEMeterRow: View {
    @ObservedObject var clock: PlaybackClockState
    let seek: (Double) -> Void
    let number: Int
    let name: String
    let selectName: (() -> Void)?
    let stream: PBDEStream
    let controlID: String
    let row: ADMObjectPosition?
    let waveform: ((ADMObjectPosition) -> AnyView)?
    let cached: PlaybackWaveformOverview?
    var waveformGain: Float = 1
    var cachedIndex = 0
    let liveLevel: Float?
    let muted: Bool
    let solo: Bool
    let enabled: Bool
    let selectable: Bool
    let current: Bool
    let toggle: (Bool) -> Void

    private var cachedLevel: Float {
        guard let cached, cached.peaks.indices.contains(cachedIndex),
              clock.elapsed.isFinite, clock.elapsed >= 0, clock.elapsed < cached.duration else { return 0 }
        let peaks = cached.peaks[cachedIndex]
        guard !peaks.isEmpty else { return 0 }
        let index = min(peaks.count - 1, Int(clock.elapsed / cached.duration * Double(peaks.count)))
        return peaks[index]
    }

    var body: some View {
        PlaybackTrackGridRow(number: String(number), name: name, subtitle: stream.label, selectName: selectName,
                                    level: muted ? 0 : liveLevel ?? cachedLevel, enabled: enabled) {
            playbackTrackControl("M", id: controlID, active: muted, color: .red, disabled: false) {
                toggle(false)
            }
            playbackTrackControl("S", id: controlID, active: solo, color: .yellow, disabled: !selectable) {
                toggle(true)
            }
        } plot: {
            if let cached, cached.peaks.indices.contains(cachedIndex) {
                PlaybackWaveformTrackView(overview: cached, index: cachedIndex, clock: clock, active: true, seek: seek, gain: waveformGain)
            } else if let row, let waveform {
                waveform(row)
            } else {
                RoundedRectangle(cornerRadius: 4).fill(.primary.opacity(0.055))
            }
        }
        .opacity(current && enabled ? 1 : 0.5)
    }
}
