import AppKit
import SwiftUI
import Combine

@MainActor private final class MonitorVisibility: ObservableObject {
    @Published var expanded = true
    @Published var pageVisible = true
}

private struct MonitorFixture: View {
    @ObservedObject var visibility: MonitorVisibility
    var body: some View {
        VStack {
            PlaybackSection(title: "3D 对象监视器", expanded: $visibility.expanded) {
                SpeakerRoomSceneView(yaw: -0.8, pitch: 0.3, zoom: 1,
                                     speakers: SpeakerMonitorLayout(), highlightedSpeaker: nil,
                                     showsSpeakers: false, onRotate: { _, _ in }, onInteractionBegan: {})
                    .frame(height: 260)
            }
            Spacer()
        }
        .opacity(visibility.pageVisible ? 1 : 0)
        .padding(12)
    }
}

@main struct MonitorLifecycleSmoke {
    @MainActor static func host(in view: NSView) -> SpeakerRoomSceneHost? {
        if let scene = view as? SpeakerRoomSceneHost { return scene }
        return view.subviews.lazy.compactMap { host(in: $0) }.first
    }

    @MainActor static func run() async throws {
        let state = MonitorVisibility()
        let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 520, height: 420),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let hosting = NSHostingView(rootView: MonitorFixture(visibility: state))
        window.contentView = hosting
        window.orderFront(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        guard let original = host(in: hosting), let scene = original.canvas.scene else {
            throw CocoaError(.coderReadCorrupt)
        }
        let nodes = scene.rootNode.childNodes.map(ObjectIdentifier.init)
        for cycle in 0..<6 {
            withAnimation(.easeInOut(duration: 0.18)) { state.expanded = false }
            try await Task.sleep(for: .milliseconds(220))
            precondition(host(in: hosting) === original, "Collapse must retain the native view")
            state.pageVisible = false
            try await Task.sleep(for: .milliseconds(30))
            state.pageVisible = true
            withAnimation(.easeInOut(duration: 0.18)) { state.expanded = true }
            try await Task.sleep(for: .milliseconds(220))
            precondition(host(in: hosting) === original && original.canvas.scene === scene,
                         "Reopen must reuse the same SceneKit scene, cycle \(cycle)")
            precondition(scene.rootNode.childNodes.map(ObjectIdentifier.init) == nodes,
                         "Toggling must not recreate scene geometry")
            precondition(!original.isShowingResizeFrame && original.canvas.bounds.height > 200,
                         "No stale resize overlay may survive reopening")
        }
        print("PASS six animated disclosure/page visibility cycles retain one native view and scene")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL monitor lifecycle: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
