import AppKit
import SwiftUI

/// AppKit owns only the drag image and its pointer anchor; the playlist
/// continues to own selection, metadata, and file importing in SwiftUI.
struct PlaylistTrackDragSource: NSViewRepresentable {
    let url: URL
    let excludedTrailingWidth: CGFloat
    let onSelect: () -> Void
    let preview: (CGSize, CGFloat) -> NSImage?

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.setAccessibilityElement(false)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: DragView, context: Context) {
        view.url = url
        view.excludedTrailingWidth = excludedTrailingWidth
        view.onSelect = onSelect
        view.preview = preview
    }

    @MainActor final class DragView: NSView, NSDraggingSource {
        var url: URL?
        var excludedTrailingWidth: CGFloat = 0
        var onSelect: (() -> Void)?
        var preview: ((CGSize, CGFloat) -> NSImage?)?
        private var pressPoint: NSPoint?
        private var didDrag = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            pressPoint = convert(event.locationInWindow, from: nil)
            didDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            let point = convert(event.locationInWindow, from: nil)
            guard !didDrag, let pressPoint, let url,
                  hypot(point.x - pressPoint.x, point.y - pressPoint.y) >= 4 else { return }
            let size = CGSize(width: bounds.width + excludedTrailingWidth, height: bounds.height)
            guard let image = preview?(size, window?.backingScaleFactor ?? 2) else { return }
            didDrag = true
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            // Use the current event location in source-view coordinates so
            // the pointer stays at the center regardless of the grab point.
            item.setDraggingFrame(NSRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                         width: size.width, height: size.height), contents: image)
            let session = beginDraggingSession(with: [item], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
        }

        override func mouseUp(with event: NSEvent) {
            if !didDrag, pressPoint != nil, bounds.contains(convert(event.locationInWindow, from: nil)) {
                onSelect?()
            }
            pressPoint = nil
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }
    }
}
