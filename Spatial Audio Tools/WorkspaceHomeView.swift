import SwiftUI

enum OtherDecoders {
    static let storageKey = "workspaceShowsOtherDecoders"
}

enum ADMEncodingPagePreference {
    static let storageKey = "workspaceShowsADMEncodingPage"
    static var isAvailable: Bool {
        guard let resources = Bundle.main.resourceURL else { return false }
        return FileManager.default.fileExists(atPath: resources.appendingPathComponent("ADMEncoder").path)
    }
}

struct WorkspaceHomeView: View {
    @AppStorage(ADMEncodingPagePreference.storageKey) private var showsADMEncoding = false
    let openPage: (WorkspacePage) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Spatial Audio Tools")
                        .font(.largeTitle.weight(.bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("在 Mac 上播放 Dolby Atmos、360 Reality Audio 和 Audio Vivid，用 3D 监视器查看声音对象与通道电平。也可以将消费端音频解码为多声道 PCM 或重构为 ADM BWF，或导出监视器视频。")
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
                    destination(.atmosRendering, "解码杜比全景声、360RA 和菁彩声（Audio Vivid）。")
                }

                tools("渲染与制作") {
                    if ADMEncodingPagePreference.isAvailable && showsADMEncoding {
                        destination(.admRendering, "将 ADM BWF 编码为消费端音频格式。")
                    }
                    destination(.admOptimization, "分析和优化 ADM 对象。")
                    destination(.monitorVideoExport, "把 3D 对象监视器导出为视频。")
                    destination(.speakerLayout, "查看和调整 3D 扬声器布局。")
                }

            }
            .frame(maxWidth: 960, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.top, 16)
            .padding(.bottom, PlaybackTransportView.contentClearance + 24)
            .frame(maxWidth: .infinity)
        }
    }

    private func tools<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(LocalizedStringKey(title)).font(.headline).accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 194, maximum: 310), spacing: 12, alignment: .topLeading)],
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
                    Text(LocalizedStringKey(page.title)).font(.callout.weight(.semibold))
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                Text(LocalizedStringKey(detail))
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
        .accessibilityLabel(Text(LocalizedStringKey(page.title)))
        .accessibilityHint(Text(LocalizedStringKey(detail)))
        .accessibilityIdentifier("home-\(page.rawValue)")
    }

}

private struct PlaybackGainSettings: View {
    @ObservedObject var player: PlaybackModel

    var body: some View {
        Section("音量补偿") {
            Toggle("双耳音量补偿测试", isOn: $player.gainTest.enabled)
                .toggleStyle(.switch)
            if player.gainTest.enabled {
                ForEach(BinauralPlaybackSource.allCases, id: \.self) { source in
                    let db = player.gainTest[source]
                    HStack(spacing: 8) {
                        Text(LocalizedStringKey(source.rawValue))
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
    @AppStorage("workspace.language") private var language = "zh-Hans"
    @AppStorage(ADMEncodingPagePreference.storageKey) private var showsADMEncoding = false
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
                Picker("界面语言", selection: $language) {
                    Text(verbatim: "简体中文").tag("zh-Hans")
                    Text(verbatim: "English").tag("en")
                }
                Text("重新打开 App 后，系统菜单和文件对话框会使用所选语言。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                #if BINAURAL_APP
                if category == .general {
                    general
                } else {
                    BinauralSettingsView(controller: .shared)
                    PlaybackGainSettings(player: player)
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
                Text(LocalizedStringKey(item.rawValue)).tag(item)
            }
        }
        .labelsHidden()
        .accessibilityLabel("设置分类")
    }
    #endif

    @ViewBuilder private var general: some View {
        if ADMEncodingPagePreference.isAvailable {
            Section("音频工具") {
                Toggle("显示 Dolby Atmos 渲染器", isOn: $showsADMEncoding)
            }
        }
        Section("外观") {
            Picker("外观模式", selection: $appearance) {
                ForEach(AppAppearance.allCases) { option in
                    Text(LocalizedStringKey(option.title)).tag(option)
                }
            }
            Picker("主题色", selection: $accent) {
                ForEach(AppThemeAccent.allCases) { option in
                    Text(LocalizedStringKey(option.title)).tag(option)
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

    }

    private var blurPercentage: String {
        glassBlur.formatted(.percent.precision(.fractionLength(0)))
    }
}
