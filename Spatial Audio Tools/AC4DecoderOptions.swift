import Foundation

enum AC4PresentationRoute: Equatable, Sendable {
    case immersiveStereo
    case dialoguePresentation
    case objectDialoguePresentation
    case channelBased
    case ajocL3
    case ajocL4
    case unknown

    init(minimalCompatibilityLevel: Int?, hasDialogue: Bool = false) {
        if hasDialogue {
            self = [3, 4].contains(minimalCompatibilityLevel ?? -1) ? .objectDialoguePresentation : .dialoguePresentation
            return
        }
        switch minimalCompatibilityLevel {
        case 0: self = .immersiveStereo
        case 1, 2: self = .channelBased
        case 3: self = .ajocL3
        case 4: self = .ajocL4
        default: self = .unknown
        }
    }

    var supportsAJOCAudio: Bool { self == .ajocL3 || self == .ajocL4 || self == .objectDialoguePresentation }
    static func channelOutput(for level: Int?, nativeLayout: String? = nil) -> (config: String, channels: Int, sourceLayout: String)? {
        if level == 2 && nativeLayout == "5.1.4" { return ("5.1.4", 10, "5.1.4") }
        return switch level {
        case 1: ("5.1", 6, "5.1(side)")
        // Compatibility level 2 carries a 7.1.4 presentation layout.
        case 2: ("7.1.4", 12, "7.1.4")
        default: nil
        }
    }
    var formatTitle: String {
        switch self {
        case .immersiveStereo: "AC-4 IMS"
        case .objectDialoguePresentation: "PBDE · 音乐与音效 + 对白"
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
        case .objectDialoguePresentation: "PBDE · 音乐与音效 + 对白"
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

struct PBDEStream: Decodable, Hashable, Identifiable, Sendable {
    let group: Int
    let substream: Int
    let role: String
    var id: String { "\(group):\(substream)" }
    var label: String { "组 \(group) · 子流 \(substream)" }
}

struct PBDECatalogue: Decodable, Sendable {
    struct Presentation: Decodable, Sendable {
        let index: Int
        let members: [PBDEStream]
        let selectable: Bool
    }
    let presentations: [Presentation]

    static func read(file: URL, resources: URL) throws -> Self {
        let runtime = resources.appendingPathComponent("SpecAC4")
        let task = Process()
        task.executableURL = resources.appendingPathComponent("ADMOptimizer/run-python")
        task.arguments = [runtime.appendingPathComponent("specac4.py").path, "presentations", file.path]
        var environment = ProcessInfo.processInfo.environment
        environment["SPECAC4_FORGE"] = runtime.appendingPathComponent("forge").path
        task.environment = environment
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        try task.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(Self.self, from: data)
    }
}
