import SwiftUI

/// amdl 配置的 GUI 表单。字段直接绑定 `config`，改动经 `onFieldChange` 立即写回 config.yaml。
/// 布局：分组可折叠，展开后字段按折半规则流入左右两列，每列内「标签左 + 控件右」，控件右边缘对齐到列边界。
struct AMDLConfigFormSection: View {
    @Binding var config: AMDLConfigValues
    var onFieldChange: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 当前展开的分组 id。默认只展开「常规设置」以保持紧凑。
    @State private var expandedGroups: Set<String> = ["general"]

    private static let groupOrder = ["general", "media", "paths", "lyrics", "artwork", "tags", "convert"]

    private func bind<T>(_ keyPath: WritableKeyPath<AMDLConfigValues, T>) -> Binding<T> {
        Binding(
            get: { config[keyPath: keyPath] },
            set: { newValue in
                var updated = config
                updated[keyPath: keyPath] = newValue
                config = updated
                onFieldChange()
            }
        )
    }

    private func toggle(_ id: String) {
        withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
            if expandedGroups.contains(id) { expandedGroups.remove(id) } else { expandedGroups.insert(id) }
        }
    }

    private func setAll(_ expanded: Bool) {
        withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
            expandedGroups = expanded ? Set(Self.groupOrder) : []
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text("共 \(Self.groupOrder.count) 组 · 已展开 \(expandedGroups.count) 组")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("展开全部", systemImage: "chevron.down") { setAll(true) }
                    .buttonStyle(.borderless)
                Button("折叠全部", systemImage: "chevron.up") { setAll(false) }
                    .buttonStyle(.borderless)
            }
            .padding(.bottom, 2)

            LazyVStack(alignment: .leading, spacing: 10) {
                generalGroup
                mediaGroup
                pathsGroup
                lyricsGroup
                artworkGroup
                tagsGroup
                convertGroup
            }
        }
    }

    private func isExpanded(_ id: String) -> Bool { expandedGroups.contains(id) }

    // MARK: - 1. 常规设置（8 项 → 左 4 右 4）

    private var generalGroup: some View {
        AMDLConfigGroup(title: "常规设置", symbol: "gearshape",
                        isExpanded: isExpanded("general"), onToggle: { toggle("general") }) {
            ConfigColumns {
                ConfigTextFieldRow(label: "本地服务地址", hint: "wrapper-lite HTTP API 端点", text: bind(\.liteServer))
                ConfigTextFieldRow(label: "媒体用户令牌", hint: "用于 Station 下载", text: bind(\.mediaUserToken))
                ConfigTextFieldRow(label: "接口语言", hint: "如 en-US、zh-Hans-CN", text: bind(\.language))
                ConfigSecureFieldRow(label: "授权令牌", hint: "Apple Music Bearer token", text: bind(\.authorizationToken))
            } trailing: {
                ConfigTextFieldRow(label: "代理", hint: "http:// 或 socks5://", text: bind(\.proxy))
                ConfigTextFieldRow(label: "地区", hint: "storefront 国家代码", text: bind(\.storefront))
                ConfigStepperRow(label: "内存缓冲上限", value: bind(\.maxMemoryLimit), range: 32...2048, step: 32, unit: " MB")
                ConfigToggleRow(label: "出错即退出", hint: "下载错误时直接退出而非交互询问", isOn: bind(\.exitOnError))
            }
        }
    }

    // MARK: - 2. 音质与流媒体（7 项 → 左 4 右 3）

    private var mediaGroup: some View {
        AMDLConfigGroup(title: "音质与流媒体", symbol: "waveform",
                        isExpanded: isExpanded("media"), onToggle: { toggle("media") }) {
            ConfigColumns {
                ConfigPickerRow(label: "M3U8 获取模式", selection: bind(\.getM3u8Mode),
                               options: [("hires", "自动检测高解析"), ("all", "全部流")])
                ConfigPickerRow(label: "ALAC 采样率上限", selection: bind(\.alacMax),
                               options: [(192000, "192 kHz"), (96000, "96 kHz"), (48000, "48 kHz"), (44100, "44.1 kHz")])
                ConfigPickerRow(label: "全景声码率上限", selection: bind(\.atmosMax),
                               options: [(2768, "2768 kbps"), (2448, "2448 kbps")])
                ConfigPickerRow(label: "AAC 流规格", selection: bind(\.aacType),
                               options: [("aac-lc", "AAC-LC"), ("aac", "AAC"), ("aac-binaural", "双耳"), ("aac-downmix", "下混")])
            } trailing: {
                ConfigToggleRow(label: "修复受损 ALAC", hint: "自动修补异常的 ALAC 数据包", isOn: bind(\.alacFix))
                ConfigPickerRow(label: "MV 音轨编码", selection: bind(\.mvAudioType),
                               options: [("atmos", "杜比全景声"), ("ac3", "AC-3"), ("aac", "AAC")])
                ConfigPickerRow(label: "MV 分辨率上限", selection: bind(\.mvMax),
                               options: [(2160, "4K (2160)"), (1080, "1080"), (720, "720")])
            }
        }
    }

    // MARK: - 3. 存储路径与命名（12 项 → 左 6 右 6）

    private var pathsGroup: some View {
        AMDLConfigGroup(title: "存储路径与命名", symbol: "folder",
                        isExpanded: isExpanded("paths"), onToggle: { toggle("paths") }) {
            ConfigColumns {
                ConfigTextFieldRow(label: "ALAC 目录", text: bind(\.pathAlac))
                ConfigTextFieldRow(label: "全景声目录", text: bind(\.pathAtmos))
                ConfigTextFieldRow(label: "AAC 目录", text: bind(\.pathAac))
                ConfigTextFieldRow(label: "MV 目录", text: bind(\.pathMv))
                ConfigTextFieldRow(label: "专辑文件夹", hint: "{AlbumName}、{ArtistName} 等", text: bind(\.albumFolder))
                ConfigTextFieldRow(label: "播放列表文件夹", hint: "{PlaylistName}、{PlaylistId} 等", text: bind(\.playlistFolder))
            } trailing: {
                ConfigTextFieldRow(label: "艺人文件夹", hint: "{UrlArtistName}、{ArtistId} 等", text: bind(\.artistFolder))
                ConfigTextFieldRow(label: "单曲文件", hint: "{SongNumer}、{SongName} 等", text: bind(\.songFile))
                ConfigStepperRow(label: "名称长度上限", value: bind(\.limitMax), range: 20...400, step: 10, unit: " 字符")
                ConfigTextFieldRow(label: "显式标签", hint: "留空关闭", text: bind(\.explicitTag))
                ConfigTextFieldRow(label: "纯净标签", hint: "留空关闭", text: bind(\.cleanTag))
                ConfigTextFieldRow(label: "数字母带标签", hint: "留空关闭", text: bind(\.appleMasterTag))
            }
        }
    }

    // MARK: - 4. 歌词（5 项 → 左 3 右 2）

    private var lyricsGroup: some View {
        AMDLConfigGroup(title: "歌词元数据", symbol: "text.quote",
                        isExpanded: isExpanded("lyrics"), onToggle: { toggle("lyrics") }) {
            ConfigColumns {
                ConfigToggleRow(label: "保存 .lrc 文件", isOn: bind(\.lyricsSaveFile))
                ConfigToggleRow(label: "内嵌歌词", hint: "写入音频容器标签", isOn: bind(\.lyricsEmbed))
                ConfigPickerRow(label: "歌词类型", selection: bind(\.lyricsType),
                               options: [("lyrics", "逐行"), ("syllable-lyrics", "逐词")])
            } trailing: {
                ConfigPickerRow(label: "歌词文件格式", selection: bind(\.lyricsFormat),
                               options: [("lrc", "LRC"), ("ttml", "TTML")])
                ConfigPickerRow(label: "附加歌词", selection: bind(\.lyricsExtra),
                               options: [("", "无"), ("translation", "翻译"), ("pronunciation", "注音")])
            }
        }
    }

    // MARK: - 5. 封面（7 项 → 左 4 右 3）

    private var artworkGroup: some View {
        AMDLConfigGroup(title: "封面图片", symbol: "photo",
                        isExpanded: isExpanded("artwork"), onToggle: { toggle("artwork") }) {
            ConfigColumns {
                ConfigToggleRow(label: "内嵌封面", isOn: bind(\.artworkEmbed))
                ConfigPickerRow(label: "封面分辨率", selection: bind(\.artworkSize),
                               options: [("5000x5000", "5000×5000"), ("3000x3000", "3000×3000"), ("1400x1400", "1400×1400")])
                ConfigPickerRow(label: "图片格式", selection: bind(\.artworkFormat),
                               options: [("jpg", "JPG"), ("png", "PNG"), ("original", "原始")])
                ConfigToggleRow(label: "保存艺人横幅", isOn: bind(\.artworkSaveArtist))
            } trailing: {
                ConfigToggleRow(label: "保存动态封面", hint: "需要 ffmpeg", isOn: bind(\.artworkSaveAnimated))
                ConfigToggleRow(label: "Emby 动态封面", hint: "需要 ffmpeg", isOn: bind(\.artworkEmbyAnimated))
                ConfigToggleRow(label: "播放列表单独封面", isOn: bind(\.artworkDlForPlaylist))
            }
        }
    }

    // MARK: - 6. 标签（3 项 → 左 2 右 1）

    private var tagsGroup: some View {
        AMDLConfigGroup(title: "元数据标签", symbol: "tag",
                        isExpanded: isExpanded("tags"), onToggle: { toggle("tags") }) {
            ConfigColumns {
                ConfigToggleRow(label: "写入 iTunes 排序标签", isOn: bind(\.tagsSortOrder))
                ConfigToggleRow(label: "写入 iTunes 目录 ID", isOn: bind(\.tagsItunesId))
            } trailing: {
                ConfigToggleRow(label: "播放列表用原始歌曲信息", isOn: bind(\.tagsUseSonginfoForPlaylist))
            }
        }
    }

    // MARK: - 7. 转换（11 项 → 左 6 右 5）

    private var convertGroup: some View {
        AMDLConfigGroup(title: "下载后转换", symbol: "arrow.triangle.2.circlepath",
                        isExpanded: isExpanded("convert"), onToggle: { toggle("convert") }) {
            ConfigColumns {
                ConfigToggleRow(label: "启用下载后转换", hint: "需要 ffmpeg", isOn: bind(\.convertAfterDownload))
                ConfigPickerRow(label: "目标格式", selection: bind(\.convertFormat),
                               options: [("flac", "FLAC"), ("mp3", "MP3"), ("opus", "Opus"), ("wav", "WAV"), ("copy", "复制")])
                ConfigToggleRow(label: "保留原文件", isOn: bind(\.convertKeepOriginal))
                ConfigToggleRow(label: "源格式一致时跳过", isOn: bind(\.convertSkipIfSourceMatches))
                ConfigTextFieldRow(label: "FFmpeg 路径", text: bind(\.convertFfmpegPath))
                ConfigTextFieldRow(label: "附加参数", hint: "直接传给 ffmpeg", text: bind(\.convertExtraArgs))
            } trailing: {
                ConfigToggleRow(label: "保留元数据", isOn: bind(\.convertWithMetadata))
                ConfigToggleRow(label: "有损转无损提示", isOn: bind(\.convertWarnLossyToLossless))
                ConfigToggleRow(label: "跳过有损转无损", isOn: bind(\.convertSkipLossyToLossless))
                ConfigToggleRow(label: "检测损坏 ALAC", isOn: bind(\.convertCheckBadAlac))
                ConfigToggleRow(label: "删除损坏 ALAC", isOn: bind(\.convertDeleteBadAlac))
            }
        }
    }
}

