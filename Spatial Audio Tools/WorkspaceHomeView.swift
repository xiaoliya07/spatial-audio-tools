import SwiftUI

/// A quiet introduction to the app, separate from the persistent player controls.
struct WorkspaceHomeView: View {
    @ScaledMetric(relativeTo: .largeTitle) private var headingSize = 34
    @AppStorage(WorkspacePlaybackBackground.storageKey) private var followsPlaybackBackground = false
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system

    @AppStorage("workspaceGlassBlur") private var glassBlur = 0.5

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                VStack(alignment: .leading, spacing: 36) {
                    introduction

                    VStack(alignment: .leading, spacing: 16) {
                        ThemeColorButton()
                            .frame(width: 220)
                        Picker(selection: $appearance) {
                            ForEach(AppAppearance.allCases) { option in
                                Text(option.title).tag(option)
                            }
                        } label: {
                            Label("外观", systemImage: "circle.lefthalf.filled")
                        }
                        .pickerStyle(.segmented)
                        .frame(width: 300)
                        Slider(value: $glassBlur, in: 0...1) {
                            Text("液态玻璃模糊度")
                        } minimumValueLabel: {
                            Text("通透")
                        } maximumValueLabel: {
                            Text("磨砂")
                        }
                        .frame(maxWidth: 300)
                        .accessibilityValue("\(Int((glassBlur * 100).rounded()))%")
                        Toggle("全局背景跟随播放页", isOn: $followsPlaybackBackground)
                            .toggleStyle(.switch)
                        Text("使用播放页的封面背景色，保留深色模式的灰度与浅色模式的白度。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    VStack(alignment: .leading, spacing: 24) {
                        capability("播放本地音乐", symbol: "headphones", assetName: "SpatialAudioLogo",
                            description: "支持 Dolby Atmos、360 Reality Audio、Audio Vivid 和 ADM BWF，可快速切换 5.1、7.1.4、9.1.6 等扬声器布局。播放列表会读取歌曲名称、歌手和封面；有内嵌歌词的歌曲可同步显示歌词，也可点击歌词跳到对应段落。")
                        Divider()
                        capability("查看空间视图", symbol: "view.3d",
                            description: "3D 视图监视器随播放显示声音对象的位置变化，电平表显示各声道和对象的音量。可以单独监听或静音声床与对象，检查某段人声、乐器或环境声的分布。点击播放栏的封面进入全窗口播放，可切换歌词、播放列表和空间视图，收起后回到原来的页面。")
                        Divider()
                        capability("解码与导出", symbol: "waveform.path",
                            description: "将空间音频按指定扬声器布局渲染为多声道 WAV 或拆分为单声道文件。或将 Dolby Atmos 音频重构为 ADM BWF 主文档。你也可以添加 ADM BWF 来渲染 Dolby Atmos 音频。")
                    }

                }
                .textSelection(.enabled)
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, geometry.size.width < 560 ? 8 : 32)
                .padding(.top, min(64, max(24, geometry.size.height * 0.07)))
                .padding(.bottom, PlaybackTransportView.contentClearance + 32)
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Spatial Audio Tools")
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("空间音频播放与解码")
                .font(.system(size: headingSize, weight: .bold))
                .tracking(-0.5)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text("在 Mac 上听空间音频、查看声场、解码和导出文件。用于日常听歌，也方便检查混音和准备制作素材。")
                .font(.title3)
                .foregroundStyle(.secondary)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func capability(_ title: String, symbol: String, assetName: String? = nil, description: String) -> some View {
        HStack(alignment: .top, spacing: 18) {
            Group {
                if let assetName {
                    Image(assetName)
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 23, height: 23)
                } else {
                    Image(systemName: symbol)
                        .font(.system(size: 23, weight: .regular))
                }
            }
                .foregroundStyle(.secondary)
                .frame(width: 30, height: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text(description)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
