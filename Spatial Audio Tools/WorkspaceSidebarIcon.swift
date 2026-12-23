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
            } else if page == .admRendering {
                ZStack {
                    ZStack {
                        Image("SidebarAtmos")
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                        AtmosRendererArrow()
                            .stroke(.black, style: StrokeStyle(lineWidth: 2.8, lineCap: .round, lineJoin: .round))
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    AtmosRendererArrow()
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.15, lineCap: .round, lineJoin: .round))
                }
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

private struct AtmosRendererArrow: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = min(rect.width, rect.height) / 20
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * scale, y: rect.minY + y * scale)
        }

        var path = Path()
        path.move(to: point(1.8, 14.6))
        path.addLine(to: point(6.3, 14.6))
        path.move(to: point(4.8, 13.1))
        path.addLine(to: point(6.3, 14.6))
        path.addLine(to: point(4.8, 16.1))
        return path
    }
}
