import Foundation

/// Preview-only speaker configuration. Playback and export keep their own layouts.
struct SpeakerMonitorLayout: Equatable {
    enum Group: String, CaseIterable {
        case front = "前方"
        case center = "中心"
        case surround = "环绕"
        case rear = "后环绕"
        case wide = "宽扬声器"
        case lfe = "低频增强"
        case top = "顶部扬声器"

        static let groundGroups: [Group] = [.front, .center, .surround, .rear, .wide]
    }

    struct Speaker {
        let name: String
        let group: Group
        let position: SpeakerRoomGeometry.Point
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
            result += pair("L", "R", group: .front, y: 2.0, height: 0.55)
        }
        if groundCount == 1 || groundCount >= 3 {
            result.append(Speaker(name: "C", group: .center, position: .init(x: 0, y: 1.8, z: 0.55)))
        }
        if groundCount >= 5 {
            result += pair("Ls", "Rs", group: .surround, y: 0, height: 0.55)
        }
        if groundCount >= 7 {
            result += pair("Lrs", "Rrs", group: .rear, y: -2.0, height: 0.55)
        }
        if groundCount >= 9 {
            result += pair("Lw", "Rw", group: .wide, y: 1.36, height: 0.55)
        }
        if lfeCount == 1 {
            result.append(Speaker(name: "LFE", group: .lfe, position: .init(x: -0.55, y: 1.65, z: 0.16)))
        }
        if topCount >= 4 {
            result += pair("Ltf", "Rtf", group: .top, y: 2.0, height: 2.3)
            result += pair("Ltr", "Rtr", group: .top, y: -2.0, height: 2.3)
        }
        if topCount == 2 || topCount == 6 {
            result += pair("Ltm", "Rtm", group: .top, y: 0, height: 2.3)
        }
        return result
    }

    /// Input coordinates use the requested -100...+100 range and are normalized for SceneKit.
    private func pair(_ left: String, _ right: String, group: Group,
                      y: Double, height: Double) -> [Speaker] {
        let normalizedY = y / 100 * 2
        return [Speaker(name: left, group: group, position: .init(x: -2, y: normalizedY, z: height)),
                Speaker(name: right, group: group, position: .init(x: 2, y: normalizedY, z: height))]
    }
}
