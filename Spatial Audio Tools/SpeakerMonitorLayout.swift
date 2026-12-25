import Foundation

/// Preview-only speaker configuration. Playback and export keep their own layouts.
struct SpeakerMonitorLayout: Equatable {
    enum Group: String, CaseIterable {
        case front = "前置"
        case center = "中心"
        case surround = "环绕"
        case rear = "后环绕"
        case wide = "宽扬声器"
        case lfe = "低频增强"
        case topFront = "顶部前置"
        case topMiddle = "顶部中央"
        case topRear = "顶部后置"

        static let groundGroups: [Group] = [.front, .center, .surround, .rear, .wide]
        static let topGroups: [Group] = [.topFront, .topMiddle, .topRear]

        var speakerCount: Int {
            self == .center || self == .lfe ? 1 : 2
        }
    }

    struct Speaker: Equatable {
        let name: String
        let group: Group
        /// X/Y span -100...100; Z spans floor 0...ceiling 100, independently of grid cells.
        let position: SIMD3<Double>
    }

    struct Preset: Identifiable {
        let ground: Int
        let lfe: Int
        let top: Int

        var id: String { "\(ground).\(lfe).\(top)" }
        var title: String {
            if ground == 1 { return "单声道 (1.0)" }
            if ground == 2 { return "立体声 (2.0)" }
            return top == 0 ? "\(ground).\(lfe) 声道" : "\(id) 声道"
        }
    }

    static let groundOptions = [1, 2, 3, 5, 7, 9]
    static let presets = [
        Preset(ground: 1, lfe: 0, top: 0), Preset(ground: 2, lfe: 0, top: 0),
        Preset(ground: 5, lfe: 1, top: 0), Preset(ground: 5, lfe: 1, top: 2), Preset(ground: 5, lfe: 1, top: 4),
        Preset(ground: 7, lfe: 1, top: 0), Preset(ground: 7, lfe: 1, top: 2), Preset(ground: 7, lfe: 1, top: 4), Preset(ground: 7, lfe: 1, top: 6),
        Preset(ground: 9, lfe: 1, top: 0), Preset(ground: 9, lfe: 1, top: 2), Preset(ground: 9, lfe: 1, top: 4), Preset(ground: 9, lfe: 1, top: 6)
    ]

    // The switches, displayed counts and scene all read this one selection.
    private var referenceSpeakers: [Speaker]?
    private var enabledGroups = Set(Group.allCases)

    init(groundCount: Int = 9, lfeCount: Int = 1, topCount: Int = 6) {
        self.groundCount = groundCount
        self.lfeCount = lfeCount
        self.topCount = topCount
    }

    init(referenceSpeakers: [Speaker], lfeCount: Int) {
        self.init(groundCount: 9, lfeCount: lfeCount, topCount: 6)
        self.referenceSpeakers = referenceSpeakers
    }

    var usesReferencePlacement: Bool { referenceSpeakers != nil }

    var groundCount: Int {
        get { referenceSpeakers?.filter { Group.groundGroups.contains($0.group) }.count ?? count(in: Group.groundGroups) }
        set {
            guard Self.groundOptions.contains(newValue) else { return }
            var groups: Set<Group> = []
            if newValue >= 2 { groups.insert(.front) }
            if newValue == 1 || newValue >= 3 { groups.insert(.center) }
            // 5.x uses the rear pair; 7.x adds the side-surround pair.
            if newValue >= 5 { groups.insert(.rear) }
            if newValue >= 7 { groups.insert(.surround) }
            if newValue >= 9 { groups.insert(.wide) }
            enabledGroups.subtract(Group.groundGroups)
            enabledGroups.formUnion(groups)
        }
    }

    var lfeCount: Int {
        get { isEnabled(.lfe) ? 1 : 0 }
        set { setEnabled(newValue == 1, for: .lfe) }
    }

    var topCount: Int {
        get { referenceSpeakers?.filter { Group.topGroups.contains($0.group) }.count ?? count(in: Group.topGroups) }
        set {
            guard [0, 2, 4, 6].contains(newValue) else { return }
            var groups: Set<Group> = []
            if newValue >= 4 { groups.formUnion([.topFront, .topRear]) }
            if newValue == 2 || newValue == 6 { groups.insert(.topMiddle) }
            enabledGroups.subtract(Group.topGroups)
            enabledGroups.formUnion(groups)
        }
    }

    func isEnabled(_ group: Group) -> Bool { enabledGroups.contains(group) }

    func canToggle(_ group: Group) -> Bool { group != .center }

    mutating func setEnabled(_ enabled: Bool, for group: Group) {
        guard enabled != isEnabled(group), canToggle(group) else { return }
        if enabled { enabledGroups.insert(group) }
        else { enabledGroups.remove(group) }
        if Group.groundGroups.contains(group) {
            // Ground switches edit pairs. Retaining C keeps custom counts odd;
            // turning off the last pair leaves the one-channel Center layout.
            enabledGroups.insert(.center)
        }
    }

    mutating func select(_ preset: Preset) {
        self = Self(groundCount: preset.ground, lfeCount: preset.lfe, topCount: preset.top)
    }

    func matches(_ preset: Preset) -> Bool {
        self == Self(groundCount: preset.ground, lfeCount: preset.lfe, topCount: preset.top)
    }

    private func count(in groups: [Group]) -> Int {
        groups.filter { isEnabled($0) }.reduce(0) { $0 + $1.speakerCount }
    }

    var visibleSpeakers: [Speaker] {
        configuredSpeakers
    }

    var configuredSpeakers: [Speaker] {
        if let referenceSpeakers { return referenceSpeakers }
        var result: [Speaker] = []
        if isEnabled(.front) {
            result += pair("L", "R", group: .front, x: -100, y: 100, z: 0)
        }
        if isEnabled(.center) {
            result.append(Speaker(name: "C", group: .center, position: .init(0, 100, 0)))
        }
        if isEnabled(.surround) {
            result += pair("Ls", "Rs", group: .surround, x: -100, y: 0, z: 0)
        }
        if isEnabled(.rear) {
            result += pair("Lrs", "Rrs", group: .rear, x: -100, y: -100, z: 0)
        }
        if isEnabled(.wide) {
            result += pair("Lw", "Rw", group: .wide, x: -100, y: 610.0 / 9.0, z: 0)
        }
        if isEnabled(.topFront) {
            result += pair("Ltf", "Rtf", group: .topFront, x: -100, y: 100, z: 100)
        }
        if isEnabled(.topRear) {
            result += pair("Ltr", "Rtr", group: .topRear, x: -100, y: -100, z: 100)
        }
        if isEnabled(.topMiddle) {
            result.append(Speaker(name: "Ltm", group: .topMiddle, position: .init(100, 0, 100)))
            result.append(Speaker(name: "Rtm", group: .topMiddle, position: .init(-100, 0, 100)))
        }
        return result
    }

    private func pair(_ left: String, _ right: String, group: Group,
                      x: Double, y: Double, z: Double) -> [Speaker] {
        return [Speaker(name: left, group: group, position: .init(x, y, z)),
                Speaker(name: right, group: group, position: .init(-x, y, z))]
    }
}
