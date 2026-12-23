import AppKit
import AVFoundation
import SwiftUI

/// Decoration only: video audio never enters the music player's output.
struct PlaybackAnimatedArtwork: NSViewRepresentable {
    let url: URL
    let playing: Bool
    var fadesIn = true
    var waitForFrame = false

    func makeNSView(context: Context) -> AnimatedArtworkSurface { AnimatedArtworkSurface() }
    func updateNSView(_ view: AnimatedArtworkSurface, context: Context) {
        view.waitForFrame = waitForFrame
        view.update(url: url, playing: playing, fadesIn: fadesIn)
    }
    static func dismantleNSView(_ view: AnimatedArtworkSurface, coordinator: ()) { view.stop() }
}

final class AnimatedArtworkSurface: NSView {
    private(set) var sourceURL: URL?
    private(set) var player: AVQueuePlayer?
    private(set) var looper: AVPlayerLooper?
    private let videoLayer = AVPlayerLayer()
    var waitForFrame = false
    private var readiness: NSKeyValueObservation?
    private var shouldPlay = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        videoLayer.videoGravity = .resizeAspectFill
        videoLayer.opacity = 0
        videoLayer.masksToBounds = true
        layer?.masksToBounds = true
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
        videoLayer.contentsScale = window?.backingScaleFactor ?? 2
        videoLayer.frame = bounds
        CATransaction.commit()
    }

    func update(url: URL, playing: Bool, fadesIn: Bool) {
        if sourceURL != url {
            stop()
            sourceURL = url
            let queue = AVQueuePlayer()
            queue.isMuted = true
            queue.volume = 0
            queue.preventsDisplaySleepDuringVideoPlayback = false
            player = queue
            videoLayer.player = queue
            needsLayout = true
            let item = AVPlayerItem(url: url)
            if waitForFrame { item.preferredForwardBufferDuration = 2 }
            looper = AVPlayerLooper(player: queue, templateItem: item)
            if waitForFrame {
                for copy in queue.items() { copy.preferredForwardBufferDuration = 2 }
            }
            readiness = videoLayer.observe(\.isReadyForDisplay, options: [.initial, .new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    guard let self, sourceURL == url else { return }
                    CATransaction.begin()
                    CATransaction.setDisableActions(!fadesIn)
                    CATransaction.setAnimationDuration(0.3)
                    videoLayer.opacity = videoLayer.isReadyForDisplay ? 1 : 0
                    CATransaction.commit()
                    if waitForFrame { updatePlayback() }
                }
            }
        }
        shouldPlay = playing
        updatePlayback()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsLayout = true
        updatePlayback()
    }

    private func updatePlayback() {
        if shouldPlay && window != nil && (!waitForFrame || videoLayer.isReadyForDisplay) { player?.play() }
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
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.opacity = 0
        CATransaction.commit()
        sourceURL = nil
    }
}
