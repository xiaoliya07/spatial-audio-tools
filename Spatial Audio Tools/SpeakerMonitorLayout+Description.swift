import Foundation

extension SpeakerMonitorLayout {
    struct SpeakerDescription: Identifiable {
        let abbreviation: String
        let englishName: String
        let chineseName: String

        var id: String { abbreviation }
    }

    var speakerDescriptions: [SpeakerDescription] {
        var names = Set(configuredSpeakers.map(\.name))
        if lfeCount == 1 { names.insert("LFE") }
        return Self.speakerCatalog.filter { names.contains($0.abbreviation) }
    }

    var speakerSummary: String {
        let title = Self.presets.first(where: { matches($0) })?.title
            ?? (topCount == 0 ? "\(groundCount).\(lfeCount)" : "\(groundCount).\(lfeCount).\(topCount)")
        let speakers = speakerDescriptions
        let names = speakers.map(\.abbreviation).joined(separator: ", ")
        return "\(title) 声道：由 \(names) \(speakers.count) 个扬声器组成。"
    }

    private static let speakerCatalog: [SpeakerDescription] = [
        .init(abbreviation: "L", englishName: "Left", chineseName: "左前置"),
        .init(abbreviation: "R", englishName: "Right", chineseName: "右前置"),
        .init(abbreviation: "C", englishName: "Center", chineseName: "中置"),
        .init(abbreviation: "LFE", englishName: "Low Frequency Effects", chineseName: "低频效果"),
        .init(abbreviation: "Ls", englishName: "Left Surround", chineseName: "左环绕"),
        .init(abbreviation: "Rs", englishName: "Right Surround", chineseName: "右环绕"),
        .init(abbreviation: "Lrs", englishName: "Left Rear Surround", chineseName: "左后环绕"),
        .init(abbreviation: "Rrs", englishName: "Right Rear Surround", chineseName: "右后环绕"),
        .init(abbreviation: "Lw", englishName: "Left Wide", chineseName: "左宽扬声器"),
        .init(abbreviation: "Rw", englishName: "Right Wide", chineseName: "右宽扬声器"),
        .init(abbreviation: "Ltf", englishName: "Left Top Front", chineseName: "左顶部前置"),
        .init(abbreviation: "Rtf", englishName: "Right Top Front", chineseName: "右顶部前置"),
        .init(abbreviation: "Ltm", englishName: "Left Top Middle", chineseName: "左顶部中央"),
        .init(abbreviation: "Rtm", englishName: "Right Top Middle", chineseName: "右顶部中央"),
        .init(abbreviation: "Ltr", englishName: "Left Top Rear", chineseName: "左顶部后置"),
        .init(abbreviation: "Rtr", englishName: "Right Top Rear", chineseName: "右顶部后置")
    ]
}
