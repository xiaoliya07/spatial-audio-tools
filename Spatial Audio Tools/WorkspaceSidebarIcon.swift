import SwiftUI

/// Template images preserve the supplied artwork's alpha while inheriting the sidebar tint.
struct WorkspaceSidebarIcon: View {
    let page: WorkspacePage

    private var assetName: String? {
        switch page {
        case .atmosRendering: "SidebarAtmos"
        case .decode360RA: "Sidebar360RA"
        case .decodeAudioVivid: "SidebarAudioVivid"
        default: nil
        }
    }

    var body: some View {
        Group {
            if let assetName {
                Image(assetName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: page.symbol)
                    .font(.system(size: 16, weight: .regular))
            }
        }
        .frame(width: 20, height: 20)
        .foregroundStyle(Color.accentColor)
        .accessibilityHidden(true)
    }
}
