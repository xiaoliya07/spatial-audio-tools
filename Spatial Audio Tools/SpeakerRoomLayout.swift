import Foundation

/// Reference layouts used by the speaker-room page. Playback keeps its own
/// decoder layout and is deliberately not changed by this preview selection.
struct SpeakerRoomLayout {
    enum Group: String {
        case front, center, surround, rear, wide, sideRear
        case topFront, topMiddle, topRear, frontHeight, rearHeight
        case lfe

        var isOverhead: Bool {
            switch self {
            case .topFront, .topMiddle, .topRear, .frontHeight, .rearHeight: true
            default: false
            }
        }
    }

    enum Mounting: String { case standard, upfiring, inWall, inWallUpfiring
        var isUpfiring: Bool { self == .upfiring || self == .inWallUpfiring }
    }

    struct Speaker: Identifiable, Equatable {
        let name: String
        let englishName: String
        let chineseName: String
        let group: Group
        /// Normalized room coordinates: left/right, front/back, floor/ceiling.
        let position: SIMD3<Double>
        var mounting: Mounting = .standard
        var id: String { name }
        var placementDescription: String {
            if mounting == .inWallUpfiring { return "入墙 Atmos 扬声器的向上发声单元，经平整天花板反射至听音位。" }
            if mounting == .upfiring { return "向上发声模块，置于对应地面扬声器上方，经平整天花板反射至听音位。" }
            if mounting == .inWall { return "嵌入对应墙面，朝向主听音位；地面声道保持坐姿耳高。" }
            switch group {
            case .front: return "听音位前方左右 22°–30°，坐姿耳高，朝向听音位。"
            case .center: return "屏幕正中下方或透声幕后，朝向听音位。"
            case .surround: return "听音位左右两侧；5 声道约 110°–120°，7 声道及以上约 90°–110°。"
            case .rear: return "听音位后方左右约 135°–150°，坐姿耳高。"
            case .wide: return "前置与侧环绕之间，左右约 50°–70°。"
            case .sideRear: return "侧环绕与后环绕之间的附加环绕声道。"
            case .topFront: return "天花板前方左右成对安装，朝向听音位，建议仰角约 45°。"
            case .topMiddle: return "听音位上方左右成对安装，建议仰角约 80°–100°。"
            case .topRear: return "天花板后方左右成对安装，与顶部前置前后对称。"
            case .frontHeight: return "前墙高处左右安装，朝向主听音位。"
            case .rearHeight: return "后墙高处左右安装，朝向主听音位。"
            case .lfe: return "低频效果声道；图示位置仅供参考，应按房间驻波与测量结果调整。"
            }
        }
    }

    struct Preset: Identifiable, Equatable {
        let ground: Int
        let lfe: Int
        let top: Int
        let groundSpeakers: [Speaker]
        let overheadSpeakers: [Speaker]

        var variant: String = ""
        var placementTitle: String = "标准摆放"
        var sourcePath: String? = nil
        var configuration: String { top == 0 ? "\(ground).\(lfe)" : "\(ground).\(lfe).\(top)" }
        var id: String { configuration + (variant.isEmpty ? "" : "-" + variant) }
        var title: String { "\(configuration) · \(placementTitle)" }
        var sourceURL: URL { URL(string: "https://www.dolby.com" + (sourcePath ?? "/about/support/guide/speaker-setup-guides/"))! }
        var speakers: [Speaker] {
            groundSpeakers + (lfe == 1 ? [Self.lfeSpeaker] : []) + overheadSpeakers
        }
        var earLevelSpeakers: [Speaker] {
            let order = ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Lw", "Rw", "Ls1", "Rs1"]
            let channels = Dictionary(uniqueKeysWithValues: speakers.filter { !$0.group.isOverhead }.map { ($0.name, $0) })
            return order.compactMap { channels[$0] }
        }
        var airLevelSpeakers: [Speaker] { speakers.filter { $0.group.isOverhead } }
        var summary: String {
            "\(title)：\(ground) 个地面声道、\(lfe) 个低频声道和 \(top) 个高度声道。"
        }

        private static let lfeSpeaker = Speaker(name: "LFE", englishName: "Low Frequency Effects",
            chineseName: "低频效果", group: .lfe,
            position: SIMD3(-1.55 / SpeakerRoomLayout.horizontalScale,
                            (SpeakerRoomLayout.listeningPositionZ + 5.2) / SpeakerRoomLayout.depthScale, 0.08))
    }

