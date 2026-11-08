import AppKit
import Combine
import SwiftUI

private enum MenuChoice: String, CaseIterable, Hashable {
    case reference = "Dolby Reference Player"
    case cavern = "Cavernize"
    case openJOC = "OpenJOC"
}

@MainActor
private final class MenuSelection: ObservableObject {
    @Published var value = MenuChoice.reference
}

private struct MenuPickerHarness: View {
    @ObservedObject var selection: MenuSelection

    var body: some View {
        TrailingMenuPicker(title: "渲染引擎", selection: $selection.value,
                           items: MenuChoice.allCases.map { ($0, $0.rawValue) },
                           disabledValues: [.cavern])
            .frame(width: 280, height: 40)
    }
}

@main
struct TrailingMenuPickerSmoke {
    @MainActor
    private static func popup(in view: NSView) -> NSPopUpButton? {
        (view as? NSPopUpButton) ?? view.subviews.lazy.compactMap { popup(in: $0) }.first
    }

    @MainActor
    private static func run() async throws {
        let selection = MenuSelection()
        let host = NSHostingView(rootView: MenuPickerHarness(selection: selection))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 80),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        guard let button = popup(in: host), let menu = button.menu else {
            throw NSError(domain: "TrailingMenuPickerSmoke", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Native engine menu is missing"])
        }
        let expectedTitles = MenuChoice.allCases.map(\.rawValue)
        guard button.itemTitles == expectedTitles, menu.items.map(\.isEnabled) == [true, false, true] else {
            throw NSError(domain: "TrailingMenuPickerSmoke", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Menu omitted an engine or did not disable the unsupported choice"])
        }

        button.selectItem(at: 1)
        _ = NSApp.sendAction(button.action!, to: button.target, from: button)
        guard selection.value == .reference else {
            throw NSError(domain: "TrailingMenuPickerSmoke", code: 3,
                          userInfo: [NSLocalizedDescriptionKey: "Disabled engine changed the selection"])
        }
        button.selectItem(at: 2)
        _ = NSApp.sendAction(button.action!, to: button.target, from: button)
        guard selection.value == .openJOC else {
            throw NSError(domain: "TrailingMenuPickerSmoke", code: 4,
                          userInfo: [NSLocalizedDescriptionKey: "Enabled engine did not update the selection"])
        }
        print("PASS native engine menu lists every option, disables unsupported choices and selects enabled choices")
    }

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await run(); exit(0) }
            catch { print("FAIL native engine menu: \(error)"); exit(1) }
        }
        NSApplication.shared.run()
    }
}
