import AVFoundation

@MainActor
final class PlayerAudioPlayback {
    private let item: AVPlayerItem
    private let player: AVPlayer
    let channelCount: UInt32?

    init(asset: AVURLAsset, channelCount: UInt32?, start: Double) {
        self.channelCount = channelCount
        item = AVPlayerItem(asset: asset)
        item.allowedAudioSpatializationFormats = .multichannel
        player = AVPlayer(playerItem: item)
        player.actionAtItemEnd = .pause
        if start > 0 {
            player.seek(to: CMTime(seconds: start, preferredTimescale: 48_000),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    var currentTime: CMTime { player.currentTime() }
    var finished: Bool {
        player.rate == 0 && item.duration.isNumeric && item.duration > .zero &&
            (item.duration - currentTime).seconds <= 0.05
    }

    func setVolume(_ volume: Float) { player.volume = min(volume, 1) }
    func play() { player.play() }
    func pause() { player.pause() }
    func stop() {
        pause()
        player.replaceCurrentItem(with: nil)
    }

    var failure: Error? {
        guard item.status == .failed else { return nil }
        return item.error ?? Failure.rendering
    }

    enum Failure: LocalizedError {
        case unreadableTrack, rendering

        var errorDescription: String? {
            switch self {
            case .unreadableTrack: "系统无法读取压缩音轨。"
            case .rendering: "系统无法渲染此音轨。"
            }
        }
    }
}