    /// Inventory from the Dolby guide's dynamically loaded configuration cards.
    static let dolbyGuidePresets: [Preset] = [
        guide(2, 1, 0, "standard", "虚拟环绕 / 标准地面", "/about/support/guide/speaker-setup-guides/2.1-virtual-speakers-setup-guide"),
        guide(2, 1, 2, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/2.1.2-overhead-speakers-setup-guide"),
        guide(3, 1, 0, "standard", "虚拟环绕 / 标准地面", "/about/support/guide/speaker-setup-guides/3.1-virtual-speakers-setup-guide"),
        guide(3, 1, 2, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/3.1.2-overhead-speakers-setup-guide"),
        guide(4, 1, 0, "standard", "虚拟环绕 / 标准地面", "/about/support/guide/speaker-setup-guides/4.1-virtual-speakers-setup-guide"),
        guide(4, 1, 2, "enabled", "向上反射式", "/about/support/guide/speaker-setup-guides/4.1.2-dolby-atmos-enabled-speakers-setup-guide"),
        guide(4, 1, 2, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/4.1.2-overhead-speakers-setup-guide"),
        guide(4, 1, 4, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/4.1.4-overhead-speakers-setup-guide"),
        guide(5, 1, 0, "standard", "虚拟环绕 / 标准地面", "/about/support/guide/speaker-setup-guides/5.1-virtual-speakers-setup-guide"),
        guide(5, 1, 2, "enabled", "向上反射式", "/about/support/guide/speaker-setup-guides/5.1.2-dolby-atmos-enabled-speaker-setup-guide"),
        guide(5, 1, 2, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/5.1.2-overhead-speaker-setup-guide"),
        guide(5, 1, 4, "enabled", "向上反射式", "/about/support/guide/speaker-setup-guides/5.1.4-dolby-atmos-enabled-speaker-setup-guide"),
        guide(5, 1, 4, "atmos-overhead", "混合式：前反射 / 后吸顶", "/about/support/guide/speaker-setup-guides/5.1.4-hybrid-atmos-overhead-speaker-setup-guide"),
        guide(5, 1, 4, "overhead-atmos", "混合式：前吸顶 / 后反射", "/about/support/guide/speaker-setup-guides/5.1.4-hybrid-overhead-atmos-speaker-setup-guide"),
        guide(5, 1, 4, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/5.1.4-overhead-speaker-setup-guide"),
        guide(7, 1, 0, "standard", "虚拟环绕 / 标准地面", "/about/support/guide/speaker-setup-guides/7.1-virtual-speakers-setup-guide"),
        guide(7, 1, 2, "enabled", "向上反射式", "/about/support/guide/speaker-setup-guides/7.1.2-dolby-atmos-enabled-speaker-setup-guide"),
        guide(7, 1, 2, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/7.1.2-overhead-speaker-setup-guide"),
        guide(7, 1, 4, "enabled", "向上反射式", "/about/support/guide/speaker-setup-guides/7.1.4-dolby-atmos-enabled-speaker-setup-guide"),
        guide(7, 1, 4, "atmos-overhead", "混合式：前反射 / 后吸顶", "/about/support/guide/speaker-setup-guides/7.1.4-hybrid-atmos-overhead-speaker-setup-guide"),
        guide(7, 1, 4, "overhead-atmos", "混合式：前吸顶 / 后反射", "/about/support/guide/speaker-setup-guides/7.1.4-hybrid-overhead-atmos-speaker-setup-guide"),
        guide(7, 1, 4, "in-wall", "入墙式 Atmos", "/about/support/guide/speaker-setup-guides/7.1.4-in-wall-speaker-setup-guide"),
        guide(7, 1, 4, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/7.1.4-overhead-speaker-setup-guide"),
        guide(7, 1, 6, "enabled", "向上反射式", "/about/support/guide/speaker-setup-guides/7.1.6-dolby-atmos-enabled-speaker-setup-guide"),
        guide(7, 1, 6, "atmos-overhead", "混合式：前后反射 / 中吸顶", "/about/support/guide/speaker-setup-guides/7.1.6-hybrid-dolby-atmos-enabled-speakers-overhead-setup-guide"),
        guide(7, 1, 6, "mounted", "前后壁挂 / 中吸顶", "/about/support/guide/speaker-setup-guides/7.1.6-mounted-overhead-speakers-setup-guide"),
        guide(7, 1, 6, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/7.1.6-overhead-speaker-setup-guide"),
        guide(9, 1, 0, "standard", "虚拟环绕 / 标准地面", "/about/support/guide/speaker-setup-guides/9.1-virtual-speakers-setup-guide"),
        guide(9, 1, 2, "enabled", "向上反射式", "/about/support/guide/speaker-setup-guides/9.1.2-dolby-atmos-enabled-speaker-setup-guide"),
        guide(9, 1, 2, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/9.1.2-overhead-speaker-setup-guide"),
        guide(9, 1, 4, "enabled", "向上反射式", "/about/support/guide/speaker-setup-guides/9.1.4-dolby-atmos-enabled-speaker-setup-guide"),
        guide(9, 1, 4, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/9.1.4-overhead-speaker-setup-guide"),
        guide(9, 1, 6, "atmos-overhead", "混合式：前后反射 / 中吸顶", "/about/support/guide/speaker-setup-guides/9.1.6-hybrid-dolby-atmos-enabled-speakers-overhead-setup-guide"),
        guide(9, 1, 6, "mounted", "前后壁挂 / 中吸顶", "/about/support/guide/speaker-setup-guides/9.1.6-mounted-overhead-speakers-setup-guide"),
        guide(9, 1, 6, "standard", "吸顶式", "/about/support/guide/speaker-setup-guides/9.1.6-overhead-speaker-setup-guide"),
        guide(11, 1, 8, "standard", "壁挂高度 / 吸顶", "/about/support/guide/speaker-setup-guides/11.1.8-mounted-overhead-speakers-setup-guide"),
    ]
    static var atmosPresets: [Preset] { dolbyGuidePresets.filter { $0.top > 0 } }
    static let allPresets: [Preset] = [make(1, 0, 0), make(2, 0, 0)]
        + dolbyGuidePresets.filter { $0.ground < 11 }
        + [make(11, 1, 0)] + dolbyGuidePresets.filter { $0.ground == 11 }

    /// Renderer layouts describe channels, independent of physical mounting.
    static let rendererPresets: [Preset] = {
        var configurations: Set<String> = []
        return allPresets.compactMap { preset in
            guard configurations.insert(preset.configuration).inserted else { return nil }
            return rendererPreset(for: preset)
        }
    }()

    static func rendererPreset(for preset: Preset) -> Preset {
        make(preset.ground, preset.lfe, preset.top)
    }

    private static func guide(_ ground: Int, _ lfe: Int, _ top: Int,
                              _ mode: String, _ title: String, _ path: String) -> Preset {
        let base = make(ground, lfe, top)
        var heights = base.overheadSpeakers
        if mode == "mounted", top == 6 {
            heights = topPair(.frontHeight) + topPair(.topMiddle) + topPair(.rearHeight)
        }
        heights = heights.map { original in
            var speaker = original
            let front = original.group == .topFront || (top == 2 && original.group == .topMiddle)
            let reflected = mode == "enabled" || mode == "in-wall"
                || (mode == "atmos-overhead" && (top == 6 ? original.group != .topMiddle : front))
                || (mode == "overhead-atmos" && !front)
            if reflected {
                let hostGroup: Group = front ? .front : (original.group == .topMiddle ? .surround : (ground >= 7 ? .rear : .surround))
                let host = base.groundSpeakers.first { $0.group == hostGroup && ($0.position.x < 0) == (original.position.x < 0) }!
                speaker = Speaker(name: original.name + "d", englishName: original.englishName + " (Dolby Enabled)",
                                  chineseName: original.chineseName + "反射模块", group: original.group,
                                  position: SIMD3(host.position.x, host.position.y, 0.22), mounting: mode == "in-wall" ? .inWallUpfiring : .upfiring)
            }
            return speaker
        }
        var floor = base.groundSpeakers
        if mode == "in-wall" { floor = floor.map { var s = $0; s.mounting = .inWall; return s } }
        return Preset(ground: ground, lfe: lfe, top: top, groundSpeakers: floor,
                      overheadSpeakers: heights, variant: mode == "standard" ? "" : mode,
                      placementTitle: title, sourcePath: path)
    }

    /// SceneKit reference scale. Dolby guides angles, not a universal room size.
    static let horizontalScale = 5.35
    static let depthScale = 8.0
    static let listeningPositionZ = 2.65

    static func preset(id: String) -> Preset {
        allPresets.first(where: { $0.id == id }) ?? make(5, 1, 2)
    }

    private static func make(_ ground: Int, _ lfe: Int, _ top: Int) -> Preset {
        let leftRight = pair("L", "R", "Left", "Right", "左前置", "右前置", .front, azimuth: 30)
        let center = [speaker("C", "Center", "中置", .center, 0, 0.84)]
        let surrounds = pair("Ls", "Rs", "Left Surround", "Right Surround", "左环绕", "右环绕", .surround, azimuth: ground == 4 || ground >= 7 ? 90 : 110)
        let rear = pair("Lrs", "Rrs", "Left Rear Surround", "Right Rear Surround", "左后环绕", "右后环绕", .rear, azimuth: 150)
        let wide = pair("Lw", "Rw", "Left Wide", "Right Wide", "左宽扬声器", "右宽扬声器", .wide, azimuth: 50)
        let sideRear = pair("Ls1", "Rs1", "Left Surround 1", "Right Surround 1", "左环绕 1", "右环绕 1", .sideRear, azimuth: 125)

        var floorSpeakers: [Speaker] = []
        switch ground {
        case 1: floorSpeakers = center
        case 2: floorSpeakers = leftRight
        case 3: floorSpeakers = leftRight + center
        case 4: floorSpeakers = leftRight + surrounds
        case 5: floorSpeakers = leftRight + center + surrounds
        case 7: floorSpeakers = leftRight + center + surrounds + rear
        case 9: floorSpeakers = leftRight + center + surrounds + rear + wide
        case 11: floorSpeakers = leftRight + center + surrounds + rear + wide + sideRear
        default: floorSpeakers = leftRight + center + surrounds
        }

        let topSpeakers: [Speaker]
        switch top {
        case 2: topSpeakers = topPair(.topMiddle)
        case 4: topSpeakers = topPair(.topFront) + topPair(.topRear)
        case 6: topSpeakers = topPair(.topFront) + topPair(.topMiddle) + topPair(.topRear)
        case 8: topSpeakers = topPair(.frontHeight) + topPair(.topFront)
            + topPair(.topRear) + topPair(.rearHeight)
        default: topSpeakers = []
        }

        return Preset(ground: ground, lfe: lfe, top: top,
                      groundSpeakers: floorSpeakers, overheadSpeakers: topSpeakers)
    }

    private static func topPair(_ group: Group) -> [Speaker] {
        let left: (String, String, String, Double, Double)
        let right: (String, String, String, Double, Double)
        switch group {
        case .frontHeight:
            left = ("Lfh", "Left Front Height", "左前高度", -0.45, 0.78)
            right = ("Rfh", "Right Front Height", "右前高度", 0.45, 0.78)
        case .topFront:
            left = ("Ltf", "Left Top Front", "左顶部前置", -0.90, 0.45)
            right = ("Rtf", "Right Top Front", "右顶部前置", 0.90, 0.45)
        case .topMiddle:
            left = ("Ltm", "Left Top Middle", "左顶部中央", -0.54, 0)
            right = ("Rtm", "Right Top Middle", "右顶部中央", 0.54, 0)
        case .topRear:
            left = ("Ltr", "Left Top Rear", "左顶部后置", -0.90, -0.40)
            right = ("Rtr", "Right Top Rear", "右顶部后置", 0.90, -0.40)
        case .rearHeight:
            left = ("Lrh", "Left Rear Height", "左后高度", -0.45, -0.52)
            right = ("Rrh", "Right Rear Height", "右后高度", 0.45, -0.52)
        default: return []
        }
        return [
            speaker(left.0, left.1, left.2, group, left.3, left.4, 1),
            speaker(right.0, right.1, right.2, group, right.3, right.4, 1)
        ]
    }

    private static func speaker(_ name: String, _ english: String, _ chinese: String,
                                _ group: Group, _ x: Double, _ depth: Double, _ height: Double = 0.12) -> Speaker {
        Speaker(name: name, englishName: english, chineseName: chinese, group: group,
                position: SIMD3(x, depth, height))
    }

    private static func pair(_ leftName: String, _ rightName: String,
                             _ leftEnglish: String, _ rightEnglish: String,
                             _ leftChinese: String, _ rightChinese: String,
                             _ group: Group, azimuth: Double) -> [Speaker] {
        let distance: Double = switch group {
        case .front: 7.5
        case .wide: 5.8
        case .rear: 4.8
        case .surround, .sideRear: 4.8
        case .center: 7.3
        case .topFront, .topMiddle, .topRear, .frontHeight, .rearHeight, .lfe: 4.8
        }
        func position(_ degrees: Double) -> (Double, Double) {
            let radians = degrees * .pi / 180
            return (sin(radians) * distance / horizontalScale,
                    cos(radians) * distance / depthScale)
        }
        let (leftX, leftDepth) = position(-azimuth)
        let (rightX, rightDepth) = position(azimuth)
        return [
            speaker(leftName, leftEnglish, leftChinese, group, leftX, leftDepth),
            speaker(rightName, rightEnglish, rightChinese, group, rightX, rightDepth)
        ]
    }
}
