import AppKit
import QuartzCore

/// Scrolling commits at display cadence even when a held note takes longer to
/// paint. A row has at most one running paint and one replacement snapshot.
@MainActor
final class PlaybackLyricsRasterRenderer {
    private struct PaintKey: Equatable {
        let revision: UInt64
        let size: CGSize
        let scale: CGFloat
    }

    /// This layer is an immutable drawing snapshot. Only the serial paint
    /// queue touches it; live layers and their contents stay on the main actor.
    private final class Snapshot: @unchecked Sendable {
        let key: PaintKey
        private let text: LyricsTextLayer

        init(source: LyricsTextLayer, key: PaintKey) {
            self.key = key
            text = LyricsTextLayer()
            text.bounds = source.bounds
            text.contentsScale = source.contentsScale
            text.drawingPadding = source.drawingPadding
            text.lyricLayout = source.lyricLayout
            text.string = (source.string as? NSAttributedString).map(NSAttributedString.init(attributedString:))
        }

        func render() -> CGImage? { text.rasterImage(scale: key.scale) }
    }

    private static let queue = DispatchQueue(label: "com.xiaoliya.spatools.lyrics.paint", qos: .userInteractive)
    private let sharp: LyricsTextLayer
    private let soft: LyricsTextLayer
    private var requested: PaintKey?
    private var pending: Snapshot?
    private var running = false

    init(sharp: LyricsTextLayer, soft: LyricsTextLayer) {
        self.sharp = sharp
        self.soft = soft
    }

    func prepare() {
        let key = PaintKey(revision: sharp.paintRevision, size: sharp.bounds.size,
                           scale: max(1, sharp.contentsScale))
        guard requested != key else { return }
        requested = key
        let snapshot = Snapshot(source: sharp, key: key)
        if running { pending = snapshot }
        else { render(snapshot) }
    }

    private func render(_ snapshot: Snapshot) {
        running = true
        Self.queue.async { [weak self] in
            let image = autoreleasepool { snapshot.render() }
            Task { @MainActor [weak self] in
                guard let self else { return }
                // A resize must never receive an image in the old coordinate
                // system. Newer word paint can follow in the next job.
                if let image, let requested,
                   snapshot.key.size == requested.size, snapshot.key.scale == requested.scale {
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    sharp.contents = image
                    soft.contents = image
                    CATransaction.commit()
                }
                running = false
                if let next = pending {
                    pending = nil
                    render(next)
                }
            }
        }
    }
}
