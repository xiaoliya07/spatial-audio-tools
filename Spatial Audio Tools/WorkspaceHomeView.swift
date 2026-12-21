import SwiftUI

enum OtherDecoders {
    static let storageKey = "workspaceShowsOtherDecoders"
}

struct WorkspaceHomeView: View {
    let openPage: (WorkspacePage) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Spatial Audio Tools")
                        .font(.largeTitle.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("在 Mac 上播放 Dolby Atmos、360 Reality Audio 和 Audio Vivid，用 3D 监视器查看声音对象与通道电平。也可以解码和渲染音频、优化 ADM BWF，或导出监视器视频。")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: 620, alignment: .leading)
                }

                tools("播放") {
                    destination(.spatialPlayback, "播放本地音频，查看 3D 对象、通道电平和歌词。")
                    destination(.appleMusicDownload, "浏览曲目、专辑和播放列表。")
                }

                tools("解码") {
                    destination(.atmosRendering, "解码 Dolby Atmos 和 AC-4，导出 PCM 或 ADM BWF。")
                    destination(.decode360RA, "将 MPEG-H 3D Audio 解码为扬声器通道。")
                    destination(.decodeAudioVivid, "将 AV3A 解码为所选扬声器布局。")
                }

                tools("渲染与制作") {
                    destination(.admRendering, "将 ADM BWF 渲染为 Dolby Atmos。")
                    destination(.admOptimization, "分析和优化 ADM 对象。")
                    destination(.monitorVideoExport, "把 3D 对象监视器导出为视频。")
                    destination(.speakerLayout, "查看和调整 3D 扬声器布局。")
                }

            }
            .frame(maxWidth: 960, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, PlaybackTransportView.contentClearance + 24)
            .frame(maxWidth: .infinity)
        }
    }

    private func tools<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 194), spacing: 12, alignment: .topLeading)],
                      alignment: .leading, spacing: 12, content: content)
        }
    }

    private func destination(_ page: WorkspacePage, _ detail: String) -> some View {
        Button {
            openPage(page)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 7) {
                    WorkspaceSidebarIcon(page: page)
                        .accessibilityHidden(true)
                    Text(page.title).font(.callout.weight(.semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, minHeight: 74, alignment: .topLeading)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(AppPressButtonStyle())
        .accessibilityLabel(page.title)
        .accessibilityHint(detail)
        .accessibilityIdentifier("home-\(page.rawValue)")
    }

}

private struct PlaybackGainSettings: View {
    @ObservedObject var player: PlaybackModel

    var body: some View {
        Section {
            Toggle("双耳音量补偿测试", isOn: $player.gainTest.enabled)
                .toggleStyle(.switch)
            if player.gainTest.enabled {
                ForEach(BinauralPlaybackSource.allCases, id: \.self) { source in
                    let db = player.gainTest[source]
                    HStack(spacing: 8) {
                        Text(source.rawValue)
                            .foregroundStyle(player.activeGainSource == source ? Color.accentColor : Color.primary)
                        Spacer(minLength: 2)
                        Button { player.gainTest[source] -= 0.5 } label: { Image(systemName: "minus") }
                            .buttonStyle(.bordered)
                            .disabled(db <= -18)
                            .accessibilityLabel("降低" + source.rawValue + "音量")
                        Text(String(format: "%+.1f dB", db))
                            .monospacedDigit().frame(width: 66)
                        Button { player.gainTest[source] += 0.5 } label: { Image(systemName: "plus") }
                            .buttonStyle(.bordered)
                            .disabled(db >= 18)
                            .accessibilityLabel("提高" + source.rawValue + "音量")
                    }
                }
                HStack {
                    Text(player.activeGainSource.map { "当前播放 · " + $0.rawValue } ?? "仅双耳播放生效")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("全部归零") { player.gainTest = PlaybackGainTest(enabled: true) }
                }
                .font(.caption)
            }
        }
    }
}

struct WorkspaceSettingsView: View {
    let player: PlaybackModel
    @AppStorage(OtherDecoders.storageKey) private var showsOtherDecoders = false
    @AppStorage(WorkspacePlaybackBackground.storageKey) private var followsPlaybackBackground = false
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system
    @AppStorage(AppThemeAccent.storageKey) private var accent = AppThemeAccent.system
    @AppStorage("workspaceGlassBlur") private var glassBlur = 0.5

    #if BINAURAL_APP
    @SceneStorage("workspace.settings.category") private var category = SettingsCategory.general
    #endif

    var body: some View {
        VStack(spacing: 0) {
            #if BINAURAL_APP
            ViewThatFits(in: .horizontal) {
                categories.pickerStyle(.segmented).fixedSize(horizontal: true, vertical: false)
                categories.pickerStyle(.menu)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            #endif
            Form {
                #if BINAURAL_APP
                if category == .general {
                    general
                } else {
                    if category == .binaural {
                        PlaybackGainSettings(player: player)
                    }
                    BinauralSettingsView(controller: .shared, category: category)
                }
                #else
                general
                #endif
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .toggleStyle(.switch)
            .contentMargins(.bottom, PlaybackTransportView.contentClearance + 16, for: .scrollContent)
            #if BINAURAL_APP
            .id(category)
            #endif
        }
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
    }

    #if BINAURAL_APP
    private var categories: some View {
        Picker("设置分类", selection: $category) {
            ForEach(SettingsCategory.allCases, id: \.self) { item in
                Text(item.rawValue).tag(item)
            }
        }
        .labelsHidden()
        .accessibilityLabel("设置分类")
    }
    #endif

    @ViewBuilder private var general: some View {
        Section("外观") {
            Picker("外观模式", selection: $appearance) {
                ForEach(AppAppearance.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
            Picker("主题色", selection: $accent) {
                ForEach(AppThemeAccent.allCases) { option in
                    Text(option.title).tag(option)
                }
            }
        }
        Section("窗口与背景") {
            LabeledContent("液态玻璃模糊度") {
                HStack(spacing: 10) {
                    Slider(value: $glassBlur, in: 0...1) {
                        Text("液态玻璃模糊度")
                    }
                    .labelsHidden()
                    .frame(maxWidth: 150)
                    .accessibilityValue(blurPercentage)
                    Text(blurPercentage)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 42, alignment: .trailing)
                        .accessibilityHidden(true)
                }
            }
            Toggle("全局背景跟随播放页", isOn: $followsPlaybackBackground)
        }
        Section("实验功能") {
            Toggle(isOn: $showsOtherDecoders) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("其他解码器")
                    Text("在解码页和播放器中显示 Cavern、OpenJOC 和 MacindecodeAC4。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var blurPercentage: String {
        glassBlur.formatted(.percent.precision(.fractionLength(0)))
    }
}
