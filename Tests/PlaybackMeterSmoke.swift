import AppKit
import AVFoundation

@main
struct PlaybackMeterSmoke {
    @MainActor static func main() {
        _ = NSApplication.shared
        let url = URL(fileURLWithPath: "/tmp/meter-regression.wav")
        let player = PlaybackModel()
        let state = PlaybackPCM(names: player.names)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128)!
        buffer.frameLength = 128

        func signal() {
            player.files = [url]
            player.file = url
            player.playing = true
            player.clearPeaks()
            state.lock.withLock {
                state.peaks = Array(repeating: 0, count: state.channels)
                state.outputPeaks = [0, 0]
            }
            precondition(state.push(Array(repeating: 0.25, count: 128 * state.channels)))
            state.render(128, UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList))
            _ = player.refreshMeters(from: state)
            precondition(player.heldPeaks.allSatisfy { $0 > 0 })
            precondition(player.outputHeldPeaks.allSatisfy { $0 > 0 })
        }

        func isClear() -> Bool {
            player.heldPeaks.allSatisfy { $0 == 0 } && player.outputHeldPeaks == [0, 0]
        }

        signal()
        let initial = player.outputHeldPeaks
        for _ in 0..<20 { _ = player.refreshMeters(from: state) }
        precondition(zip(player.outputHeldPeaks, initial).allSatisfy { $0 < $1 }, "Both output peaks must fall")
        for _ in 0..<30 { _ = player.refreshMeters(from: state) }
        precondition(isClear(), "Silence must clear both channel and stereo peaks")

        signal()
        player.stop()
        precondition(isClear() && player.outputLevels == [0, 0], "Stop must clear every meter")

        signal()
        player.remove(url)
        precondition(player.file == nil && isClear(), "Removing the last track must clear peaks")

        signal()
        player.clearPlaylist()
        precondition(player.files.isEmpty && isClear(), "Clearing the queue must clear peaks")

        signal()
        player.file = nil
        _ = player.refreshMeters(from: state)
        precondition(isClear(), "No selected song must leave no held peaks")

        signal()
        player.clearPeaks()
        precondition(isClear(), "Manual clear must include stereo outputs")
        print("PASS: real PCM meter signal, both output peak decays, silence, stop, deletion, empty queue and manual clear")
    }
}
