import SwiftUI

/// WalkMix-style display of real CICP output positions and PCM levels.
/// MPEG-H object trajectories are not provided by the bundled decoder.
struct RAPlaybackMonitorView: View {
    @ObservedObject var player: PlaybackModel
    var fullscreen = false
    var active = true
    @State private var yaw = -Double.pi / 4
    @State private var pitch = 15.0 * Double.pi / 180
    @State private var orbitRevision = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("监视器样式")
                Text("WalkMix Creator").foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Text("CICP \(player.mpegHLayout.cicp) · \(player.mpegHLayout.title)")
                    .foregroundStyle(.secondary)
            }.font(.callout).controlSize(.small)
            HStack(spacing: 1) {
                pane(top: false)
                pane(top: true)
            }
            .frame(height: fullscreen ? nil : 340)
            .background(Color(red: 0.08, green: 0.08, blue: 0.095))
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
        }.padding(.top, 8)
    }

    private func pane(top: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if top {
                    Text("俯视").font(.callout)
                } else {
                    Menu("3D 视图") {
                        Button("角度") { setView(yaw: -.pi / 4, pitch: 15 * .pi / 180) }
                        Button("后侧") { setView(yaw: 0, pitch: 0) }
                        Button("左侧") { setView(yaw: -.pi / 2, pitch: 0) }
                        Button("右侧") { setView(yaw: .pi / 2, pitch: 0) }
                        Button("俯视") { setView(yaw: 0, pitch: .pi / 2) }
                    }.menuStyle(.borderlessButton).fixedSize()
                }
                Spacer(minLength: 0)
                if !top {
                    Text("\(SpeakerMonitorViewpoint.degrees(for: yaw))° · \(Int((pitch * 180 / .pi).rounded()))°")
                        .font(.caption.monospacedDigit()).foregroundStyle(.gray)
                }
            }
            .foregroundStyle(.white.opacity(0.8))
            .padding(.horizontal, 12).frame(height: 34)
            RASphericalMonitorSceneView(positions: positions, top: top, yaw: yaw, pitch: pitch,
                orbitRevision: orbitRevision, animates: !reduceMotion,
                playing: active && player.isMPEGH && player.playing && !player.paused,
                onRotate: { dx, dy in
                    yaw -= dx * 0.008
                    pitch = SpeakerMonitorViewpoint.boundedPitch(pitch + dy * 0.006)
                }, onOrbitChanged: { currentYaw, currentPitch in
                    yaw = currentYaw
                    pitch = currentPitch
                })
                .accessibilityLabel(top ? "360RA 俯视投影" : "360RA 球形 3D 监视器")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08))
    }

    private func setView(yaw: Double, pitch: Double) {
        self.yaw = yaw; self.pitch = pitch; orbitRevision += 1
    }

    private var positions: [ADMObjectPosition] {
        player.mpegHLayout.speakerPositions.map { speaker in
            var item = speaker
            let index = item.ordinal - 1
            let level = player.isMPEGH && player.levels.indices.contains(index) ? player.levels[index] : 0
            item.level = level; item.signalLevel = level; item.visibility = 1
            item.bedMuted = player.isMPEGH && !player.channelEnabled(index)
            return item
        }
    }
}
