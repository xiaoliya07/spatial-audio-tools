import Foundation

/// 一首歌的可用音频档位，来自 m3u8 主播放列表的 EXT-X-MEDIA 条目。
struct AudioVariant: Identifiable, Hashable, Sendable {
    let id: String
    /// m3u8 里的 groupID，例如 audio-stereo-256、audio-atmos-2768。
    let groupID: String
    /// 编码：ALAC / AAC / HE-AAC / E-AC-3 (Atmos) / AC-3。
    let codec: String
    /// 码率 Kbps（Atmos/AAC），或采样率 Hz（ALAC）。
    let bitrateOrSampleRate: Int
    /// 位深度（仅 ALAC）。
    let bitDepth: Int?
    /// 声道描述，如 2、16/JOC、2/-/BINAURAL。
    let channels: String
    /// 渲染类型：标准 / 双耳(binaural) / 下混(downmix)。
    let render: AudioVariantRender
    /// 对应 amdl 的 --aac-type 取值。
    let aacType: String?

    enum AudioVariantRender: String, Sendable {
        case standard, binaural, downmix
    }

    var kind: AudioVariantKind {
        if codec == "E-AC-3" || groupID.contains("atmos") { return .atmos }
        if codec == "ALAC" { return .alac }
        if codec == "AC-3" { return .ac3 }
        return .aac
    }

    enum AudioVariantKind: String, Sendable {
        case atmos, alac, ac3, aac
    }

    /// 分组标题：杜比全景声 / 无损 / AAC 双耳 / AAC 下混 / AAC。
    var categoryTitle: String {
        switch kind {
        case .atmos: return "杜比全景声"
        case .alac: return "无损"
        case .ac3: return "杜比音频"
        case .aac:
            switch render {
            case .standard: return "高品质"
            case .binaural: return "高品质双耳"
            case .downmix: return "高品质下混"
            }
        }
    }

    /// 行内按钮短标签：只显示码率或采样率。
    var shortTitle: String {
        switch kind {
        case .atmos: return "\(bitrateOrSampleRate)kbps"
        case .alac: return "\(bitrateOrSampleRate / 1000)k \(bitDepth ?? 0)bit"
        case .ac3: return "\(bitrateOrSampleRate)kbps"
        case .aac: return "\(bitrateOrSampleRate)kbps"
        }
    }

    var displayTitle: String {
        switch kind {
        case .atmos:
            return "杜比全景声 · \(bitrateOrSampleRate) Kbps"
        case .alac:
            return "ALAC · \(bitDepth ?? 0)-bit / \(bitrateOrSampleRate / 1000) kHz"
        case .ac3:
            return "杜比音频 · \(bitrateOrSampleRate) Kbps"
        case .aac:
            var text = "高品质 · \(bitrateOrSampleRate) Kbps"
            switch render {
            case .binaural: text += " · 双耳"
            case .downmix: text += " · 下混"
            case .standard: break
            }
            return text
        }
    }
}

/// 一首歌的完整音频信息：用于「查询原数据」面板与「下载其他品质」菜单。
struct TrackAudioProfile: Identifiable, @unchecked Sendable {
    let id = UUID()
    let trackID: String
    let variants: [AudioVariant]
    /// catalog API 返回的完整歌曲元数据（原始 attributes 字典）。
    var metadata: [String: Any] = [:]

    /// 杜比全景声最高码率档位。
    var bestAtmos: AudioVariant? {
        variants.filter { $0.kind == .atmos }.max { $0.bitrateOrSampleRate < $1.bitrateOrSampleRate }
    }
    /// ALAC 最高采样率档位。
    var bestALAC: AudioVariant? {
        variants.filter { $0.kind == .alac }.max {
            ($0.bitrateOrSampleRate, $0.bitDepth ?? 0) < ($1.bitrateOrSampleRate, $1.bitDepth ?? 0)
        }
    }
    /// AAC 编码列表（含 HE-AAC）。
    var aacVariants: [AudioVariant] {
        variants.filter { $0.kind == .aac }
    }

