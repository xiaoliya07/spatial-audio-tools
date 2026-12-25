import Foundation

extension SpeakerMonitorLayout {
    /// Standard channels use the same boundary coordinates as the 9.1.6
    /// Object bed. Additional guide channels retain their reference placement.
    static func guideRenderer(_ preset: SpeakerRoomLayout.Preset) -> Self {
        let preset = SpeakerRoomLayout.rendererPreset(for: preset)
        let canonical = Dictionary(uniqueKeysWithValues: Self().configuredSpeakers.map { ($0.name, $0) })
        let speakers = preset.speakers.filter { $0.group != .lfe }.map { speaker in
            if (preset.ground == 4 || preset.ground == 5),
               speaker.group == .surround,
               let rear = canonical[speaker.name == "Ls" ? "Lrs" : "Rrs"] {
                return Speaker(name: speaker.name, group: .surround, position: rear.position)
            }
            if let reference = canonical[speaker.name] { return reference }
            let group: Group = switch speaker.group {
            case .front: .front
            case .center: .center
            case .surround: .surround
            case .rear, .sideRear: .rear
            case .wide: .wide
            case .topFront, .frontHeight: .topFront
            case .topMiddle: .topMiddle
            case .topRear, .rearHeight: .topRear
            case .lfe: .lfe
            }
            return Speaker(name: speaker.name, group: group,
                           position: SIMD3(speaker.position.x * 100, speaker.position.y * 100,
                                           speaker.group.isOverhead ? 100 : 0))
        }
        return Self(referenceSpeakers: speakers, lfeCount: 0)
    }
}
