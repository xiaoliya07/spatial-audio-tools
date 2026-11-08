import SwiftUI

struct WorkspaceLogoPatternProtectedBounds: PreferenceKey {
    static let defaultValue: [Anchor<CGRect>] = []

    static func reduce(value: inout [Anchor<CGRect>], nextValue: () -> [Anchor<CGRect>]) {
        value.append(contentsOf: nextValue())
    }
}

extension View {
    func protectsWorkspaceLogoPattern() -> some View {
        anchorPreference(key: WorkspaceLogoPatternProtectedBounds.self, value: .bounds) { [$0] }
    }

    func workspaceLogoPatternBackground(page: WorkspacePage) -> some View {
        backgroundPreferenceValue(WorkspaceLogoPatternProtectedBounds.self) { bounds in
            GeometryReader { geometry in
                WorkspaceModuleLogoPattern(page: page,
                    protectedRects: bounds.map { geometry[$0] })
            }
        }
    }
}

/// A subtle page-level module-logo texture, kept clear of interactive controls.
struct WorkspaceModuleLogoPattern: View {
    let page: WorkspacePage
    var protectedRects: [CGRect] = []

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var style: Style? {
        switch page {
        case .atmosRendering:
            Style(assetName: "SidebarAtmos")
        case .decode360RA:
            Style(assetName: "Sidebar360RA")
        case .decodeAudioVivid:
            Style(assetName: "SidebarAudioVivid")
        case .admRendering:
            Style(assetName: "SidebarAtmos")
        default:
            nil
        }
    }

    var body: some View {
        if let style {
            Canvas { context, size in
                guard let logo = context.resolveSymbol(id: "moduleLogo") else { return }
                let margin = style.markSize / 2 + 7
                guard size.width >= margin * 2, size.height >= margin * 2 else { return }
                let rows = Int((size.height - margin * 2) / style.stepY)
                let columns = Int((size.width - margin * 2) / style.stepX)
                let opacity = style.opacity * (reduceTransparency ? 0.7 : 1)

                for row in 0...rows {
                    let y = margin + CGFloat(row) * style.stepY
                    let offset = row.isMultiple(of: 2) ? 0 : style.stepX / 2
                    for column in 0...columns {
                        let x = margin + CGFloat(column) * style.stepX + offset
                        guard x <= size.width - margin else { continue }
                        let logoRect = CGRect(x: x - style.markSize / 2,
                                              y: y - style.markSize / 2,
                                              width: style.markSize, height: style.markSize)
                        guard !protectedRects.contains(where: {
                            $0.insetBy(dx: -5, dy: -5).intersects(logoRect)
                        }) else { continue }
                        var stamp = context
                        stamp.opacity = opacity
                        stamp.translateBy(x: x, y: y)
                        stamp.draw(logo, at: .zero)
                    }
                }
            } symbols: {
                Color(.sRGB, red: 0.4, green: 0.4, blue: 0.4, opacity: 1)
                    .frame(width: 18, height: 18)
                    .mask {
                        Image(style.assetName)
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                    }
                    .tag("moduleLogo")
            }
            .clipped()
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }

    private struct Style {
        let assetName: String
        var markSize: CGFloat { 18 }
        var stepX: CGFloat { 46 }
        var stepY: CGFloat { 32 }
        var opacity: Double { 0.14 }
    }
}
