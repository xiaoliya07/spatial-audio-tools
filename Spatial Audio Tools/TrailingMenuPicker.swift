import AppKit
import SwiftUI

/// SwiftUI's macOS Picker doesn't expose the popup cell's text alignment.
struct TrailingMenuPicker<Value: Hashable>: NSViewRepresentable {
    let title: String
    @Binding var selection: Value
    let items: [(value: Value, title: String)]
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage(AppThemeAccent.storageKey) private var accent = AppThemeAccent.system

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectItem(_:))
        button.font = .systemFont(ofSize: NSFont.systemFontSize)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.values = items.map(\.value)
        let titles = items.map(\.title)
        if button.itemTitles != titles {
            // NSPopUpButton.addItems moves existing titles instead of keeping
            // duplicates, which breaks the index-to-value mapping (e.g. 4.0).
            let menu = NSMenu(title: title)
            menu.autoenablesItems = false
            for itemTitle in titles {
                menu.addItem(NSMenuItem(title: itemTitle, action: nil, keyEquivalent: ""))
            }
            button.menu = menu
        }
        if let index = items.firstIndex(where: { $0.value == selection }) {
            button.selectItem(at: index)
        }
        button.alignment = .right
        button.cell?.lineBreakMode = .byTruncatingMiddle
        button.isEnabled = isEnabled
        button.contentTintColor = accent.color.map { NSColor($0) }
        button.setAccessibilityLabel(title)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSPopUpButton, context: Context) -> CGSize? {
        nsView.intrinsicContentSize
    }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Value>
        var values: [Value] = []

        init(selection: Binding<Value>) { self.selection = selection }

        @objc func selectItem(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard values.indices.contains(index) else { return }
            selection.wrappedValue = values[index]
        }
    }
}
