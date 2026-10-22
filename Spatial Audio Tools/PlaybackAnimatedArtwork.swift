import AppKit
import AVFoundation
import SwiftUI

/// Decoration only: video audio never enters the music player's output.
struct PlaybackAnimatedArtwork: NSViewRepresentable {
    let url: URL
    let playing: Bool

    func makeNSView(context: Context) -> AnimatedArtworkSurface { AnimatedArtworkSurface() }
    func updateNSView(_ view: AnimatedArtworkSurface, context: Context) { view.update(url: url, playing: playing) }
    static func dismantleNSView(_ view: AnimatedArtworkSurface, coordinator: ()) { view.stop() }
}

final class AnimatedArtworkSurface: NSView {
    private(set) var sourceURL: URL?
    private(set) var player: AVQueuePlayer?
    private(set) var looper: AVPlayerLooper?
    private let videoLayer = AVPlayerLayer()
    private var readiness: NSKeyValueObservation?
    private var shouldPlay = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        videoLayer.videoGravity = .resizeAspectFill
        videoLayer.isHidden = true
        layer?.addSublayer(videoLayer)
        setAccessibilityElement(false)
    }
    convenience init() { self.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError("Use init()") }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.frame = bounds
        CATransaction.commit()
    }

    func update(url: URL, playing: Bool) {
        if sourceURL != url {
            stop()
            sourceURL = url
            let queue = AVQueuePlayer()
            queue.isMuted = true
            queue.volume = 0
            queue.preventsDisplaySleepDuringVideoPlayback = false
            player = queue
            videoLayer.player = queue
            looper = AVPlayerLooper(player: queue, templateItem: AVPlayerItem(url: url))
            readiness = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    videoLayer.isHidden = !videoLayer.isReadyForDisplay
                }
            }
        }
        shouldPlay = playing
        updatePlayback()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updatePlayback()
    }

    private func updatePlayback() {
        if shouldPlay && window != nil { player?.play() }
        else { player?.pause() }
    }

    func stop() {
        shouldPlay = false
        player?.pause()
        readiness = nil
        looper?.disableLooping()
        looper = nil
        player?.removeAllItems()
        player = nil
        videoLayer.player = nil
        videoLayer.isHidden = true
        sourceURL = nil
    }
}
