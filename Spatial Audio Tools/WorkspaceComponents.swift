import AppKit
import SwiftUI

struct SidebarItem: View {
    let page: WorkspacePage
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(page.title, systemImage: page.symbol)
                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .padding(.horizontal, 11)
        }
        .buttonStyle(.plain)
        .foregroundStyle(selected ? Color.primary : Color.secondary)
        .background(
            selected ? Color.accentColor.opacity(0.13) : (hovering ? Color.primary.opacity(0.05) : .clear),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

