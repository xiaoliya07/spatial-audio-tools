import AVFoundation

@MainActor
final class PlayerAudioPlayback {
    private let player: AVQueuePlayer
    private var queuedItem: AVPlayerItem?
    private var queuedFile: URL?
    let channelCount: UInt32?

    init(asset: AVURLAsset, channelCount: UInt32?, start: Double) {
        self.channelCount = channelCount
        let item = AVPlayerItem(asset: asset)
        item.allowedAudioSpatializationFormats = .multichannel
        player = AVQueuePlayer(items: [item])
        player.actionAtItemEnd = .advance
        if start > 0 {
            player.seek(to: CMTime(seconds: start, preferredTimescale: 48_000),
                        toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    var queuedSuccessor: URL? { queuedFile }
    var isPlaying: Bool { player.timeControlStatus == .playing }
    var currentTime: CMTime { player.currentTime() }
    var finished: Bool {
        player.currentItem == nil ||
            (player.rate == 0 && player.currentItem.map {
                $0.duration.isNumeric && $0.duration > .zero && ($0.duration - currentTime).seconds <= 0.05
            } == true && queuedItem == nil)
    }

    func queueNext(_ file: URL?, playbackURL: URL? = nil) {
        guard file != queuedFile, player.currentItem !== queuedItem else { return }
        if let queuedItem { player.remove(queuedItem) }
        queuedItem = nil
        queuedFile = nil
        guard let file, let current = player.currentItem else { return }
        let item = AVPlayerItem(url: playbackURL ?? file)
        item.allowedAudioSpatializationFormats = .multichannel
        guard player.canInsert(item, after: current) else { return }
        player.insert(item, after: current)
        queuedItem = item
        queuedFile = file
    }

    func takeAdvancedFile() -> URL? {
        guard let queuedItem, player.currentItem === queuedItem else { return nil }
        let file = queuedFile
        self.queuedItem = nil
        queuedFile = nil
        return file
    }

    func setVolume(_ volume: Float) { player.volume = min(volume, 1) }
    func play() { player.play() }
    func pause() { player.pause() }
    func stop() {
        pause()
        player.removeAllItems()
    }

    var failure: Error? {
        guard let item = player.currentItem, item.status == .failed else { return nil }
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
