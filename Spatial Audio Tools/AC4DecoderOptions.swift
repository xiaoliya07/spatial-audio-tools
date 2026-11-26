import Foundation

enum AC4PresentationRoute: Equatable, Sendable {
    case immersiveStereo
    case dialoguePresentation
    case channelBased
    case ajocL3
    case ajocL4
    case unknown

    init(minimalCompatibilityLevel: Int?) {
        switch minimalCompatibilityLevel {
        case 0: self = .immersiveStereo
        case 1, 2: self = .channelBased
        case 3: self = .ajocL3
        case 4: self = .ajocL4
        default: self = .unknown
        }
    }

    var supportsAJOCAudio: Bool { self == .ajocL3 || self == .ajocL4 }
    static func channelOutput(for level: Int?) -> (config: String, channels: Int, sourceLayout: String)? {
        switch level {
        case 1: ("5.1", 6, "5.1(side)")
        // DRP permits multichannel file rendering up to 7.1, while its CLI
        // rejects height layouts with --audio-out-file. Render mdcompat 2 to
        // the supported 5.1 downmix until the decoder exposes multichannel PCM.
        case 2: ("5.1", 6, "5.1(side)")
        default: nil
        }
    }
    var formatTitle: String {
        switch self {
        case .immersiveStereo: "AC-4 IMS"
        case .dialoguePresentation: "AC-4 音乐与音效 + 对白"
        case .channelBased: "AC-4 声道型"
        case .ajocL3: "AC-4 L3"
        case .ajocL4: "AC-4 L4"
        case .unknown: "AC-4（呈现未识别）"
        }
    }
    var title: String {
        switch self {
        case .immersiveStereo: "IMS"
        case .dialoguePresentation: "音乐与音效 + 对白"
        case .channelBased: "声道型 AC-4"
        case .ajocL3: "A-JOC L3"
        case .ajocL4: "A-JOC L4"
        case .unknown: "未识别的 AC-4 呈现"
        }
    }
}

/// User selection for the independent AC-4 A-JOC decode path.
struct AC4DecoderOptions: Codable, Equatable, Sendable {
    static let preferenceKey = "playback.ac4DecoderOptions.v1"

    var presentationIndex = 0

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: preferenceKey),
              let decoded = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        var options = decoded
        options.presentationIndex = min(512, max(0, options.presentationIndex))
        return options
    }

    func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Self.preferenceKey)
    }
}
