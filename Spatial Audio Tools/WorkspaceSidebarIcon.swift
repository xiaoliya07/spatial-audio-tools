import SwiftUI

/// Template images preserve the supplied artwork's alpha while inheriting the sidebar tint.
struct WorkspaceSidebarIcon: View {
    let page: WorkspacePage

    private var assetName: String? {
        switch page {
        case .speakerLayout: nil
        case .spatialPlayback: "SpatialAudioLogo"
        case .atmosRendering: nil
        case .decode360RA: "Sidebar360RA"
        case .decodeAudioVivid: "SidebarAudioVivid"
        default: nil
        }
    }

    var body: some View {
        Group {
            if page == .atmosRendering {
                Image(systemName: "waveform.circle").font(.system(size: 16))
            } else if page == .appleMusicDownload {
                Image("SidebarAppleMusic")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
            } else if let assetName {
                Image(assetName)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .padding(page == .spatialPlayback ? 2 : 0)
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
