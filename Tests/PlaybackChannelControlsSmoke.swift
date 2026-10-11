import AppKit
import AVFoundation

@main
struct PlaybackChannelControlsSmoke {
    @MainActor static func main() {
        _ = NSApplication.shared
        for layout in RenderLayout.supported {
            let player = PlaybackModel()
            player.layout = layout
            for soloMode in [true, false] {
                for index in player.names.indices {
                    player.toggle(index, soloMode: soloMode)
                    let selection = soloMode ? player.solo : player.muted
                    if index < player.names.count - 1 {
                        precondition(selection == Set(0...index))
                    } else {
                        precondition(selection.isEmpty, "All channels selected must restore normal monitoring")
                    }
                }
            }
            if player.names.count > 1 {
                player.setChannel(0, soloMode: true, enabled: true)
                player.setChannel(1, soloMode: false, enabled: true)
                precondition(player.solo == [0] && player.muted == [1])
                player.setChannel(0, soloMode: false, enabled: true)
                precondition(player.solo.isEmpty)
                player.setChannel(0, soloMode: true, enabled: true)
                precondition(player.solo == [0] && !player.muted.contains(0))
                player.toggleOutput(0, soloMode: false)
                precondition(player.solo == [0], "Stereo output controls must not clear input selections")
                player.toggleOutput(0, soloMode: true)
                precondition(player.outputSolo == [0] && player.outputMuted.isEmpty)
                player.toggleOutput(1, soloMode: true)
                precondition(player.outputSolo.isEmpty)
                player.toggleOutput(0, soloMode: false)
                player.toggleOutput(1, soloMode: false)
                precondition(player.outputMuted == [0, 1] && player.solo == [0])
                player.toggleOutput(0, soloMode: true)
                precondition(player.outputSolo == [0] && player.outputMuted == [1])
                player.toggleOutput(0, soloMode: false)
                precondition(player.outputSolo.isEmpty && player.outputMuted == [0, 1])
            }
        }

        let player = PlaybackModel()
        player.layout = RenderLayout.supported.first { $0.name == "2.0" }!
        let state = PlaybackPCM(names: player.names)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128)!
        buffer.frameLength = 128
        func render() -> (Float, Float) {
            state.setChannels(muted: player.muted, solo: player.solo)
            state.outputMuted = player.outputMuted
            state.outputSolo = player.outputSolo
            precondition(state.push(Array(repeating: 0.25, count: 256)))
            state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
            return (buffer.floatChannelData![0][0], buffer.floatChannelData![1][0])
        }
        for output in [false, true] {
            for soloMode in [true, false] {
                func toggle(_ index: Int) {
                    if output { player.toggleOutput(index, soloMode: soloMode) }
                    else { player.toggle(index, soloMode: soloMode) }
                }
                toggle(0)
                let isolated = render()
                precondition(isolated.0 == (soloMode ? 0.25 : 0))
                precondition(isolated.1 == (soloMode ? 0 : 0.25))
                toggle(1)
                if output && !soloMode {
                    let muted = render()
                    precondition(muted.0 == 0 && muted.1 == 0, "Both stereo outputs may be muted")
                    toggle(0)
                    toggle(1)
                }
                let restored = render()
                precondition(restored.0 == 0.25 && restored.1 == 0.25,
                             "Full selection must restore real stereo PCM for both S and M")
            }
        }
        print("PASS: all layouts, per-channel S/M exclusion, independent output controls, simultaneous output mute and real PCM restoration")
    }
}
