import AppKit
import SwiftUI

private struct LayoutPickerHarness: View {
    @ObservedObject var model: RADecoderModel

    var body: some View {
        TrailingMenuPicker(title: "扬声器布局", selection: $model.speakerLayout,
            items: model.availableLayouts.map { ($0, "\($0.title)（\($0.channelLabels.count) 声道）") })
            .frame(width: 350, height: 40)
    }
}

@main struct RAExportLayoutPickerSmoke {
    @MainActor static func popup(in view: NSView) -> NSPopUpButton? {
        (view as? NSPopUpButton) ?? view.subviews.lazy.compactMap { popup(in: $0) }.first
    }

    @MainActor static func run() async throws {
        let model = RADecoderModel()
        let host = NSHostingView(rootView: LayoutPickerHarness(model: model))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        guard let button = popup(in: host) else { preconditionFailure("Native layout picker missing") }
        let titles = model.availableLayouts.map { "\($0.title)（\($0.channelLabels.count) 声道）" }
        precondition(button.itemTitles == titles, "Duplicate layout titles changed the menu order or count")

        for (index, layout) in model.availableLayouts.enumerated() {
            button.selectItem(at: index)
            precondition(NSApp.sendAction(button.action!, to: button.target, from: button))
            precondition(model.speakerLayout == layout, "Native selection mapped to the wrong CICP layout")
            precondition(model.selectedMonoIndices.count == layout.channelLabels.count,
                         "Export channel count differs from the selected layout")
            try await Task.sleep(for: .milliseconds(40))
            host.layoutSubtreeIfNeeded()
            precondition(button.indexOfSelectedItem == index && button.titleOfSelectedItem == titles[index],
                         "SwiftUI update changed the displayed layout after selection")
        }
        model.speakerLayout = .standard22Point2
        try await Task.sleep(for: .milliseconds(40))
        host.layoutSubtreeIfNeeded()
        precondition(button.titleOfSelectedItem == "22.2（24 声道）" && model.selectedMonoIndices.count == 24,
                     "22.2 must display and export all 24 channels")
        print("PASS native layout picker: both 4.0 entries, every CICP selection, state refresh and 22.2 / 24-channel export agree")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL layout picker: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
