import Combine
import SwiftUI
import UniformTypeIdentifiers

struct AtmosQueueReordering: ViewModifier {
    let model: ConversionModel
    let itemID: UUID
    let url: URL
    let enabled: Bool
    let select: () -> Void
    private static let typeIdentifier = "com.xiaoliya.spatools.render-queue-item"

    func body(content: Content) -> some View {
        content.modifier(DecodeQueueReordering(itemID: itemID,
            orderedIDs: model.queueItems.map(\.id), url: url, enabled: enabled, select: select,
            move: { model.moveQueueItem($0, to: $1, afterTarget: $2) }))
    }

    static func dragProvider(itemID: UUID, url: URL) -> NSItemProvider {
        DecodeQueueReordering.dragProvider(itemID: itemID, url: url, typeIdentifier: typeIdentifier)
    }
}

struct DecodeQueueReordering: ViewModifier {
    let itemID: UUID
    let orderedIDs: [UUID]
    let url: URL
    let enabled: Bool
    let select: () -> Void
    let move: (UUID, UUID, Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .modifier(ListReorderRow(itemID: itemID.uuidString, url: url, enabled: enabled,
                select: select, move: { target, after in
                    guard let targetID = UUID(uuidString: target) else { return }
                    move(itemID, targetID, after)
                }))
            .accessibilityAction(named: "上移") { move(by: -1) }
            .accessibilityAction(named: "下移") { move(by: 1) }
    }

    /// File dragging is separate from the local sorting gesture.
    static func dragProvider(itemID: UUID, url: URL, typeIdentifier: String) -> NSItemProvider {
        let provider = NSItemProvider(object: url as NSURL)
        provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .all) { completion in
            completion(Data(itemID.uuidString.utf8), nil)
            return nil
        }
        return provider
    }

    private func move(by offset: Int) {
        guard enabled, let index = orderedIDs.firstIndex(of: itemID), orderedIDs.indices.contains(index + offset) else { return }
        withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
            move(itemID, orderedIDs[index + offset], offset > 0)
        }
    }
}

/// Fixed slots for one gesture prevent animated geometry from moving the
/// target back under the pointer. Models remain the source of the actual order.
@MainActor final class ListReorderState: ObservableObject {
    struct Destination: Equatable {
        let itemID: String
        let after: Bool
    }
    struct Drag: Equatable {
        let sourceID: String
        var offset: CGSize
    }
    let coordinateSpace = UUID()
    var frames: [String: CGRect] = [:]
    @Published private(set) var drag: Drag?
    private var slots: [CGRect] = []
    private var order: [String] = []
    private var originalIndex = 0

    func update(sourceID: String, translation: CGSize, move: (Destination) -> Void) {
        guard frames[sourceID] != nil else { cancel(); return }
        if drag == nil {
            let rows = frames.filter { !$0.value.isEmpty }.sorted { $0.value.midY < $1.value.midY }
            guard let index = rows.firstIndex(where: { $0.key == sourceID }) else { return }
            slots = rows.map(\.value)
            order = rows.map(\.key)
            originalIndex = index
        }
        guard drag == nil || drag?.sourceID == sourceID,
              let current = order.firstIndex(of: sourceID) else { return }
        let center = slots[originalIndex].midY + translation.height
        let destination = slots.indices.min { abs(slots[$0].midY - center) < abs(slots[$1].midY - center) } ?? current
        if destination != current {
            let target = Destination(itemID: order[destination], after: destination > current)
            order.remove(at: current)
            order.insert(sourceID, at: destination)
            move(target)
        }
        drag = Drag(sourceID: sourceID, offset: CGSize(width: translation.width,
            height: translation.height + slots[originalIndex].midY - slots[destination].midY))
    }

    func cancel() {
        drag = nil
        slots = []
        order = []
    }
}

private struct ListReorderFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, latest in latest })
    }
}

struct ReorderableList: ViewModifier {
    @StateObject private var state = ListReorderState()

    func body(content: Content) -> some View {
        content
            .environmentObject(state)
            .coordinateSpace(name: state.coordinateSpace)
            .onPreferenceChange(ListReorderFrames.self) { state.frames = $0 }
            .onDisappear { state.cancel() }
    }
}

/// Only the trailing action controls are excluded from the whole-row drag.
private struct ListReorderControlsWidth: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ListReorderControls: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            GeometryReader { geometry in
                Color.clear.preference(key: ListReorderControlsWidth.self, value: geometry.size.width)
            }
        }
    }
}

struct ListReorderRow: ViewModifier {
    let itemID: String
    let url: URL
    var enabled = true
    let select: () -> Void
    let move: (String, Bool) -> Void
    var preview: ((CGSize, CGFloat) -> NSImage?)? = nil
    @EnvironmentObject private var state: ListReorderState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var controlsWidth: CGFloat = 0

    private var active: Bool { state.drag?.sourceID == itemID }

    func body(content: Content) -> some View {
        content
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: ListReorderFrames.self,
                        value: [itemID: geometry.frame(in: .named(state.coordinateSpace))])
                }
            }
            .onPreferenceChange(ListReorderControlsWidth.self) { controlsWidth = $0 }
            .overlay {
                if enabled {
                    PlaylistTrackDragSource(url: url, onSelect: select, preview: preview,
                        onMove: { translation in
                            state.update(sourceID: itemID, translation: translation) { target in
                                withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
                                    move(target.itemID, target.after)
                                }
                            }
                        }, onEnd: { state.cancel() })
                        .padding(.trailing, controlsWidth)
                        .accessibilityHidden(true)
                }
            }
            .shadow(color: .black.opacity(active ? 0.18 : 0), radius: active ? 8 : 0, y: active ? 3 : 0)
            .offset(active ? state.drag?.offset ?? .zero : .zero)
            .zIndex(active ? 1 : 0)
            // The grabbed row follows the pointer without lag; the other rows
            // still animate to their new slots through the model transaction.
            .transaction { transaction in if active { transaction.animation = nil } }
            .onChange(of: enabled) { _, enabled in if !enabled && active { state.cancel() } }
            .help("上下拖动调整顺序，横向拖出可添加到另一列表")
    }
}

struct QueueReorderMenu: View {
    let itemID: UUID
    let orderedIDs: [UUID]
    let enabled: Bool
    let move: (UUID, UUID, Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button("上移", systemImage: "arrow.up") { move(by: -1) }
            .disabled(!enabled || orderedIDs.first == itemID)
        Button("下移", systemImage: "arrow.down") { move(by: 1) }
            .disabled(!enabled || orderedIDs.last == itemID)
    }

    private func move(by offset: Int) {
        guard let index = orderedIDs.firstIndex(of: itemID), orderedIDs.indices.contains(index + offset) else { return }
        withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
            move(itemID, orderedIDs[index + offset], offset > 0)
        }
    }
}
