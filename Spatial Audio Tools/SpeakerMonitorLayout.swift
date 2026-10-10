import Foundation

/// Preview-only speaker configuration. Playback and export keep their own layouts.
struct SpeakerMonitorLayout: Equatable {
    enum Group: String, CaseIterable {
        case front = "前方"
        case center = "中心"
        case surround = "环绕"
        case rear = "后环绕"
        case wide = "宽扬声器"
        case top = "顶部扬声器"

        static let groundGroups: [Group] = [.front, .center, .surround, .rear, .wide]
    }

    struct Speaker {
        let name: String
        let group: Group
        /// X/Y span -100...100; Z spans floor 0...ceiling 100, independently of grid cells.
        let position: SIMD3<Double>
    }

    var groundCount = 9
    var lfeCount = 1
    var topCount = 6
    var hiddenGroups: Set<Group> = []

    var visibleSpeakers: [Speaker] {
        configuredSpeakers.filter { !hiddenGroups.contains($0.group) }
    }

    var configuredSpeakers: [Speaker] {
        var result: [Speaker] = []
        if groundCount >= 2 {
            result += pair("L", "R", group: .front, x: -100, y: 100, z: 0)
        }
        if groundCount == 1 || groundCount >= 3 {
            result.append(Speaker(name: "C", group: .center, position: .init(0, 100, 0)))
        }
        if groundCount >= 5 {
            result += pair("Ls", "Rs", group: .surround, x: -100, y: 0, z: 0)
        }
        if groundCount >= 7 {
            result += pair("Lrs", "Rrs", group: .rear, x: -100, y: -100, z: 0)
        }
        if groundCount >= 9 {
            result += pair("Lw", "Rw", group: .wide, x: -100, y: 68, z: 0)
        }
        if topCount >= 4 {
            result += pair("Ltf", "Rtf", group: .top, x: -100, y: 100, z: 100)
            result += pair("Ltr", "Rtr", group: .top, x: -100, y: -100, z: 100)
        }
        if topCount == 2 || topCount == 6 {
            result.append(Speaker(name: "Ltm", group: .top, position: .init(100, 0, 100)))
            result.append(Speaker(name: "Rtm", group: .top, position: .init(-100, 0, 100)))
        }
        return result
    }

    private func pair(_ left: String, _ right: String, group: Group,
                      x: Double, y: Double, z: Double) -> [Speaker] {
        return [Speaker(name: left, group: group, position: .init(x, y, z)),
                Speaker(name: right, group: group, position: .init(-x, y, z))]
    }
}
