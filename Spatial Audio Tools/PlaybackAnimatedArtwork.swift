import AppKit
import AVFoundation
import SwiftUI
import CoreImage

enum ToolbarReflection {
    static let axis = WorkspaceToolbar.top + WorkspaceToolbar.height
    static let depth = axis + 26
    static let blur: CGFloat = 14
}

// Only the narrow strip is filtered. Both layers use the same decoded video.
final class ToolbarVideoReflection: CALayer {
    private let mirror = AVPlayerLayer()
    private let crop = CALayer()
    private let fade = CAGradientLayer()

    override init() {
        super.init()
        mirror.videoGravity = .resizeAspectFill
        mirror.masksToBounds = true
        mirror.setAffineTransform(CGAffineTransform(scaleX: 1, y: -1))
        crop.masksToBounds = true
        crop.addSublayer(mirror)
        crop.filters = [CIFilter(name: "CIGaussianBlur", parameters: [
            kCIInputRadiusKey: ToolbarReflection.blur
        ])].compactMap { $0 }
        addSublayer(crop)
        fade.colors = [NSColor.black.cgColor, NSColor.black.cgColor, NSColor.clear.cgColor]
        fade.locations = [0, 0.38, 1]
        mask = fade
    }
    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError("Use init()") }

    func sync(with source: AVPlayerLayer, flipped: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if mirror.player !== source.player { mirror.player = source.player }
        let size = source.bounds.size
        let depth = min(size.height, ToolbarReflection.depth)
        let padding = ToolbarReflection.blur * 2
        frame = CGRect(x: 0, y: flipped ? 0 : size.height - depth, width: size.width, height: depth)
        crop.frame = bounds.insetBy(dx: 0, dy: -padding)
        let top = 2 * ToolbarReflection.axis - size.height
        mirror.position = CGPoint(x: size.width / 2, y: padding + (flipped ? top + size.height / 2 : depth - top - size.height / 2))
        mirror.bounds = CGRect(origin: .zero, size: size)
        fade.frame = bounds
        fade.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        fade.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        CATransaction.commit()
    }
}

/// Decoration only: video audio never enters the music player's output.
struct PlaybackAnimatedArtwork: NSViewRepresentable {
    let url: URL
    let playing: Bool
    var fadesIn = true
    var waitForFrame = false

    var reflectsToolbar = false

    func makeNSView(context: Context) -> AnimatedArtworkSurface { AnimatedArtworkSurface() }
    func updateNSView(_ view: AnimatedArtworkSurface, context: Context) {
        view.waitForFrame = waitForFrame
        view.reflectsToolbar = reflectsToolbar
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
    private var reflection: ToolbarVideoReflection?
    var reflectsToolbar = false {
        didSet {
            guard oldValue != reflectsToolbar else { return }
            reflection?.removeFromSuperlayer()
            reflection = reflectsToolbar ? ToolbarVideoReflection() : nil
            if let reflection { layer?.addSublayer(reflection) }
            needsLayout = true
        }
    }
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
        reflection?.sync(with: videoLayer, flipped: isFlipped)
        reflection?.opacity = videoLayer.opacity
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
                    reflection?.opacity = videoLayer.opacity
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
        reflection?.sync(with: videoLayer, flipped: isFlipped)
        reflection?.opacity = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        videoLayer.opacity = 0
        CATransaction.commit()
        sourceURL = nil
    }
}