    /// 按类别归纳的五行下载档位：杜比全景声、无损、AAC 下混、AAC 双耳、AAC。
    /// 每行取该类别的最高码率。
    var groupedVariants: [AudioVariant] {
        var result: [AudioVariant] = []
        if let atmos = bestAtmos { result.append(atmos) }
        if let alac = bestALAC { result.append(alac) }
        // AAC 三类：标准 / 双耳 / 下混，各自取最高码率。
        let aac = aacVariants
        if let downmix = aac.filter({ $0.render == .downmix })
            .max(by: { $0.bitrateOrSampleRate < $1.bitrateOrSampleRate }) {
            result.append(downmix)
        }
        if let binaural = aac.filter({ $0.render == .binaural })
            .max(by: { $0.bitrateOrSampleRate < $1.bitrateOrSampleRate }) {
            result.append(binaural)
        }
        if let standard = aac.filter({ $0.render == .standard })
            .max(by: { $0.bitrateOrSampleRate < $1.bitrateOrSampleRate }) {
            result.append(standard)
        }
        return result
    }

    /// 该曲目的最高品质描述，用于「检测最高品质」模式。
    ///
    /// 规则：同时有无损与杜比全景声时两行都显示；只有其一时显示对应那行；
    /// 没有无损时显示最高 AAC 档位。每行用换行分隔。
    /// 例：ALAC 2ch 24bit 48kHz / EAC3JOC 16ch 768kbps
    var bestQualityDescription: String? {
        /// channels 可能是 "2"、"16/JOC"、"2/-/BINAURAL"，只取开头的声道数。
        func channelCount(_ raw: String) -> String {
            let digits = raw.prefix { $0.isNumber }
            return digits.isEmpty ? raw : String(digits)
        }

        var lines: [String] = []
        if let alac = bestALAC {
            var fields = ["ALAC", "\(channelCount(alac.channels))ch"]
            if let bit = alac.bitDepth, bit > 0 { fields.append("\(bit)bit") }
            if alac.bitrateOrSampleRate > 0 {
                let rate = Double(alac.bitrateOrSampleRate) / 1000
                fields.append("\(rate.formatted(.number.precision(.fractionLength(0...3))))kHz")
            }
            lines.append(fields.joined(separator: " "))
        }
        if let atmos = bestAtmos {
            let bitrate = atmos.bitrateOrSampleRate
            let rate = bitrate > 0 ? " \(bitrate)kbps" : ""
            lines.append("EAC3JOC \(channelCount(atmos.channels))ch\(rate)")
        }
        if bestALAC == nil,
           let aac = aacVariants.max(by: { $0.bitrateOrSampleRate < $1.bitrateOrSampleRate }) {
            var fields = [aac.codec]
            if !aac.channels.isEmpty { fields.append("\(channelCount(aac.channels))ch") }
            if aac.bitrateOrSampleRate > 0 { fields.append("\(aac.bitrateOrSampleRate)kbps") }
            lines.append(fields.joined(separator: " "))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    /// 按类别分组的完整档位：每行一个类别，行内含该类别的全部码率。
    struct VariantCategory: Identifiable, Sendable {
        let title: String
        let variants: [AudioVariant]
        var id: String { title }
    }

    /// 聚合多首曲目的档位，按类别去重（同一码率只保留一个）。
    static func categories(from profiles: [TrackAudioProfile]) -> [VariantCategory] {
        // 收集所有档位，按 groupID 去重。
        var seen = Set<String>()
        var all: [AudioVariant] = []
        for profile in profiles {
            for variant in profile.variants where !seen.contains(variant.groupID) {
                seen.insert(variant.groupID)
                all.append(variant)
            }
        }
        // 按类别分组。
        let order = ["杜比全景声", "无损", "高品质下混", "高品质双耳", "高品质"]
        var groups: [String: [AudioVariant]] = [:]
        for variant in all {
            groups[variant.categoryTitle, default: []].append(variant)
        }
        // 每类内部按码率从高到低。
        var result: [VariantCategory] = []
        for title in order {
            guard let list = groups[title], !list.isEmpty else { continue }
            let sorted = list.sorted { $0.bitrateOrSampleRate > $1.bitrateOrSampleRate }
            result.append(VariantCategory(title: title, variants: sorted))
        }
        return result
    }

    /// 「查询原数据」面板要展示的三行摘要。
    var summaryLines: [String] {
        var lines: [String] = []
        if let atmos = bestAtmos {
            lines.append("杜比全景声最高编码：E-AC-3 · \(atmos.bitrateOrSampleRate) Kbps · \(atmos.channels)")
        }
        if let alac = bestALAC {
            lines.append("ALAC 最高：\(alac.bitDepth ?? 0)-bit / \(alac.bitrateOrSampleRate / 1000) kHz")
        }
        for aac in aacVariants {
            lines.append("高品质编码：\(aac.displayTitle)")
        }
        return lines
    }

    /// 展示给用户的全部元数据行（catalog 字段 + 音频规格）。
    var allMetadataLines: [(label: String, value: String)] {
        var lines: [(String, String)] = []
        let labels: [(key: String, label: String)] = [
            ("name", "曲名"),
            ("artistName", "艺人"),
            ("albumName", "专辑"),
            ("composerName", "作曲"),
            ("genreNames", "流派"),
            ("releaseDate", "发行日期"),
            ("durationInMillis", "时长"),
            ("isrc", "ISRC"),
            ("discNumber", "盘号"),
            ("trackNumber", "序号"),
            ("contentRating", "分级"),
            ("audioLocale", "音频地区"),
            ("hasLyrics", "歌词"),
            ("hasTimeSyncedLyrics", "逐字歌词"),
            ("isAppleDigitalMaster", "Apple 数字母带"),
            ("isMasteredForItunes", "iTunes 母带"),
            ("isVocalAttenuationAllowed", "人声衰减"),
            ("isPopular", "热门歌曲"),
        ]
        for (key, label) in labels {
            guard let value = metadata[key] else { continue }
            let text: String
            switch value {
            case let s as String:
                text = s
            case let arr as [String]:
                text = arr.joined(separator: ", ")
            case let b as Bool:
                text = b ? "是" : "否"
            case let n as NSNumber:
                // NSNumber 兼容 Int/Double；盘号序号等整数正常显示数字。
                if key == "durationInMillis" {
                    let total = n.intValue / 1000
                    text = String(format: "%d:%02d", total / 60, total % 60)
                } else {
                    text = "\(n.intValue)"
                }
            default:
                text = String(describing: value)
            }
            lines.append((label, text))
        }
        return lines
    }
}

/// 制作人员的一个分组（出演 / 作曲作词 / 制作混音）。
struct TrackCreditsSection: Identifiable, Sendable {
    let id: String
    /// 分组标题，如 "PERFORMING ARTISTS"、"Composition & Lyrics"。
    let title: String
    let items: [TrackCreditPerson]

    struct TrackCreditPerson: Identifiable, Sendable {
        let id: String
        let name: String
        let roles: [String]
    }

    /// 把 credits 分组的 kind 转成中文标题。
    static func localizedTitle(forKind kind: String, rawTitle: String) -> String {
        switch kind {
        case "performer": return "表演者"
        case "composer-and-lyrics": return "作曲 & 作词"
        case "production-and-engineering": return "制作 & 混音"
        default: return rawTitle
        }
    }

    /// 把角色英文名转成中文（Apple Music 官方中文名）。
    static func localizedRole(_ role: String) -> String {
        // Assistant 前缀：助理 + 后面部分的中文。
        if role.hasPrefix("Assistant ") {
            let rest = String(role.dropFirst("Assistant ".count))
            return "助理" + localizedRole(rest)
        }
        // Additional 前缀：其他 + 后面部分的中文（官方：Additional Engineer = 其他工程师）。
        if role.hasPrefix("Additional ") {
            let rest = String(role.dropFirst("Additional ".count))
            return "其他" + localizedRole(rest)
        }
        switch role {
        // 声乐 / 歌舞团
        case "Vocals": return "声乐"
        case "Lead Vocals", "Lead Vocal": return "领唱"
        case "Background Vocals": return "背景人声"
        case "Harmony Vocals": return "和声"
        case "Choir": return "合唱团"
        case "Rap": return "说唱"
        case "Vocal Recording Engineer": return "声乐录制工程师"
        case "Vocal Producer": return "声乐制作人"
        case "Vocal Producer Engineer", "Vocal Production Engineer": return "声乐制作工程师"
        case "Shouts": return "呐喊"
        case "Narrator": return "旁白"
        case "Chorus": return "歌舞团"

        // 制作
        case "Producer": return "制作人"
        case "Programming": return "编程"
        case "Synthesizer Programming": return "合成器编程"
        case "Keyboards": return "键盘"
        case "Piano": return "钢琴"
        case "Rhodes Piano": return "罗兹钢琴"
        case "Drums": return "鼓"
        case "Beats": return "节拍"
        case "Synthesizer": return "合成器"
        case "Moog": return "穆格合成器"
        case "Mellotron": return "美乐特朗电子琴"
        case "Farfisa": return "组合风琴"
        case "E-Bow": return "电弓弦"
        case "Vibraphone": return "颤音琴"
        case "Mbira": return "拇指琴"

        // 乐器
        case "Guitar": return "吉他"
        case "Acoustic Guitar": return "原声吉他"
        case "Electric Guitar": return "电吉他"
        case "Synth Guitar": return "合成器吉他"
        case "Bass": return "贝斯"
        case "Bass Guitar": return "低音吉他"
        case "Synth Bass": return "合成器贝斯"
        case "Bass Synthesizer": return "低音合成器"
        case "Violin": return "小提琴"
        case "Cello": return "大提琴"
        case "Mandolin": return "曼陀林"
        case "Pedal Steel Guitar": return "踏板钢棒吉他"
        case "Saxophone": return "萨克斯管"
        case "Alto Saxophone": return "中音萨克斯管"
        case "Baritone Saxophone": return "上低音萨克斯管"
        case "Tenor Saxophone": return "次中音萨克斯管"
        case "Trumpet": return "小号"
        case "Trombone": return "长号"
        case "Tuba": return "大号"
        case "Percussion": return "打击乐"
        case "Other Percussion Instrument": return "其他打击乐器"
        case "Claps": return "拍击"
        case "Foot Stomping": return "跺脚"

        // 作曲作词
        case "Songwriter": return "词曲作者"
        case "Composer": return "作曲家"
        case "Lyricist": return "作词"
        case "String Arranger": return "弦乐编曲"

        // 工程师
        case "Engineer": return "工程师"
        case "Recording Engineer": return "录音工程师"
        case "Mixing Engineer": return "混音工程师"
        case "Mastering Engineer": return "母带工程师"
        case "Editing Engineer": return "编辑工程师"
        case "Editor": return "剪辑工程师"
        case "Strings Engineer": return "弦乐工程师"
        case "Immersive Mixing Engineer": return "沉浸式混音工程师"
        case "Immersive Mastering Engineer": return "沉浸式母带工程师"
        case "Other Engineer": return "其他工程师"

        case "Sound Effect", "Sound Effects": return "音效"
        case "Featured Artist": return "特邀艺人"
        default: return role
        }
    }
}

/// 解析 m3u8 主播放列表，抽出所有音频变体。
enum AudioVariantParser {
    static func parse(masterPlaylist: String) -> [AudioVariant] {
        var variants: [AudioVariant] = []
        var seen = Set<String>()

        let lines = masterPlaylist.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        for line in lines where line.hasPrefix("#EXT-X-MEDIA:") {
            let attrs = parseAttributes(line)
            guard attrs["TYPE"] == "AUDIO", let groupID = attrs["GROUP-ID"], !groupID.isEmpty,
                  seen.insert(groupID).inserted else { continue }

            if let variant = classify(groupID: groupID, channels: attrs["CHANNELS"] ?? "",
                                      sampleRate: Int(attrs["SAMPLE-RATE"] ?? "") ?? 0,
                                      bitDepth: Int(attrs["BIT-DEPTH"] ?? "") ?? 0) {
                variants.append(variant)
            }
        }
        // AAC-only masters can describe streams directly, with no rendition group.
        for line in lines where line.hasPrefix("#EXT-X-STREAM-INF:") {
            let attrs = parseAttributes(line)
            let codecs = attrs["CODECS"]?.split(separator: ",") ?? []
            guard attrs["AUDIO"] == nil, attrs["RESOLUTION"] == nil, codecs.count == 1,
                  let codec = codecs.first, codec.hasPrefix("mp4a.40."),
                  let bandwidth = Int(attrs["AVERAGE-BANDWIDTH"] ?? attrs["BANDWIDTH"] ?? ""), bandwidth > 0 else { continue }
            let kbps = Int((Double(bandwidth) / 1000).rounded())
            let id = "aac-stream-\(codec)-\(kbps)"
            guard seen.insert(id).inserted else { continue }
            variants.append(AudioVariant(id: id, groupID: id,
                                         codec: codec == "mp4a.40.5" || codec == "mp4a.40.29" ? "HE-AAC" : "AAC",
                                         bitrateOrSampleRate: kbps, bitDepth: nil,
                                         channels: attrs["CHANNELS"] ?? "", render: .standard, aacType: nil))
        }
        // 按类别和码率排序：Atmos → ALAC → AAC，同类从高到低。
        return variants.sorted { lhs, rhs in
            if lhs.kind != rhs.kind { return kindRank(lhs.kind) < kindRank(rhs.kind) }
            return lhs.bitrateOrSampleRate > rhs.bitrateOrSampleRate
        }
    }

    private static func kindRank(_ kind: AudioVariant.AudioVariantKind) -> Int {
        switch kind {
        case .atmos: 0
        case .alac: 1
        case .ac3: 2
        case .aac: 3
        }
    }

    private static func parseAttributes(_ line: String) -> [String: String] {
        var result: [String: String] = [:]
        // 去掉 #EXT-X-MEDIA: 前缀
        guard let comma = line.firstIndex(of: ":") else { return result }
        let content = String(line[line.index(after: comma)...])
        // 属性形如 KEY=VALUE，VALUE 可能带引号
        let pattern = #"([A-Z0-9-]+)=("[^"]*"|[^,]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return result }
        let ns = content as NSString
        for match in regex.matches(in: content, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 3 else { continue }
            let key = ns.substring(with: match.range(at: 1))
            var value = ns.substring(with: match.range(at: 2))
            if value.hasPrefix("\"") && value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast())
            }
            result[key] = value
        }
        return result
    }

