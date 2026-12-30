import Foundation

extension SpeakerMonitorLayout {
    struct SpeakerDescription: Identifiable {
        let number: Int
        let abbreviation: String
        let englishName: String
        let chineseName: String
        let isTop: Bool

        var id: String { abbreviation }
    }

    var speakerDescriptions: [SpeakerDescription] {
        var names = Set(configuredSpeakers.map(\.name))
        if lfeCount == 1 { names.insert("LFE") }
        return Self.speakerCatalog.filter { names.contains($0.abbreviation) }
            .enumerated().map { index, speaker in
            return SpeakerDescription(number: index + 1, abbreviation: speaker.abbreviation,
                                      englishName: speaker.englishName, chineseName: speaker.chineseName,
                                      isTop: speaker.isTop)
        }
    }

    func speakerSummary(locale: Locale) -> String {
        let title = Self.presets.first(where: { matches($0) })?.title
            ?? (topCount == 0 ? "\(groundCount).\(lfeCount) 声道" : "\(groundCount).\(lfeCount).\(topCount) 声道")
        let speakers = speakerDescriptions
        let names = speakers.map(\.abbreviation).joined(separator: ", ")
        let format = WorkspaceLanguage.text("%@：由 %@ %lld 个扬声器组成。", locale: locale)
        return String(format: format, locale: locale, WorkspaceLanguage.text(title, locale: locale), names, speakers.count)
    }

    private struct CatalogSpeaker {
        let abbreviation: String
        let englishName: String
        let chineseName: String
        let isTop: Bool
    }

    private static let speakerCatalog: [CatalogSpeaker] = [
        .init(abbreviation: "L", englishName: "Left", chineseName: "左前置", isTop: false),
        .init(abbreviation: "R", englishName: "Right", chineseName: "右前置", isTop: false),
        .init(abbreviation: "C", englishName: "Center", chineseName: "中置", isTop: false),
        .init(abbreviation: "LFE", englishName: "Low Frequency Effects", chineseName: "低频效果", isTop: false),
        .init(abbreviation: "Ls", englishName: "Left Surround", chineseName: "左环绕", isTop: false),
        .init(abbreviation: "Rs", englishName: "Right Surround", chineseName: "右环绕", isTop: false),
        .init(abbreviation: "Lrs", englishName: "Left Rear Surround", chineseName: "左后环绕", isTop: false),
        .init(abbreviation: "Rrs", englishName: "Right Rear Surround", chineseName: "右后环绕", isTop: false),
        .init(abbreviation: "Lw", englishName: "Left Wide", chineseName: "左宽扬声器", isTop: false),
        .init(abbreviation: "Rw", englishName: "Right Wide", chineseName: "右宽扬声器", isTop: false),
        .init(abbreviation: "Ltf", englishName: "Left Top Front", chineseName: "左顶部前置", isTop: true),
        .init(abbreviation: "Rtf", englishName: "Right Top Front", chineseName: "右顶部前置", isTop: true),
        .init(abbreviation: "Ltm", englishName: "Left Top Middle", chineseName: "左顶部中央", isTop: true),
        .init(abbreviation: "Rtm", englishName: "Right Top Middle", chineseName: "右顶部中央", isTop: true),
        .init(abbreviation: "Ltr", englishName: "Left Top Rear", chineseName: "左顶部后置", isTop: true),
        .init(abbreviation: "Rtr", englishName: "Right Top Rear", chineseName: "右顶部后置", isTop: true)
    ]
}
