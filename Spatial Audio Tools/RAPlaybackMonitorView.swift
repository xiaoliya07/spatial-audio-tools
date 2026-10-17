import SwiftUI
import Observation

@Observable
final class RAMonitorOrbitState {
    var yaw = -Double.pi / 4
    var pitch = 15.0 * Double.pi / 180
    var revision = 0
    var showUpper = true
    var showMiddle = true
    var showLower = true
}

/// WalkMix-style display of real CICP output positions and PCM levels.
/// MPEG-H object trajectories are not provided by the bundled decoder.
struct RAPlaybackMonitorView: View {
    @ObservedObject var player: PlaybackModel
    var fullscreen = false
    var active = true
    var sharedOrbit: RAMonitorOrbitState? = nil
    @State private var localOrbit = RAMonitorOrbitState()
    private var orbit: RAMonitorOrbitState { sharedOrbit ?? localOrbit }
    private var yaw: Double { get { orbit.yaw } nonmutating set { orbit.yaw = newValue } }
    private var pitch: Double { get { orbit.pitch } nonmutating set { orbit.pitch = newValue } }
    private var orbitRevision: Int { get { orbit.revision } nonmutating set { orbit.revision = newValue } }
    private var upper: Binding<Bool> { Binding(get: { orbit.showUpper }, set: { orbit.showUpper = $0 }) }
    private var middle: Binding<Bool> { Binding(get: { orbit.showMiddle }, set: { orbit.showMiddle = $0 }) }
    private var lower: Binding<Bool> { Binding(get: { orbit.showLower }, set: { orbit.showLower = $0 }) }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private var monitorBackground: Color {
        colorScheme == .light
            ? Color(red: 0.94, green: 0.95, blue: 0.97)
            : Color(red: 0.07, green: 0.07, blue: 0.08)
    }

    init(player: PlaybackModel, fullscreen: Bool = false, active: Bool = true, sharedOrbit: RAMonitorOrbitState? = nil) {
        self.player = player
        self.fullscreen = fullscreen
        self.active = active
        self.sharedOrbit = sharedOrbit
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("监视器样式")
                Text("WalkMix Creator").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text(player.isAudioVivid ? "Audio Vivid · \(player.layout.name)" : "CICP \(player.mpegHLayout.cicp) · \(player.mpegHLayout.title)")
                    .foregroundStyle(.secondary)
            }.font(.callout).controlSize(.small)
            monitor
            .frame(height: fullscreen ? nil : 340)
            .background(monitorBackground)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
        }.padding(.top, 8)
    }

    private var monitor: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                viewButton("角度", yaw: -.pi / 4, pitch: 15 * .pi / 180)
                viewButton("后侧", yaw: 0, pitch: 0)
                viewButton("左侧", yaw: -.pi / 2, pitch: 0)
                viewButton("右侧", yaw: .pi / 2, pitch: 0)
                viewButton("俯视", yaw: 0, pitch: .pi / 2)
                Spacer(minLength: 0)
                layerButton("上层", isOn: upper)
                layerButton("中层", isOn: middle)
                layerButton("下层", isOn: lower)
                Text("\(SpeakerMonitorViewpoint.degrees(for: yaw))° · \(Int((pitch * 180 / .pi).rounded()))°")
                    .font(.caption.monospacedDigit()).foregroundStyle(.gray)
            }
            .foregroundStyle(colorScheme == .light ? Color.primary : Color.white.opacity(0.8))
            .padding(.horizontal, 12).frame(height: 34)
            RASphericalMonitorSceneView(positions: [], top: false, yaw: yaw, pitch: pitch,
                orbitRevision: orbitRevision, animates: !reduceMotion,
                playing: active && player.isSpeakerOnly && player.playing && !player.paused,
                onRotate: { dx, dy in
                    yaw -= dx * 0.008
                    pitch = SpeakerMonitorViewpoint.boundedPitch(pitch + dy * 0.006)
                }, onOrbitChanged: { currentYaw, currentPitch in
                    yaw = currentYaw
                    pitch = currentPitch
                }, frameProvider: { positions })
                .accessibilityLabel(player.isAudioVivid ? "Audio Vivid 扬声器 3D 监视器" : "360RA 球形 3D 监视器")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(monitorBackground)
    }

    private func viewButton(_ title: String, yaw: Double, pitch: Double) -> some View {
        Button { setView(yaw: yaw, pitch: pitch) } label: {
            Text(title).frame(minWidth: 36)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help("切换到\(title)视角")
    }

    private func layerButton(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) { Text(title).frame(minWidth: 36) }
            .toggleStyle(.button)
            .controlSize(.small)
            .tint(.blue)
            .accessibilityLabel("显示\(title)扬声器")
            .help("显示或隐藏全部\(title)扬声器")
    }

    private func setView(yaw: Double, pitch: Double) {
        self.yaw = yaw; self.pitch = pitch; orbitRevision += 1
    }

    private var positions: [ADMObjectPosition] {
        (player.isAudioVivid ? player.layout.vividSpeakerPositions : player.mpegHLayout.speakerPositions).map { speaker in
            var item = speaker
            let index = item.ordinal - 1
            let level = player.isSpeakerOnly && player.levels.indices.contains(index) ? player.levels[index] : 0
            let enabled = player.isSpeakerOnly && player.playing && !player.paused && player.channelEnabled(index)
            // Match the meter's -60 dBFS floor. Muted/solo-excluded channels
            // retain source peaks in the meter, but produce no audible output.
            let signal: Float = enabled && level.isFinite && level > 0.001 ? level : 0
            item.level = signal; item.signalLevel = signal
            let height = RASphericalGeometry.position(speaker).y
            let visible = height > 0.0001 ? orbit.showUpper
                : (height < -0.0001 ? orbit.showLower : orbit.showMiddle)
            item.visibility = visible && signal > 0 ? 1 : 0
            item.bedMuted = player.isSpeakerOnly && !player.channelEnabled(index)
            return item
        }
    }
}
