import SwiftUI

/// MPEG-H renders real PCM to CICP speakers. These are fixed output speaker
/// positions from the decoder ROM, not a fabricated ADM object timeline.
struct RAPlaybackMonitorView: View {
    @ObservedObject var player: PlaybackModel
    var fullscreen = false
    @AppStorage("raPlaybackMonitorStyle") private var monitorStyle: ObjectMonitorStyle = .logicPro
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("监视器样式")
                Picker("360RA 监视器样式", selection: $monitorStyle) {
                    ForEach(ObjectMonitorStyle.allCases) { Text($0.displayName).tag($0) }
                }.labelsHidden().fixedSize()
                Spacer(minLength: 0)
                Text("CICP \(player.mpegHLayout.cicp) · \(player.mpegHLayout.title)")
                    .foregroundStyle(.secondary)
            }.controlSize(.small)
            SpeakerObjectMonitorView(speakers: SpeakerMonitorLayout(), showsSpeakers: false,
                                     objects: positions, zoomEnabled: false, verticalControls: true,
                                     monitorStyle: monitorStyle, showsObjectNumbers: true)
                .frame(height: fullscreen ? nil : 320)
                .background(Color(nsColor: SpeakerRoomSceneCanvas.surfaceColor(for: colorScheme, style: monitorStyle)),
                            in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
        }.padding(.top, 8)
    }

    private var positions: [ADMObjectPosition] {
        player.mpegHLayout.speakerPositions.map { speaker in
            var item = speaker
            let index = item.ordinal - 1
            let level = player.isMPEGH && player.levels.indices.contains(index) ? player.levels[index] : 0
            item.level = level; item.signalLevel = level
            // Fixed speaker markers stay visible at silence; positions don't move.
            item.visibility = 1
            item.bedMuted = player.isMPEGH && !player.channelEnabled(index)
            return item
        }
    }
}
