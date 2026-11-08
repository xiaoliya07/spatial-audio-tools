import Combine
import SwiftUI
import UniformTypeIdentifiers

/// A local queue target takes priority over the window's playlist fallback.
struct FileImportDropTarget: ViewModifier {
    let title: String
    var enabled = true
    var showsFeedback = true
    let itemCounts: AnyPublisher<Int, Never>
    let accept: ([NSItemProvider]) -> Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var targeted = false
    @State private var previousCount: Int?
    @State private var addedCount = 0

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay {
                if showsFeedback {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.accentColor.opacity(targeted ? 0.07 : 0))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10)
                                .strokeBorder(Color.accentColor.opacity(targeted || addedCount > 0 ? 0.75 : 0),
                                              lineWidth: 2)
                        }
                        .padding(3)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .topTrailing) {
                if showsFeedback && (targeted || addedCount > 0) {
                    Label(targeted ? (enabled ? "松开以添加到\(title)" : "正在处理，暂不能添加")
                                   : "已添加 \(addedCount) 项到\(title)",
                          systemImage: targeted ? (enabled ? "plus.circle.fill" : "hand.raised.fill")
                                               : "checkmark.circle.fill")
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .background(.regularMaterial, in: Capsule())
                        .padding(12)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: -5)))
                        .allowsHitTesting(false)
                }
            }
            .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: targeted)
            .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: addedCount)
            .onDrop(of: [.fileURL], delegate: ImportDelegate(enabled: enabled,
                targeted: $targeted, accept: accept))
            .onReceive(itemCounts.removeDuplicates()) { count in
                if let previousCount, count > previousCount { addedCount = count - previousCount }
                previousCount = count
            }
            .task(id: addedCount) {
                guard addedCount > 0 else { return }
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                addedCount = 0
            }
    }

    private struct ImportDelegate: DropDelegate {
        let enabled: Bool
        @Binding var targeted: Bool
        let accept: ([NSItemProvider]) -> Bool

        func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.fileURL]) }
        func dropEntered(info: DropInfo) { targeted = true }
        func dropExited(info: DropInfo) { targeted = false }
        func dropUpdated(info: DropInfo) -> DropProposal? {
            DropProposal(operation: enabled ? .copy : .forbidden)
        }
        func performDrop(info: DropInfo) -> Bool {
            targeted = false
            guard enabled else { return false }
            return accept(info.itemProviders(for: [.fileURL]))
        }
    }
}

enum FileImportDrop {
    @MainActor
    static func urls(from providers: [NSItemProvider]) async -> [URL] {
        var urls: [URL] = []
        for provider in providers {
            let url: URL? = await withCheckedContinuation { continuation in
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    continuation.resume(returning: url)
                }
            }
            if let url, url.isFileURL { urls.append(url) }
        }
        return urls
    }
}
