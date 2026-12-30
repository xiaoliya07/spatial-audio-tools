import AppKit
import SwiftUI

/// SwiftUI's macOS Picker doesn't expose the popup cell's text alignment.
struct TrailingMenuPicker<Value: Hashable>: NSViewRepresentable {
    let title: String
    @Binding var selection: Value
    let items: [(value: Value, title: String)]
    var disabledValues: Set<Value> = []
    var controlSize: NSControl.ControlSize = .regular
    @Environment(\.isEnabled) private var isEnabled
    @AppStorage(AppThemeAccent.storageKey) private var accent = AppThemeAccent.system

    func makeCoordinator() -> Coordinator { Coordinator(selection: $selection) }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        button.target = context.coordinator
        button.action = #selector(Coordinator.selectItem(_:))
        button.controlSize = controlSize
        button.font = .systemFont(ofSize: NSFont.systemFontSize(for: controlSize))
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.selection = $selection
        context.coordinator.values = items.map(\.value)
        let locale = context.environment.locale
        let title = WorkspaceLanguage.text(title, locale: locale)
        let titles = items.map { WorkspaceLanguage.text($0.title, locale: locale) }
        let enabledStates = items.map { !disabledValues.contains($0.value) }
        context.coordinator.enabledValues = enabledStates
        if button.itemTitles != titles || button.menu?.items.map(\.isEnabled) != enabledStates {
            // NSPopUpButton.addItems moves existing titles instead of keeping
            // duplicates, which breaks the index-to-value mapping (e.g. 4.0).
            let menu = NSMenu(title: title)
            menu.autoenablesItems = false
            for (index, itemTitle) in titles.enumerated() {
                let menuItem = NSMenuItem(title: itemTitle, action: nil, keyEquivalent: "")
                menuItem.isEnabled = enabledStates[index]
                menu.addItem(menuItem)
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
        let intrinsicSize = nsView.intrinsicContentSize
        guard controlSize == .small, let width = proposal.width else { return intrinsicSize }
        return CGSize(width: min(width, intrinsicSize.width), height: intrinsicSize.height)
    }

    @MainActor final class Coordinator: NSObject {
        var selection: Binding<Value>
        var values: [Value] = []
        var enabledValues: [Bool] = []

        init(selection: Binding<Value>) { self.selection = selection }

        @objc func selectItem(_ sender: NSPopUpButton) {
            let index = sender.indexOfSelectedItem
            guard values.indices.contains(index), enabledValues.indices.contains(index), enabledValues[index] else { return }
            selection.wrappedValue = values[index]
        }
    }
}
