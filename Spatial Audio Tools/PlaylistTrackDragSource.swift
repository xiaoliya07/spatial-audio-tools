import AppKit
import SwiftUI

/// Capture the pointer across row moves. Vertical movement reorders locally;
/// leaving the row horizontally hands the same drag over to native file DnD.
struct PlaylistTrackDragSource: NSViewRepresentable {
    let url: URL
    let onSelect: () -> Void
    var preview: ((CGSize, CGFloat) -> NSImage?)?
    let onMove: (CGSize) -> Void
    let onEnd: () -> Void

    func makeNSView(context: Context) -> DragView {
        let view = DragView()
        view.setAccessibilityElement(false)
        updateNSView(view, context: context)
        return view
    }

    func updateNSView(_ view: DragView, context: Context) {
        view.url = url
        view.onSelect = onSelect
        view.preview = preview
        view.onMove = onMove
        view.onEnd = onEnd
    }

    static func dismantleNSView(_ view: DragView, coordinator: ()) { view.finish() }

    @MainActor final class DragView: NSView, NSDraggingSource {
        var url: URL?
        var onSelect: (() -> Void)?
        var preview: ((CGSize, CGFloat) -> NSImage?)?
        var onMove: ((CGSize) -> Void)?
        var onEnd: (() -> Void)?
        private var pressPoint: NSPoint?
        private var initialFrame: NSRect = .zero
        private var didDrag = false
        private var externalDrag = false

        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func mouseDown(with event: NSEvent) {
            window?.makeFirstResponder(self)
            pressPoint = event.locationInWindow
            initialFrame = convert(bounds, to: nil)
            didDrag = false
            externalDrag = false
        }

        override func mouseDragged(with event: NSEvent) {
            guard !externalDrag, let pressPoint, let url else { return }
            let point = event.locationInWindow
            let translation = CGSize(width: point.x - pressPoint.x, height: pressPoint.y - point.y)
            guard didDrag || hypot(translation.width, translation.height) >= 4 else { return }
            didDrag = true
            if point.x < initialFrame.minX - 24 || point.x > initialFrame.maxX + 24 {
                externalDrag = true
                onEnd?()
                let rowSize = bounds.size
                let image = preview?(rowSize, window?.backingScaleFactor ?? 2)
                let size = image == nil ? CGSize(width: 40, height: 40) : rowSize
                let dragImage = image ?? NSWorkspace.shared.icon(forFile: url.path)
                let location = convert(point, from: nil)
                let item = NSDraggingItem(pasteboardWriter: url as NSURL)
                item.setDraggingFrame(NSRect(x: location.x - size.width / 2, y: location.y - size.height / 2,
                                             width: size.width, height: size.height), contents: dragImage)
                let session = beginDraggingSession(with: [item], event: event, source: self)
                session.animatesToStartingPositionsOnCancelOrFail = true
            } else {
                onMove?(translation)
            }
        }

        override func mouseUp(with event: NSEvent) {
            let shouldSelect = !didDrag && pressPoint != nil && bounds.contains(convert(event.locationInWindow, from: nil))
            finish()
            if shouldSelect { onSelect?() }
        }

        override func cancelOperation(_ sender: Any?) { finish() }

        func finish() {
            if pressPoint != nil { onEnd?() }
            pressPoint = nil
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { finish() }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}
