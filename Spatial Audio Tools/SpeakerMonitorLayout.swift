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

    struct Speaker {
        let name: String
        let group: Group
        /// X/Y span -100...100; Z spans floor 0...ceiling 100, independently of grid cells.
        let position: SIMD3<Double>
    }

    // The switches, displayed counts and scene all read this one selection.
    private var enabledGroups = Set(Group.allCases)

    init(groundCount: Int = 9, lfeCount: Int = 1, topCount: Int = 6) {
        self.groundCount = groundCount
        self.lfeCount = lfeCount
        self.topCount = topCount
    }

    var groundCount: Int {
        get { count(in: Group.groundGroups) }
        set {
            var groups: Set<Group> = []
            if newValue >= 2 { groups.insert(.front) }
            if newValue == 1 || newValue >= 3 { groups.insert(.center) }
            if newValue >= 5 { groups.insert(.surround) }
            if newValue >= 7 { groups.insert(.rear) }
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
        get { count(in: Group.topGroups) }
        set {
            var groups: Set<Group> = []
            if newValue >= 4 { groups.formUnion([.topFront, .topRear]) }
            if newValue == 2 || newValue == 6 { groups.insert(.topMiddle) }
            enabledGroups.subtract(Group.topGroups)
            enabledGroups.formUnion(groups)
        }
    }

    func isEnabled(_ group: Group) -> Bool { enabledGroups.contains(group) }

    mutating func setEnabled(_ enabled: Bool, for group: Group) {
        if enabled { enabledGroups.insert(group) }
        else { enabledGroups.remove(group) }
    }

    private func count(in groups: [Group]) -> Int {
        groups.filter { isEnabled($0) }.reduce(0) { $0 + $1.speakerCount }
    }

    var visibleSpeakers: [Speaker] {
        configuredSpeakers
    }

    var configuredSpeakers: [Speaker] {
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
            result += pair("Lw", "Rw", group: .wide, x: -100, y: 68, z: 0)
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