// MARK: - 可折叠分组容器

private struct AMDLConfigGroup<Content: View>: View {
    let title: String
    let symbol: String
    let isExpanded: Bool
    let onToggle: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: onToggle) {
                HStack(spacing: 8) {
                    Label(title, systemImage: symbol).font(.headline)
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 0 : -90))
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                content
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(0.12)))
                    .padding(.top, 2)
            }
        }
    }
}

// MARK: - 两列容器

/// 左右两列并排，宽度相等、顶部对齐。每列内控件右边缘对齐到列右边界。
private struct ConfigColumns<Leading: View, Trailing: View>: View {
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .top, spacing: ConfigLayout.columnSpacing) {
            VStack(alignment: .leading, spacing: 10) { leading }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 10) { trailing }
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - 布局常量

private enum ConfigLayout {
    static let labelWidth: CGFloat = 132
    /// 右侧控件槽宽度：Picker/Stepper/Toggle 在此槽内右对齐，与 TextField 的行尾齐平。
    static let controlWidth: CGFloat = 170
    static let spacing: CGFloat = 8
    static let columnSpacing: CGFloat = 20
}

// MARK: - 控件行（标签左 · 控件右对齐）

private struct ConfigTextFieldRow: View {
    let label: String
    var hint: String? = nil
    @Binding var text: String