    private static func classify(groupID: String, channels: String,
                                 sampleRate: Int, bitDepth: Int) -> AudioVariant? {
        let render: AudioVariant.AudioVariantRender
        if groupID.contains("downmix") {
            render = .downmix
        } else if groupID.contains("binaural") {
            render = .binaural
        } else {
            render = .standard
        }

        let aacType: String?
        if groupID.contains("atmos") {
            aacType = nil
        } else if groupID.contains("alac") {
            aacType = nil
        } else {
            // AAC 变体：给出 amdl 的 --aac-type 精确 groupID。
            aacType = groupID
        }

        if groupID.contains("atmos") {
            let bitrate = lastNumber(in: groupID) ?? 0
            return AudioVariant(id: groupID, groupID: groupID, codec: "E-AC-3",
                                bitrateOrSampleRate: bitrate, bitDepth: nil,
                                channels: channels, render: .standard, aacType: nil)
        }
        if groupID.contains("alac") {
            // ALAC groupID 形如 audio-alac-stereo-48000-24：倒数第二段是采样率，最后是位深。
            // 实测 m3u8 的 SAMPLE-RATE / BIT-DEPTH 属性通常为空，必须回退到 groupID 解析，
            // 否则位深会丢失、显示成错误的默认值。
            let rate = sampleRate > 0 ? sampleRate : (secondLastNumber(in: groupID) ?? 0)
            let depth = bitDepth > 0 ? bitDepth : (lastNumber(in: groupID) ?? 0)
            return AudioVariant(id: groupID, groupID: groupID, codec: "ALAC",
                                bitrateOrSampleRate: rate, bitDepth: depth,
                                channels: channels, render: .standard, aacType: nil)
        }
        if groupID.contains("ac3") || groupID.contains("ac-3") {
            let bitrate = lastNumber(in: groupID) ?? 0
            return AudioVariant(id: groupID, groupID: groupID, codec: "AC-3",
                                bitrateOrSampleRate: bitrate, bitDepth: nil,
                                channels: channels, render: render, aacType: nil)
        }
        // AAC（含 HE-AAC）
        let codecName = groupID.contains("HE-stereo") || groupID.contains("HE2-stereo") ? "HE-AAC" : "AAC"
        let bitrate = lastNumber(in: groupID) ?? 0
        return AudioVariant(id: groupID, groupID: groupID, codec: codecName,
                            bitrateOrSampleRate: bitrate, bitDepth: nil,
                            channels: channels, render: render, aacType: aacType)
    }

    private static func lastNumber(in groupID: String) -> Int? {
        let parts = groupID.split(separator: "-")
        for part in parts.reversed() {
            if let value = Int(part) { return value }
        }
        return nil
    }

    /// 取倒数第二个数字（ALAC 采样率场景：audio-alac-stereo-48000-24）。
    private static func secondLastNumber(in groupID: String) -> Int? {
        let parts = groupID.split(separator: "-")
        var found: [Int] = []
        for part in parts {
            if let value = Int(part) { found.append(value) }
        }
        return found.count >= 2 ? found[found.count - 2] : found.last
    }
}