    var body: some View {
        HStack(spacing: ConfigLayout.spacing) {
            Text(label).font(.callout)
                .frame(width: ConfigLayout.labelWidth, alignment: .leading).lineLimit(1)
            TextField(hint ?? label, text: $text).textFieldStyle(.roundedBorder)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(hint ?? label)
    }
}

private struct ConfigSecureFieldRow: View {
    let label: String
    var hint: String? = nil
    @Binding var text: String

    var body: some View {
        HStack(spacing: ConfigLayout.spacing) {
            Text(label).font(.callout)
                .frame(width: ConfigLayout.labelWidth, alignment: .leading).lineLimit(1)
            SecureField(hint ?? label, text: $text).textFieldStyle(.roundedBorder)
                .frame(maxWidth: .infinity)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(hint ?? label)
    }
}

private struct ConfigToggleRow: View {
    let label: String
    var hint: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: ConfigLayout.spacing) {
            Text(label).font(.callout)
                .frame(width: ConfigLayout.labelWidth, alignment: .leading).lineLimit(1)
            Spacer(minLength: ConfigLayout.spacing)
            Toggle("", isOn: $isOn).labelsHidden().toggleStyle(.switch)
                .frame(width: ConfigLayout.controlWidth, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .help(hint ?? label)
    }
}

private struct ConfigPickerRow<T: Hashable>: View {
    let label: String
    @Binding var selection: T
    let options: [(value: T, title: String)]

    var body: some View {
        HStack(spacing: ConfigLayout.spacing) {
            Text(label).font(.callout)
                .frame(width: ConfigLayout.labelWidth, alignment: .leading).lineLimit(1)
            Spacer(minLength: ConfigLayout.spacing)
            Picker(label, selection: $selection) {
                ForEach(0..<options.count, id: \.self) { index in
                    Text(options[index].title).tag(options[index].value)
                }
            }
            .labelsHidden()
            .fixedSize()
            .frame(width: ConfigLayout.controlWidth, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ConfigStepperRow: View {
    let label: String
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int
    var unit: String = ""

    var body: some View {
        HStack(spacing: ConfigLayout.spacing) {
            Text(label).font(.callout)
                .frame(width: ConfigLayout.labelWidth, alignment: .leading).lineLimit(1)
            Spacer(minLength: ConfigLayout.spacing)
            Stepper("\(value)\(unit)", value: $value, in: range, step: step)
                .fixedSize()
                .frame(width: ConfigLayout.controlWidth, alignment: .trailing)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}