import AVFoundation
import Combine
import Foundation
import Darwin
import Dispatch

/// Album companion videos are presentation assets, never queue entries.
enum AudioImportFiles {
    static func isArtworkVideo(_ url: URL) -> Bool {
        ["square_animated_artwork.mp4", "tall_animated_artwork.mp4"]
            .contains(url.lastPathComponent.lowercased())
    }
}

struct RenderLayout: Identifiable, Hashable {
    let name: String
    let channels: Int
    let channelOrder: String
    let hasStandardWaveMask: Bool
    var id: String { name }

    var channelNames: [String] {
        channelOrder.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Names describe physical speakers; indices always retain the renderer's order.
    var exportChannelNames: [String] {
        let aliases = ["FL": "L", "FR": "R", "FC": "C", "Lb": "Lrs", "Rb": "Rrs",
                       "TFL": "Ltf", "TFR": "Rtf", "TBL": "Ltr", "TBR": "Rtr"]
        let names = channelNames.map { aliases[$0] ?? $0 }
        // Five-speaker render targets have one surround pair. Keep the
        // decoder's channel indices/protocol intact, but name that pair Lrs/Rrs.
        guard name == "5.1" || name.hasPrefix("5.1.") else { return names }
        return names.map { $0 == "Ls" ? "Lrs" : ($0 == "Rs" ? "Rrs" : $0) }
    }

    func pairedExportChannel(for name: String) -> String? {
        let pairs = [
            ["L", "R"], ["C", "LFE"], ["Ls", "Rs"], ["Lrs", "Rrs"], ["Lw", "Rw"],
            ["Ltf", "Rtf"], ["Ltm", "Rtm"], ["Ltr", "Rtr"],
            ["BL", "BR"], ["FLc", "FRc"], ["SiL", "SiR"], ["LFE1", "LFE2"],
            ["TpFL", "TpFR"], ["TpBL", "TpBR"], ["TpSiL", "TpSiR"], ["BtFL", "BtFR"]
        ]
        guard exportChannelNames.contains(name),
              let pair = pairs.first(where: { $0.contains(name) }),
              let partner = pair.first(where: { $0 != name }),
              exportChannelNames.contains(partner) else { return nil }
        return partner
    }

    var exportChannelPairs: [[String]] {
        var visited = Set<String>()
        return exportChannelNames.compactMap { name in
            guard visited.insert(name).inserted else { return nil }
            if let partner = pairedExportChannel(for: name) {
                visited.insert(partner)
                return [name, partner]
            }
            return [name]
        }
    }

    /// Speaker layouts and channel counts supported by the renderer.
    static let supported: [RenderLayout] = [
        .init(name: "2.0", channels: 2, channelOrder: "L, R", hasStandardWaveMask: true),
        .init(name: "3.1", channels: 4, channelOrder: "L, R, C, LFE", hasStandardWaveMask: true),
        .init(name: "5.1", channels: 6, channelOrder: "L, R, C, LFE, Ls, Rs", hasStandardWaveMask: true),
        .init(name: "7.1", channels: 8, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs", hasStandardWaveMask: false),
        .init(name: "9.1", channels: 10, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Lw, Rw", hasStandardWaveMask: false),
        .init(name: "5.1.2", channels: 8, channelOrder: "L, R, C, LFE, Ls, Rs, Ltm, Rtm", hasStandardWaveMask: false),
        .init(name: "5.1.4", channels: 10, channelOrder: "L, R, C, LFE, Ls, Rs, Ltf, Rtf, Ltr, Rtr", hasStandardWaveMask: true),
        .init(name: "7.1.2", channels: 10, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltm, Rtm", hasStandardWaveMask: false),
        .init(name: "7.1.4", channels: 12, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltf, Rtf, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "7.1.6", channels: 14, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "9.1.2", channels: 12, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Lw, Rw, Ltm, Rtm", hasStandardWaveMask: false),
        .init(name: "9.1.4", channels: 14, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Lw, Rw, Ltf, Rtf, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "9.1.6", channels: 16, channelOrder: "L, R, C, LFE, Ls, Rs, Lrs, Rrs, Lw, Rw, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr", hasStandardWaveMask: false)
    ]

    // OpenJOC canonical output order; it differs from the Cavern/Dolby order.
    static let openJOCSupported: [RenderLayout] = [
        .init(name: "2.0", channels: 2, channelOrder: "FL, FR", hasStandardWaveMask: true),
        .init(name: "5.1", channels: 6, channelOrder: "FL, FR, FC, LFE, Ls, Rs", hasStandardWaveMask: true),
        .init(name: "5.1.2", channels: 8, channelOrder: "FL, FR, FC, LFE, Ls, Rs, TFL, TFR", hasStandardWaveMask: true),
        .init(name: "5.1.4", channels: 10, channelOrder: "FL, FR, FC, LFE, Ls, Rs, TFL, TFR, TBL, TBR", hasStandardWaveMask: true),
        .init(name: "7.1", channels: 8, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs", hasStandardWaveMask: true),
        .init(name: "7.1.2", channels: 10, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, TFL, TFR", hasStandardWaveMask: true),
        .init(name: "7.1.4", channels: 12, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, TFL, TFR, TBL, TBR", hasStandardWaveMask: true),
        .init(name: "7.1.6", channels: 14, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "9.1", channels: 10, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Lw, Rw", hasStandardWaveMask: false),
        .init(name: "9.1.2", channels: 12, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Lw, Rw, Ltm, Rtm", hasStandardWaveMask: false),
        .init(name: "9.1.4", channels: 14, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Lw, Rw, Ltf, Rtf, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "9.1.6", channels: 16, channelOrder: "FL, FR, FC, LFE, Lb, Rb, Ls, Rs, Lw, Rw, Ltf, Rtf, Ltm, Rtm, Ltr, Rtr", hasStandardWaveMask: false),
        .init(name: "22.2", channels: 24, channelOrder: "FL, FR, FC, LFE1, BL, BR, FLc, FRc, BC, LFE2, SiL, SiR, TpFL, TpFR, TpFC, TpC, TpBL, TpBR, TpSiL, TpSiR, TpBC, BtFC, BtFL, BtFR", hasStandardWaveMask: false)
    ]

    /// Every layout shown in menus, including choices that are disabled for
    /// the selected engine or input format.
    static var menuOptions: [RenderLayout] {
        var seen = Set<String>()
        return (supported + openJOCSupported).filter { seen.insert($0.name).inserted }
    }
}

enum TrueHDInput {
    static let decoderExecutableName = "truededecode"
    static let rawExtensions = ["thd", "mlp", "truehd"]
    static let cbiFormat = "Dolby TrueHD Atmos CBI"
    static let atmosFormat = "Dolby TrueHD with Dolby Atmos"

    static let cbiLayouts = RenderLayout.supported.filter {
        ["2.0", "3.1", "5.1", "7.1", "7.1.4"].contains($0.name)
    }

    static func baseChannelNames(_ layout: RenderLayout) -> [String] {
        layout.name == "7.1"
            ? ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs"]
            : layout.exportChannelNames
    }

    static func isCBI(_ url: URL, track: Int, resources: URL?) -> Bool {
        guard let resources else { return false }
        let executable = resources.appendingPathComponent(decoderExecutableName)
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return false }
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = ["--truehd-presentation-info", "--track", String(track), url.path, "-", "2.0"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            defer { timeout.cancel() }
            let result = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 && result == Data("cbi\n".utf8)
        } catch {
            return false
        }
    }

    static func formatTitle(profile: String?) -> String {
        profile?.localizedCaseInsensitiveContains("atmos") == true ? atmosFormat : RenderEngine.dolbyTrueHD.title
    }

    static func rawDuration(_ url: URL) -> Double? {
        guard rawExtensions.contains(url.pathExtension.lowercased()),
              let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        return data.withUnsafeBytes { bytes -> Double? in
            guard let start = (0..<max(0, min(bytes.count - 8, 64 * 1024))).first(where: {
                bytes[$0 + 4] == 0xf8 && bytes[$0 + 5] == 0x72
                    && bytes[$0 + 6] == 0x6f && bytes[$0 + 7] == 0xba
            }) else { return nil }
            var offset = start
            var frameDuration: Double?
            var duration = 0.0
            while offset + 8 <= bytes.count {
                let size = ((Int(bytes[offset] & 15) << 8) | Int(bytes[offset + 1])) * 2
                if bytes[offset + 4] == 0xf8, bytes[offset + 5] == 0x72,
                   bytes[offset + 6] == 0x6f, bytes[offset + 7] == 0xba, offset + 8 < bytes.count {
                    let rate = bytes[offset + 8] >> 4
                    guard [0, 1, 2, 8, 9, 10].contains(rate) else { return nil }
                    frameDuration = 40 / (rate < 8 ? 48_000.0 : 44_100.0)
                }
                guard size >= 8, size <= bytes.count - offset else { return nil }
                if let frameDuration { duration += frameDuration }
                offset += size
            }
            return offset == bytes.count && duration > 0 ? duration : nil
        }
    }

    static func rawDemuxerArguments(for url: URL) -> [String] {
        let ext = url.pathExtension.lowercased()
        guard rawExtensions.contains(ext) else { return [] }
        if ext != "mlp" { return ["-f", "truehd"] }
        // .mlp can contain either TrueHD (FBA) or DVD-Audio MLP (FBB).
        guard let file = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 64 * 1024) else { return [] }
        var offset = 0
        while offset + 8 <= bytes.count {
            let size = ((Int(bytes[offset] & 0x0f) << 8) | Int(bytes[offset + 1])) * 2
            guard size >= 8 else { break }
            if bytes[offset + 4] == 0xf8, bytes[offset + 5] == 0x72, bytes[offset + 6] == 0x6f {
                switch bytes[offset + 7] {
                case 0xba: return ["-f", "truehd"]
                case 0xbb: return ["-f", "mlp"]
                default: break
                }
            }
            offset += size
        }
        return []
    }
}

enum RenderEngine: String, CaseIterable, Identifiable {
    case cavernRenderer
    case dolbyReferencePlayer
    case dolbyTrueHD
    case openJOC
    case dolbyJOC
    case dolbyAC4IMS
    case ac4PCM
    case ac4AJOC
    case dolbyAC4
    static var allCases: [RenderEngine] { speakerEngines + [.dolbyTrueHD, .dolbyJOC, .dolbyAC4, .dolbyAC4IMS, .ac4AJOC] }
    static func speakerOptions(showingOtherDecoders: Bool) -> [Self] {
        showingOtherDecoders ? speakerEngines : [.dolbyReferencePlayer]
    }

    static let speakerEngines: [RenderEngine] = [.dolbyReferencePlayer, .openJOC, .cavernRenderer]
    static let admEngines: [RenderEngine] = [.dolbyJOC, .cavernRenderer, .openJOC, .ac4AJOC, .dolbyAC4]
    var id: String { rawValue }
    var title: String {
        switch self {
        case .cavernRenderer: "Cavernize"
        case .dolbyReferencePlayer: "杜比参考播放器"
        case .dolbyTrueHD: "Dolby TrueHD"
        case .openJOC: "OpenJOC"
        case .dolbyJOC: "Dolby JOC"
        case .dolbyAC4IMS: "Dolby AC-4 IMS"
        case .ac4PCM: "Dolby AC-4"
        case .ac4AJOC: "MacindecodeAC4"
        case .dolbyAC4: "Dolby A-JOC"
        }
    }
}

/// Menu choices for ADM reconstruction. Compatibility is a mode of the Dolby
/// JOC implementation, while A-JOC is a separate AC-4 decoder route.
enum ADMEngineMenuOption: String, CaseIterable, Identifiable {
    case cavern = "Cavern"
    case openJOC = "OpenJOC"
    case dolbyJOC = "杜比 JOC"
    case dolbyJOCCompatibility = "杜比 JOC（兼容模式）"
    case macindecodeAC4 = "MacindecodeAC4"
    case dolbyAJOC = "Dolby A-JOC"

    var id: Self { self }

    static func menuOptions(showingOtherDecoders: Bool) -> [Self] {
        showingOtherDecoders ? allCases : allCases.filter { !$0.isExperimental }
    }

    var isExperimental: Bool { self == .cavern || self == .openJOC || self == .macindecodeAC4 }

    var isAC4Engine: Bool { self == .macindecodeAC4 || self == .dolbyAJOC }

    var renderEngine: RenderEngine {
        switch self {
        case .cavern: .cavernRenderer
        case .openJOC: .openJOC
        case .dolbyJOC, .dolbyJOCCompatibility: .dolbyJOC
        case .macindecodeAC4: .ac4AJOC
        case .dolbyAJOC: .dolbyAC4
        }
    }
}

enum RenderFileNaming {
    static func channelFiles(input: URL, layout: RenderLayout) -> [URL] {
        let stem = input.deletingPathExtension().lastPathComponent
        let names = layout.exportChannelNames
        return names.enumerated().map { index, channel in
            input.deletingLastPathComponent()
                .appendingPathComponent("\(stem)_\(String(format: "%02d", index + 1)).\(channel).wav")
        }
    }
}

struct AudioTrackSummary: Identifiable, Hashable, Sendable {
    let index: Int
    let channels: Int
    let codec: String
    var id: Int { index }
    var trueHDDecodeOption: String? {
        switch codec {
        case TrueHDInput.atmosFormat, TrueHDInput.cbiFormat: return "--truehd-atmos"
        case "Dolby TrueHD": return "--truehd"
        default: return nil
        }
    }
    var title: String { "音轨 \(index + 1) · \(codec) · \(channels) 声道" }
}

enum QueueDecodeOutput: CaseIterable, Hashable {
    case adm, channels, wav
}

struct AudioQueueItem: Identifiable, Equatable {
    let id: UUID
    let url: URL
    var status: String
    var artworkData: Data?
    var mediaTitle: String?
    var disabledOutputs: Set<QueueDecodeOutput> = [.wav]
    var displayTitle: String { mediaTitle ?? url.lastPathComponent }
    var codec = "编码未知"
    var durationSeconds: Double = 0
    var skipReason: String?
    var audioTracks: [AudioTrackSummary] = []
    var sampleRate: Int = 0
    var preferredTrack = 0
    var ac4MinimalCompatibilityLevel: Int?
    var ac4PresentationLevels: [Int?] = []
    var ac4PresentationLayouts: [String?] = []
    var ac4PresentationLabels: [Int: String] = [:]
    var selectedAC4Presentations: Set<Int> = [0]
    var selectedAC4Presentation: Int { selectedAC4Presentations.min() ?? 0 }
    var isAC4PBDE: Bool { ac4PresentationLevels.count > 1 }
    var selectedAC4Level: Int? { ac4Level(for: selectedAC4Presentation) }

    func ac4Level(for presentation: Int) -> Int? {
        ac4PresentationLevels.indices.contains(presentation)
            ? ac4PresentationLevels[presentation] : ac4MinimalCompatibilityLevel
    }
    var isAC4Candidate: Bool {
        ac4MinimalCompatibilityLevel != nil || url.pathExtension.lowercased() == "ac4"
            || audioTracks.contains { $0.codec.localizedCaseInsensitiveContains("AC-4") }
    }
    var isRenderable: Bool { skipReason == nil }
    var durationText: String {
        guard durationSeconds.isFinite, durationSeconds > 0, durationSeconds < Double(Int.max) else { return "时长未知" }
        let total = Int(durationSeconds)
        let minutes = total / 60 % 60
        let seconds = total % 60
        if total >= 3600 {
            return String(format: "%lld:%02lld:%02lld", total / 3600, minutes, seconds)
        }
        return String(format: "%lld:%02lld", minutes, seconds)
    }
    init(url: URL, status: String = "待渲染", artworkData: Data? = nil) {
        id = UUID()
        self.url = url
        self.status = status
        self.artworkData = artworkData
    }
}

enum RenderOutputMode: String, CaseIterable, Identifiable {
    case speakerLayout
    case admBWFAtmos
    var id: String { rawValue }
    var title: String {
        switch self {
        case .speakerLayout: "Upmix / Downmix"
        case .admBWFAtmos: "ADM BWF（Dolby Atmos）"
        }
    }
}

enum OutputLocation: String, CaseIterable, Identifiable {
    case sourceFolder
    case customFolder
    var id: String { rawValue }
    var title: String { self == .sourceFolder ? "原文件夹" : "自定义文件夹" }
}

enum AtmosQueueFormat: String, CaseIterable {
    case ac3, eac3, eac3JOC, mlpFBA, mlpFBA16, ac4, ac4IMS, ac4L3L4, ac4PBDE

    static let trueHDLayouts = RenderLayout.supported.filter {
        ["2.0", "5.1", "7.1"].contains($0.name)
    }

    static let standardSurroundLayouts = RenderLayout.supported.filter { $0.channels <= 6 }

    var formatName: String {
        switch self {
        case .ac3: "AC-3"
        case .eac3: "E-AC-3"
        case .eac3JOC: "E-AC-3 JOC"
        case .mlpFBA: "MLP FBA"
        case .mlpFBA16: "MLP FBA 16-ch"
        case .ac4: "AC-4 Channel-Based"
        case .ac4IMS: "AC-4 IMS"
        case .ac4L3L4: "AC-4 L3/L4 (A-JOC)"
        case .ac4PBDE: "AC-4 PBDE"
        }
    }

    var marketingName: String {
        switch self {
        case .ac3: "Dolby Digital"
        case .eac3: "Dolby Digital Plus"
        case .eac3JOC: "Dolby Digital Plus with Dolby Atmos"
        case .mlpFBA: "Dolby TrueHD"
        case .mlpFBA16: "Dolby TrueHD with Dolby Atmos"
        case .ac4: "Dolby AC-4 Channel-Based"
        case .ac4IMS: "Dolby AC-4 Immersive Stereo"
        case .ac4L3L4: "Dolby AC-4 L3/L4"
        case .ac4PBDE: "Dolby AC-4 Presentation-Based Dolby Encode"
        }
    }

    static func matches(for item: AudioQueueItem) -> Set<Self> {
        guard let format = Self(item),
              format != .ac4 || [1, 2].contains(item.ac4MinimalCompatibilityLevel ?? -1) else { return [] }
        return [format]
    }

    init?(_ item: AudioQueueItem) {
        let track = item.audioTracks.first { $0.index == item.preferredTrack }
        let codec = track?.codec ?? item.codec
        switch codec {
        case "AC-3": self = .ac3
        case "E-AC-3": self = .eac3
        case "E-AC-3 JOC": self = .eac3JOC
        case "MLP FBA": self = (track?.channels ?? 0) >= 16 ? .mlpFBA16 : .mlpFBA
        case "Dolby TrueHD": self = (track?.channels ?? 0) >= 16 ? .mlpFBA16 : .mlpFBA
        case TrueHDInput.atmosFormat, TrueHDInput.cbiFormat:
            self = .mlpFBA16
        default:
            guard codec.hasPrefix("AC-4") || item.isAC4Candidate else { return nil }
            if item.isAC4PBDE { self = .ac4PBDE; return }
            switch item.ac4MinimalCompatibilityLevel {
            case 0: self = .ac4IMS
            case 3, 4: self = .ac4L3L4
            default: self = .ac4
            }
        }
    }
}

struct AtmosDecodeProfile {
    var automaticEAC3Layout = true
    var renderer: RenderEngine = .dolbyReferencePlayer
    var objectDecoder: ADMEngineMenuOption = .dolbyJOCCompatibility
    var layout = RenderLayout.supported.first { $0.name == "9.1.6" }!
}

@MainActor
final class ConversionModel: ObservableObject {
    @Published var usesDecodeProfiles = false
    @Published var decodeProfiles: [AtmosQueueFormat: AtmosDecodeProfile] = [:]

    private struct DecodePlan {
        let layout: RenderLayout
        let renderer: RenderEngine
        let objectDecoder: ADMEngineMenuOption
        let passes: [RenderOutputMode]
        let multichannel: Bool
        let mono: [Int]
        let presentation: Int?

        func engine(for mode: RenderOutputMode) -> RenderEngine {
            mode == .speakerLayout || renderer == .dolbyTrueHD ? renderer : objectDecoder.renderEngine
        }
    }

    private var activeDecodePlan: DecodePlan? {
        guard usesDecodeProfiles, isBatchRendering, batchQueue.indices.contains(batchIndex),
              let item = queueItems.first(where: { $0.id == batchQueue[batchIndex].id }) else { return nil }
        return decodePlan(for: item, presentation: batchQueue[batchIndex].presentation)
    }

    private var renderLayout: RenderLayout { activeDecodePlan?.layout ?? layout }

    private func decodePlan(for item: AudioQueueItem, presentation: Int? = nil) -> DecodePlan {
        let level = item.ac4Level(for: presentation ?? item.selectedAC4Presentation)
        let format = AtmosQueueFormat(item)
        let profile = format.flatMap { decodeProfiles[$0] } ?? AtmosDecodeProfile()
        let ims = !item.isAC4PBDE && item.ac4MinimalCompatibilityLevel == 0
        let ac4PCM = format == .ac4 || format == .ac4PBDE
        let presentationIndex = presentation ?? item.selectedAC4Presentation
        let nativeLayout = item.ac4PresentationLayouts.indices.contains(presentationIndex)
            ? item.ac4PresentationLayouts[presentationIndex] : nil
        let ac4Layout = nativeLayout ?? AC4PresentationRoute.channelOutput(for: level)?.config
            ?? (level == 0 ? "2.0" : "5.1.4")
        let cbi = item.audioTracks.contains { $0.index == item.preferredTrack && $0.codec == TrueHDInput.cbiFormat }
        let renderer: RenderEngine = ims ? .dolbyAC4IMS
            : ac4PCM ? .ac4PCM
            : [.mlpFBA, .mlpFBA16].contains(format) ? .dolbyTrueHD
            : [.ac3, .eac3].contains(format) ? .dolbyReferencePlayer
            : profile.renderer
        let standardSurround = format == .ac3 || format == .eac3
        let eac3SevenOne = format == .eac3 && item.audioTracks.contains {
            $0.index == item.preferredTrack && $0.channels == 8
        }
        let layouts = eac3SevenOne ? RenderLayout.supported.filter { $0.channels <= 6 || $0.name == "7.1" }
            : standardSurround ? AtmosQueueFormat.standardSurroundLayouts
            : format == .mlpFBA ? AtmosQueueFormat.trueHDLayouts
            : cbi ? TrueHDInput.cbiLayouts
            : renderer == .openJOC ? RenderLayout.openJOCSupported : RenderLayout.supported
        let defaultLayout = eac3SevenOne ? "7.1" : standardSurround ? "5.1" : format == .mlpFBA ? "7.1" : "7.1.4"
        let requestedLayout = format == .eac3 && profile.automaticEAC3Layout ? defaultLayout : profile.layout.name
        let target = (ims || ac4PCM) ? RenderLayout.supported.first { $0.name == (ims ? "2.0" : ac4Layout) }!
            : layouts.first { $0.name == requestedLayout }
                ?? layouts.first { $0.name == defaultLayout } ?? layouts[0]
        let outputs = enabledDecodeOutputs(for: item, presentation: presentation)
        let mono = outputs.contains(.channels) ? Array(target.exportChannelNames.indices) : []
        let multichannel = outputs.contains(.wav)
        var passes: [RenderOutputMode] = []
        if multichannel || !mono.isEmpty { passes.append(.speakerLayout) }
        if outputs.contains(.adm) { passes.append(.admBWFAtmos) }
        let objectDecoder: ADMEngineMenuOption
        if format == .ac4L3L4 {
            let allowsOtherDecoders = UserDefaults.standard.bool(forKey: OtherDecoders.storageKey)
            objectDecoder = allowsOtherDecoders && profile.objectDecoder == .macindecodeAC4
                ? .macindecodeAC4 : .dolbyAJOC
        } else if format == .ac4PBDE {
            objectDecoder = .dolbyAJOC
        } else {
            objectDecoder = profile.objectDecoder
        }
        return DecodePlan(layout: target, renderer: renderer,
                          objectDecoder: objectDecoder,
                          passes: passes, multichannel: multichannel, mono: mono, presentation: presentation)
    }

    func supportsDecodeOutput(_ output: QueueDecodeOutput, for item: AudioQueueItem, presentation: Int? = nil) -> Bool {
        guard item.isRenderable, let format = AtmosQueueFormat(item) else { return false }
        switch output {
        case .adm:
            if format == .mlpFBA16 {
                return item.audioTracks.first { $0.index == item.preferredTrack }?.codec == TrueHDInput.atmosFormat
            }
            return [.eac3JOC, .ac4L3L4, .ac4PBDE].contains(format)
        case .channels:
            return ![.ac4, .ac4IMS, .ac4L3L4, .ac4PBDE].contains(format)
        case .wav:
            return format != .ac4L3L4
        }
    }

    private func enabledDecodeOutputs(for item: AudioQueueItem, presentation: Int? = nil) -> [QueueDecodeOutput] {
        QueueDecodeOutput.allCases.filter {
            !item.disabledOutputs.contains($0) && supportsDecodeOutput($0, for: item, presentation: presentation)
        }
    }

    func decodeLayoutName(for item: AudioQueueItem) -> String {
        if AtmosQueueFormat(item) == .ac4 { return (item.ac4PresentationLayouts.first ?? nil) ?? "布局未知" }
        return decodePlan(for: item).layout.name
    }

    func selectAC4Presentation(_ presentation: Int, for id: UUID) {
        guard !isBusy, !canCancelRender,
              let index = queueItems.firstIndex(where: { $0.id == id }),
              queueItems[index].ac4PresentationLevels.indices.contains(presentation) else { return }
        if queueItems[index].selectedAC4Presentations.contains(presentation) {
            queueItems[index].selectedAC4Presentations.remove(presentation)
        } else {
            queueItems[index].selectedAC4Presentations.insert(presentation)
        }
        queueItems[index].status = "待渲染"
        selectQueueItem(id)
    }

    func setDecodeOutput(_ output: QueueDecodeOutput, enabled: Bool, for id: UUID) {
        guard !isBusy, !canCancelRender, let index = queueItems.firstIndex(where: { $0.id == id }) else { return }
        if enabled { queueItems[index].disabledOutputs.remove(output) }
        else { queueItems[index].disabledOutputs.insert(output) }
    }

    private func decodeProfileIssue(for item: AudioQueueItem) -> String? {
        guard let format = AtmosQueueFormat(item) else { return "音轨格式不在解码模块中。" }
        if format == .ac4 && (item.ac4PresentationLayouts.first ?? nil) == nil {
            return "无法识别 AC-4 源声道布局。"
        }
        if item.isAC4PBDE && item.selectedAC4Presentations.isEmpty { return "至少选择一个呈现。" }
        let plans = decodeJobs(for: item).map { decodePlan(for: item, presentation: $0.presentation) }
        for plan in plans {
            guard !plan.passes.isEmpty else {
                return plan.presentation.map { "呈现 #\($0 + 1) 至少需要一个可用的导出选项。" } ?? "至少选择一个导出选项。"
            }
            for mode in plan.passes {
                let engine = plan.engine(for: mode)
                guard let url = engineURL(for: engine), FileManager.default.isExecutableFile(atPath: url.path) else {
                    return "内置 \(engine.title) 引擎缺失。"
                }
                if [.openJOC, .dolbyJOC, .ac4AJOC, .dolbyAC4IMS, .ac4PCM, .dolbyAC4, .cavernRenderer].contains(engine), item.preferredTrack != 0 {
                    return "\(engine.title) 当前只支持第一条音轨。"
                }
            }
        }
        return nil
    }
    enum Phase: Equatable {
        case idle, inspecting, preparing, rendering, finished, failed(String)
    }

    @Published var inputURL: URL?
    @Published var outputURL: URL?
    @Published var outputFolderURL: URL?
    @Published var outputLocation: OutputLocation = .sourceFolder
    @Published var layout = RenderLayout.supported.first(where: { $0.name == "9.1.6" })!
    @Published var outputMode: RenderOutputMode = .speakerLayout
    @Published var engine: RenderEngine = .dolbyReferencePlayer
    @Published var dolbyResearchCompatibility = true
    @Published var outputMultichannel = false
    @Published var outputMonoFiles = true
    @Published var outputADM = true { didSet { updateOutputNames() } }
    @Published var admEngine: RenderEngine = .dolbyJOC { didSet { updateOutputNames() } }
    @Published var ac4ADMEngine: ADMEngineMenuOption = .dolbyAJOC
    /// nil means all channels, preserving the existing split-all export API.
    @Published var selectedMonoChannels: Set<String>?
    @Published var progress = 0.0
    @Published var selectedTrack = 0 {
        didSet {
            guard !isBusy, phase != .inspecting,
                  tracks.contains(where: { $0.index == selectedTrack }),
                  (usesDecodeProfiles || tracks.contains(where: { $0.trueHDDecodeOption != nil })),
                  let item = queueItems.firstIndex(where: { $0.id == selectedQueueItemID }) else { return }
            queueItems[item].preferredTrack = selectedTrack
            synchronizeEngineLayout()
        }
    }
    @Published var tracks: [AudioTrackSummary] = []
    @Published var queueItems: [AudioQueueItem] = []
    @Published var selectedQueueItemID: UUID?
    @Published var sampleRate = ""
    @Published var duration = ""
    @Published var phase: Phase = .idle
    @Published var status = ""
    @Published private(set) var outputLog = ""
    @Published var minimumLogLevel = OutputLogLevel(rawValue: UserDefaults.standard.string(forKey: "minimumLogLevel") ?? "INFO") ?? .info {
        didSet {
            UserDefaults.standard.set(minimumLogLevel.rawValue, forKey: "minimumLogLevel")
            outputLog = logStore.text(minimum: minimumLogLevel)
        }
    }
    private let logStore = OutputLogStore()
    var hasOutputLogEntries: Bool { logStore.hasEntries }

    func clearOutputLog() {
        logStore.clear()
        outputLog = ""
    }
    @Published var showOverwriteConfirmation = false
    @Published var durationSeconds: Double = 0

    private let dolbyEngineURL: URL?
    private let cavernEngineURL: URL?
    private let openJOCURL: URL?
    private let specJOCURL: URL?
    private let engineTemporaryDirectoryURL = FileManager.default.temporaryDirectory
        .appendingPathComponent("CavernizeSwift-\(UUID().uuidString)", isDirectory: true)
    private var process: Process?
    private var activeOutputURL: URL?
    private var activeEngineWorkingDirectory: URL?
    private var activeJobID = UUID()
    private var inspectionID = UUID()
    private var activeItemAttempt = 0
    private var activeAttemptNotes: [String] = []
    private var customOutputFolderURL: URL?
    private var filteringInputURLs: Set<URL> = []
    private var inputImportGeneration = UUID()
    private struct DecodeJob: Hashable {
        let id: UUID
        let presentation: Int?
    }

    private func decodeJobs(for item: AudioQueueItem) -> [DecodeJob] {
        if usesDecodeProfiles && item.isAC4PBDE {
            return item.selectedAC4Presentations.sorted().map { DecodeJob(id: item.id, presentation: $0) }
        }
        return [DecodeJob(id: item.id, presentation: nil)]
    }

    private var batchQueue: [DecodeJob] = []
    private var failedDecodeJobs: Set<DecodeJob> = []
    private var batchIndex = 0
    private var batchSucceeded = 0
    private var batchFailed: [(name: String, details: String)] = []
    private var batchReplacingExistingFiles = false
    private var isBatchRendering = false
    private var itemPasses: [RenderOutputMode] = []
    private var itemPassIndex = 0
    private var itemTransactionDirectory: URL?
    private var pendingOutputs: [(source: URL, destination: URL)] = []
    private var openJOCProgressStart = Date()
    private var openJOCLastLog = Date.distantPast
    private var openJOCExpectedOutputBytes: Int64 = 0

    init() {
        dolbyEngineURL = Bundle.main.resourceURL?.appendingPathComponent("eac3dec_helper")
        cavernEngineURL = Bundle.main.resourceURL?.appendingPathComponent("CavernRenderer/CavernRenderer")
        openJOCURL = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/openjoc")
        specJOCURL = Bundle.main.resourceURL?.appendingPathComponent("SpecJOC/specjoc")
    }

    /// Keep the engine selection appropriate for the selected output family.
    /// ADM reconstruction defaults to Dolby JOC; speaker rendering uses Dolby Reference Player.
    func setOutputMode(_ mode: RenderOutputMode) {
        guard !isAC4IMSInput && !isAC4AJOCInput else { return }
        if mode == .admBWFAtmos {
            if outputMode != .admBWFAtmos || !RenderEngine.admEngines.contains(engine) {
                engine = admEngine
            }
        } else {
            if outputMode == .admBWFAtmos { admEngine = engine }
            if engine == .openJOC || engine == .dolbyJOC || engine == .ac4AJOC {
                engine = .dolbyReferencePlayer
            }
        }
        outputMode = mode
        synchronizeEngineLayout()
    }

    var isTrueHDInput: Bool {
        tracks.first { $0.index == selectedTrack }?.trueHDDecodeOption != nil
    }

    var availableSpeakerEngines: [RenderEngine] {
        if isTrueHDInput { return [.dolbyTrueHD] }
        if isAC4IMSInput { return [.dolbyAC4IMS] }
        if isAC4AJOCInput { return [] }
        return RenderEngine.speakerEngines
    }

    var availableADMEngines: [RenderEngine] {
        if isAC4IMSInput { return [] }
        if isAC4AJOCInput { return [.ac4AJOC] }
        return [.dolbyJOC, .cavernRenderer, .openJOC]
    }

    var availableADMMenuOptions: [ADMEngineMenuOption] {
        if isAC4Input {
            return ADMEngineMenuOption.allCases.filter(\.isAC4Engine)
        }
        return ADMEngineMenuOption.allCases.filter { availableADMEngines.contains($0.renderEngine) }
    }

    private var selectedAC4Route: AC4PresentationRoute? {
        guard let item = inputURL.flatMap({ url in queueItems.first(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) }),
              let level = item.ac4MinimalCompatibilityLevel else { return nil }
        return AC4PresentationRoute(minimalCompatibilityLevel: level)
    }

    var isAC4IMSInput: Bool { selectedAC4Route == .immersiveStereo }
    var isAC4AJOCInput: Bool { selectedAC4Route?.supportsAJOCAudio == true }
    var isAC4Input: Bool {
        guard let inputURL else { return false }
        if inputURL.pathExtension.lowercased() == "ac4" { return true }
        if let item = queueItems.first(where: { $0.url.standardizedFileURL == inputURL.standardizedFileURL }) {
            return item.isAC4Candidate
        }
        return tracks.contains { $0.codec.localizedCaseInsensitiveContains("AC-4") }
    }
    private var selectedTrackIsTrueHDCBI: Bool {
        tracks.first(where: { $0.index == selectedTrack })?.codec == TrueHDInput.cbiFormat
    }

    private var queueContainsTrueHDCBI: Bool {
        selectedTrackIsTrueHDCBI || renderableQueueItems.contains { item in
            item.audioTracks.first(where: { $0.index == item.preferredTrack })?.codec == TrueHDInput.cbiFormat
        }
    }

    var availableLayouts: [RenderLayout] {
        if queueContainsTrueHDCBI { return TrueHDInput.cbiLayouts }
        if isAC4IMSInput { return RenderLayout.supported.filter { $0.name == "2.0" } }
        return engine == .openJOC ? RenderLayout.openJOCSupported : RenderLayout.supported
    }

    var selectedMonoIndices: [Int] {
        guard !isAC4IMSInput && !isAC4AJOCInput else { return [] }
        guard outputMonoFiles else { return [] }
        return layout.exportChannelNames.indices.filter {
            selectedMonoChannels?.contains(layout.exportChannelNames[$0]) ?? true
        }
    }

    func monoChannelSelected(_ name: String) -> Bool {
        outputMonoFiles && (selectedMonoChannels?.contains(name) ?? true)
    }

    func setMonoChannel(_ name: String, selected: Bool) {
        guard !isAC4IMSInput && !isAC4AJOCInput else { return }
        var names = Set(selectedMonoIndices.map { layout.exportChannelNames[$0] })
        guard layout.exportChannelNames.contains(name) else { return }
        if selected {
            names.insert(name)
        } else {
            if names.contains(name), let partner = layout.pairedExportChannel(for: name), names.contains(partner) {
                names.remove(partner)
            }
            names.remove(name)
        }
        selectedMonoChannels = names
        outputMonoFiles = !names.isEmpty
        updateOutputNames()
    }

    func setMultichannelOutput(_ selected: Bool) {
        guard !isAC4IMSInput && !isAC4AJOCInput else { return }
        outputMultichannel = selected
        updateOutputNames()
    }

    func setADMOutput(_ selected: Bool) {
        guard !isAC4IMSInput && !isAC4AJOCInput else { return }
        outputADM = selected
        updateOutputNames()
    }

    func selectAllMonoChannels(_ selected: Bool) {
        guard !isAC4IMSInput && !isAC4AJOCInput else { return }
        selectedMonoChannels = selected ? nil : []
        outputMonoFiles = selected
        updateOutputNames()
    }

    private var configuredPasses: [RenderOutputMode] {
        if isAC4IMSInput { return [.speakerLayout] }
        if isAC4AJOCInput { return [.admBWFAtmos] }
        if outputMode == .admBWFAtmos { return [.admBWFAtmos] }
        var passes: [RenderOutputMode] = []
        if outputMultichannel || !selectedMonoIndices.isEmpty { passes.append(.speakerLayout) }
        if outputADM { passes.append(.admBWFAtmos) }
        return passes
    }

    private var renderOutputMode: RenderOutputMode {
        isBatchRendering && itemPassIndex < itemPasses.count ? itemPasses[itemPassIndex] : outputMode
    }

    private func engine(for mode: RenderOutputMode) -> RenderEngine {
        if let plan = activeDecodePlan { return plan.engine(for: mode) }
        if mode == .speakerLayout, isTrueHDInput { return .dolbyTrueHD }
        if isAC4IMSInput { return .dolbyAC4IMS }
        if isAC4Input, ac4ADMEngine == .dolbyAJOC { return .dolbyAC4 }
        if isAC4AJOCInput { return .ac4AJOC }
        return mode == .admBWFAtmos && outputMode == .speakerLayout ? admEngine : engine
    }

    private var renderEngine: RenderEngine { engine(for: renderOutputMode) }

    private func setPassProgress(_ fraction: Double) {
        let itemProgress = (Double(itemPassIndex) + min(0.99, max(0, fraction))) / Double(max(itemPasses.count, 1))
        progress = max(progress, (Double(batchIndex) + itemProgress) / Double(max(batchQueue.count, 1)))
    }

    var speakerOutputExtension: String {
        if isTrueHDInput || isAC4IMSInput { return "wav" }
        return engine == .openJOC && !layout.hasStandardWaveMask && layout.name != "22.2" ? "caf" : "wav"
    }

    var outputFileExtension: String { outputMode == .speakerLayout ? speakerOutputExtension : "wav" }

    func synchronizeEngineLayout() {
        if isAC4IMSInput {
            layout = RenderLayout.supported.first(where: { $0.name == "2.0" })!
        }
        layout = availableLayouts.first(where: { $0.name == layout.name })
            ?? (queueContainsTrueHDCBI ? TrueHDInput.cbiLayouts.first { $0.name == "7.1.4" } : nil)
            ?? availableLayouts.first
            ?? RenderLayout.supported.first(where: { $0.name == "7.1.4" })!
        updateOutputNames()
    }

    /// 当前选中引擎对应的可执行文件。Dolby 内核缺失时明确报告缺失，
    /// 不把 Dolby 选择静默改成另一套渲染参数。
    var activeEngineURL: URL? {
        engineURL(for: isTrueHDInput && outputMode == .speakerLayout ? .dolbyTrueHD : engine)
    }

    private func engineURL(for engine: RenderEngine) -> URL? {
        switch engine {
        case .dolbyTrueHD:
            guard let url = Bundle.main.resourceURL?.appendingPathComponent(TrueHDInput.decoderExecutableName),
                  FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
            return url
        case .dolbyReferencePlayer:
            guard let dolbyEngineURL,
                  FileManager.default.isExecutableFile(atPath: dolbyEngineURL.path) else { return nil }
            return dolbyEngineURL
        case .cavernRenderer:
            return cavernEngineURL
        case .openJOC:
            return openJOCURL
        case .dolbyJOC:
            return specJOCURL
        case .dolbyAC4, .ac4PCM:
            return Bundle.main.resourceURL?.appendingPathComponent("ADMOptimizer/run-python")
        case .ac4AJOC, .dolbyAC4IMS:
            return Bundle.main.resourceURL?.appendingPathComponent("MacinDecodeAC4/macinac4")
        }
    }

    /// ADM reconstruction uses object-capable engines, never the speaker PCM helper.
    var canProduceAdmBWF: Bool {
        guard RenderEngine.admEngines.contains(engine) else { return false }
        guard let engineURL = activeEngineURL else { return false }
        return FileManager.default.isExecutableFile(atPath: engineURL.path)
    }

    var isBusy: Bool { phase == .inspecting || phase == .preparing || phase == .rendering }
    var isFilteringInputs: Bool { !filteringInputURLs.isEmpty }
    var renderableQueueItems: [AudioQueueItem] {
        queueItems.filter { item in
            item.isRenderable && item.status != "等待识别" && (!usesDecodeProfiles || !enabledDecodeOutputs(for: item).isEmpty)
        }
    }
    var skippedTaskCount: Int { queueItems.filter { !$0.isRenderable }.count }
    var canCancelRender: Bool { isBatchRendering || phase == .preparing || phase == .rendering }
    var failedTaskCount: Int { renderableQueueItems.filter { $0.status.contains("失败") }.count }
    var completedTaskCount: Int { queueItems.filter { $0.status == "已完成" }.count }
    var runningTaskCount: Int {
        queueItems.filter { ["渲染中", "重试中", "读取信息…"].contains($0.status) || $0.status.hasPrefix("自动重试") }.count
    }
    var waitingTaskCount: Int {
        queueItems.filter { $0.isRenderable && ["待渲染", "等待识别"].contains($0.status) }.count
    }
    var canClearCompletedTasks: Bool { completedTaskCount > 0 && !isBusy }
    var hasInput: Bool { inputURL != nil && !tracks.isEmpty && phase != .inspecting }
    var canRender: Bool {
        if usesDecodeProfiles { return !isBusy && !canCancelRender && !renderableQueueItems.isEmpty && blockReason == nil }
        return hasInput && !renderableQueueItems.isEmpty && outputFolderURL != nil &&
        !isBusy && !isFilteringInputs && validOutputSelection && canRenderAC4Queue && canRenderTrueHDQueue &&
        configuredPasses.allSatisfy { mode in
            let selectedEngine = engine(for: mode)
            return (mode == .admBWFAtmos ? availableADMEngines : availableSpeakerEngines).contains(selectedEngine)
                && engineURL(for: selectedEngine).map { FileManager.default.isExecutableFile(atPath: $0.path) } == true
                && !([RenderEngine.openJOC, .dolbyJOC, .ac4AJOC, .dolbyAC4IMS].contains(selectedEngine) && selectedTrack != 0)
        }
    }
    private var canRenderTrueHDQueue: Bool {
        let hasTrueHD = renderableQueueItems.contains { item in
            item.audioTracks.first { $0.index == item.preferredTrack }?.trueHDDecodeOption != nil
        } || tracks.first { $0.index == selectedTrack }?.trueHDDecodeOption != nil
        guard hasTrueHD else { return true }
        return configuredPasses == [.speakerLayout] && (!queueContainsTrueHDCBI || TrueHDInput.cbiLayouts.contains(layout))
    }
    var canRenderAC4Queue: Bool {
        let ac4Items = renderableQueueItems.filter { $0.ac4MinimalCompatibilityLevel != nil }
        guard !ac4Items.isEmpty else { return true }
        guard ac4Items.count == renderableQueueItems.count,
              let level = ac4Items.first?.ac4MinimalCompatibilityLevel,
              ac4Items.allSatisfy({ $0.ac4MinimalCompatibilityLevel == level }) else { return false }
        if level == 0 {
            return configuredPasses == [.speakerLayout] && engine(for: .speakerLayout) == .dolbyAC4IMS
        }
        return (level == 3 || level == 4) && configuredPasses == [.admBWFAtmos]
            && engine(for: .admBWFAtmos) == .ac4AJOC
    }
    var hasRenderableAC4Queue: Bool {
        renderableQueueItems.contains { $0.ac4MinimalCompatibilityLevel != nil }
    }
    var validOutputSelection: Bool {
        !configuredPasses.isEmpty
    }
    var progressIsDeterminate: Bool { phase == .rendering }

    func queueItemProgress(_ item: AudioQueueItem) -> Double {
        if item.status == "已完成" { return 1 }
        guard isBatchRendering, phase == .rendering,
              batchIndex < batchQueue.count,
              batchQueue[batchIndex].id == item.id else { return 0 }
        return min(1, max(0, progress * Double(batchQueue.count) - Double(batchIndex)))
    }

    var blockReason: String? {
        if isFilteringInputs { return "正在筛选含 E-AC-3 JOC 音轨的文件。" }
        if inputURL == nil { return "先选择一个音频文件。" }
        if phase == .inspecting { return "正在读取音轨信息。" }
        if tracks.isEmpty { return "没有找到可读取的音轨。请选择 E-AC-3 JOC、ADM BWF、LAF 或 WAV 文件。" }
        if usesDecodeProfiles {
            if outputFolderURL == nil { return "请选择输出文件夹。" }
            for item in renderableQueueItems {
                if let issue = decodeProfileIssue(for: item) { return "\(item.url.lastPathComponent)：\(issue)" }
            }
            return nil
        }
        if renderableQueueItems.contains(where: { $0.ac4MinimalCompatibilityLevel != nil }), !canRenderAC4Queue {
            return "AC-4 文件请按呈现类型分别处理：MacindecodeAC4 对 IMS 导出 2.0 扬声器布局，对 L3/L4 导出 ADM BWF。不同 AC-4 呈现不能混合渲染。"
        }
        if queueContainsTrueHDCBI, !TrueHDInput.cbiLayouts.contains(layout) {
            return "TrueHD CBI 请选择 2.0、3.1、5.1、7.1 或 7.1.4 导出。"
        }
        if !canRenderTrueHDQueue {
            return "Dolby TrueHD 音轨请选择扬声器布局导出。"
        }
        for mode in configuredPasses {
            let selectedEngine = engine(for: mode)
            if engineURL(for: selectedEngine).map({ FileManager.default.isExecutableFile(atPath: $0.path) }) != true {
                return "内置 \(selectedEngine.title) 引擎缺失。请重新安装完整 App 包。"
            }
            if [RenderEngine.openJOC, .dolbyJOC, .ac4AJOC, .dolbyAC4IMS].contains(selectedEngine), selectedTrack != 0 {
                return "\(selectedEngine.title) 当前直接读取源文件，暂不支持指定音轨；请选择音轨 1。"
            }
        }
        if outputFolderURL == nil { return "请选择输出文件夹。" }
        if !validOutputSelection { return "至少选择一个导出选项。" }
        return nil
    }

    func loadInput(_ url: URL) { addInputURLs([url]) }

    func addInputURLs(_ urls: [URL], selectingFirst: Bool = false) {
        guard !isBusy else { status = "渲染期间不能更改任务列表。"; return }
        let importGeneration = inputImportGeneration
        let preferredURL = selectingFirst ? urls.first?.standardizedFileURL : nil
        let existingSelection = preferredURL.flatMap { preferred in
            queueItems.first { $0.url.standardizedFileURL == preferred }
        }
        if let existingSelection { selectQueueItem(existingSelection.id) }
        var known = Set(queueItems.map { $0.url.standardizedFileURL })
        known.formUnion(filteringInputURLs)
        let requested = urls.filter { known.insert($0.standardizedFileURL).inserted }
        guard !requested.isEmpty else {
            if existingSelection != nil { return }
            status = "所选音频已全部在任务列表中；重复项已跳过。"
            return
        }
        filteringInputURLs.formUnion(requested.map(\.standardizedFileURL))
        status = "正在扫描文件和文件夹…"
        Task {
            let candidates = await Task.detached(priority: .userInitiated) {
                Self.collectAudioCandidates(from: requested)
            }.value
            guard inputImportGeneration == importGeneration else { return }
            filteringInputURLs.subtract(requested.map(\.standardizedFileURL))
            var known = Set(queueItems.map { $0.url.standardizedFileURL })
            known.formUnion(filteringInputURLs)
            let additions = candidates.filter { known.insert($0.standardizedFileURL).inserted }
            guard !additions.isEmpty else {
                status = candidates.isEmpty
                    ? "所选文件夹中没有受支持的音频文件。"
                    : "所选音频已全部在任务列表中；重复项已跳过。"
                return
            }
            filteringInputURLs.formUnion(additions.map(\.standardizedFileURL))
            status = "正在读取 \(additions.count) 个文件的编码和时长…"
            let probeURL = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/ffprobe")
            let placeholders = additions.map { AudioQueueItem(url: $0, status: "等待识别") }
            let placeholderIDs = Dictionary(uniqueKeysWithValues: placeholders.map { ($0.url.standardizedFileURL, $0.id) })
            queueItems.append(contentsOf: placeholders)
            await withTaskGroup(of: (URL, QueueAudioInspection).self) { group in
                var nextIndex = 0
                let initialCount = min(4, additions.count)
                for _ in 0..<initialCount {
                    let url = additions[nextIndex]
                    nextIndex += 1
                    group.addTask { [usesDecodeProfiles] in
                        (url, await QueueAudioInspection.inspect(url, executable: probeURL, acceptsDolbyDigital: usesDecodeProfiles))
                    }
                }
                while let (url, info) = await group.next() {
                    guard inputImportGeneration == importGeneration else {
                        group.cancelAll()
                        return
                    }
                    let key = url.standardizedFileURL
                    if let id = placeholderIDs[key], let index = queueItems.firstIndex(where: { $0.id == id }) {
                        var item = queueItems[index]
                        item.status = info.skipReason == nil ? "待渲染" : "已跳过"
                        item.codec = info.codec
                        item.ac4MinimalCompatibilityLevel = info.ac4MinimalCompatibilityLevel
                        item.ac4PresentationLevels = info.ac4PresentationLevels
                        item.ac4PresentationLayouts = info.ac4PresentationLayouts
                        item.ac4PresentationLabels = info.ac4PresentationLabels
                        if [.ac4, .ac4IMS].contains(AtmosQueueFormat(item)) {
                            item.disabledOutputs.remove(.wav)
                        }
                        item.durationSeconds = info.duration
                        item.skipReason = info.skipReason
                        item.audioTracks = info.tracks
                        item.sampleRate = info.sampleRate
                        item.preferredTrack = info.preferredTrack
                        queueItems[index] = item
                    }
                    filteringInputURLs.remove(key)
                    if nextIndex < additions.count {
                        let nextURL = additions[nextIndex]
                        nextIndex += 1
                        group.addTask { [usesDecodeProfiles] in
                            (nextURL, await QueueAudioInspection.inspect(nextURL, executable: probeURL, acceptsDolbyDigital: usesDecodeProfiles))
                        }
                    }
                }
            }
            guard inputImportGeneration == importGeneration else { return }
            if queueContainsTrueHDCBI { synchronizeEngineLayout() }

            if let preferredURL, let preferred = renderableQueueItems.first(where: { $0.url.standardizedFileURL == preferredURL }) {
                selectQueueItem(preferred.id)
            } else if selectedQueueItemID == nil, let first = renderableQueueItems.first {
                selectQueueItem(first.id)
            }
            status = ""
            for item in additions {
                let asset = AVURLAsset(url: item)
                let metadata = (try? await asset.load(.commonMetadata)) ?? []
                let artwork = try? await metadata.first { $0.commonKey == .commonKeyArtwork }?.load(.dataValue)
                let title = try? await metadata.first { $0.commonKey == .commonKeyTitle }?.load(.stringValue)
                guard inputImportGeneration == importGeneration else { return }
                if let id = placeholderIDs[item.standardizedFileURL], let index = queueItems.firstIndex(where: { $0.id == id }) {
                    queueItems[index].artworkData = artwork
                    let trimmedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
                    queueItems[index].mediaTitle = trimmedTitle.flatMap { $0.isEmpty ? nil : $0 }
                }
            }
        }
    }

    private nonisolated static func collectAudioCandidates(from urls: [URL]) -> [URL] {
        let extensions: Set<String> = ["m4a", "m4b", "mp4", "mov", "wav", "wave", "ec3", "eac3", "eb3", "ac3", "aiff", "aif", "caf", "flac", "mp3", "aac", "ogg", "opus", "mkv", "mka", "webm", "ts", "m2ts", "ac4", "av3a"]
        let supportedExtensions = extensions.union(TrueHDInput.rawExtensions)
        var candidates: [URL] = []
        for url in urls {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { continue }
            if isDirectory.boolValue {
                guard let enumerator = FileManager.default.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for case let file as URL in enumerator {
                    guard !AudioImportFiles.isArtworkVideo(file), supportedExtensions.contains(file.pathExtension.lowercased()),
                          let values = try? file.resourceValues(forKeys: [.isRegularFileKey]),
                          values.isRegularFile == true else { continue }
                    candidates.append(file)
                }
            } else {
                if !AudioImportFiles.isArtworkVideo(url) { candidates.append(url) }
            }
        }
        return candidates.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    func selectQueueItem(_ id: UUID) {
        guard !isBusy, !canCancelRender, let item = queueItems.first(where: { $0.id == id }), (item.isRenderable || (usesDecodeProfiles && !AtmosQueueFormat.matches(for: item).isEmpty)) else { return }
        guard selectedQueueItemID != id else { return }
        selectedQueueItemID = id
        guard item.isRenderable else { return }
        inspectInput(item.url, preserveTaskStatus: inputURL != nil)
    }

    func moveQueueItem(_ id: UUID, to targetID: UUID) {
        guard !isBusy, !canCancelRender, id != targetID,
              let source = queueItems.firstIndex(where: { $0.id == id }),
              let target = queueItems.firstIndex(where: { $0.id == targetID }) else { return }
        let item = queueItems.remove(at: source)
        queueItems.insert(item, at: target)
    }

    func moveQueueItem(_ id: UUID, to targetID: UUID, afterTarget: Bool) {
        guard let source = queueItems.firstIndex(where: { $0.id == id }),
              let target = queueItems.firstIndex(where: { $0.id == targetID }), id != targetID else { return }
        let destination = target + (afterTarget ? 1 : 0) - (source < target ? 1 : 0)
        moveQueueItem(id, to: queueItems[destination].id)
    }

    func removeQueueItem(_ id: UUID) {
        guard !isBusy else { return }
        queueItems.removeAll { $0.id == id }
        guard selectedQueueItemID == id else {
            status = "已从任务列表移除该任务。"
            return
        }
        selectedQueueItemID = renderableQueueItems.first?.id
        if let next = renderableQueueItems.first {
            inspectInput(next.url)
        } else {
            inspectionID = UUID()
            inputURL = nil
            outputURL = nil
            outputFolderURL = nil
            tracks = []
            sampleRate = ""
            duration = ""
            progress = 0
            phase = .idle
            status = ""
        }
    }

    var canClearQueue: Bool { (!queueItems.isEmpty || isFilteringInputs) && !canCancelRender }

    func clearQueue() {
        guard canClearQueue else { return }
        inputImportGeneration = UUID()
        inspectionID = UUID()
        filteringInputURLs.removeAll()
        queueItems.removeAll()
        selectedQueueItemID = nil
        inputURL = nil
        outputURL = nil
        outputFolderURL = outputLocation == .customFolder ? customOutputFolderURL : nil
        tracks = []
        selectedTrack = 0
        sampleRate = ""
        duration = ""
        durationSeconds = 0
        progress = 0
        showOverwriteConfirmation = false
        batchQueue = []
        phase = .idle
        status = ""
    }

    func clearCompletedTasks() {
        guard canClearCompletedTasks else { return }
        let selectedCompletedID = queueItems.first(where: { $0.id == selectedQueueItemID && $0.status == "已完成" })?.id
        let removedCount = completedTaskCount
        if let selectedCompletedID {
            queueItems.removeAll { $0.status == "已完成" && $0.id != selectedCompletedID }
            removeQueueItem(selectedCompletedID)
        } else {
            queueItems.removeAll { $0.status == "已完成" }
        }
        status = "已清除 \(removedCount) 个已完成任务。"
    }

    func outputFolder(for item: AudioQueueItem) -> URL {
        outputLocation == .sourceFolder
            ? item.url.deletingLastPathComponent()
            : (customOutputFolderURL ?? item.url.deletingLastPathComponent())
    }

    private func inspectInput(_ url: URL, markQueueAsReading: Bool = false, preserveTaskStatus: Bool = false) {
        inspectionID = UUID()
        let currentID = inspectionID
        inputURL = url
        synchronizeEngineLayout()
        if outputLocation == .sourceFolder { outputFolderURL = url.deletingLastPathComponent() }
        refreshOutputURL()
        if usesDecodeProfiles, preserveTaskStatus, !isBatchRendering,
           let item = queueItems.first(where: { $0.url == url }), item.isRenderable {
            tracks = item.audioTracks
            selectedTrack = item.preferredTrack
            sampleRate = item.sampleRate > 0 ? "\(item.sampleRate / 1000) kHz" : "采样率未知"
            durationSeconds = item.durationSeconds
            duration = Self.timeString(item.durationSeconds)
            return
        }
        tracks = []
        selectedTrack = 0
        sampleRate = ""
        duration = ""
        if !isBatchRendering { progress = 0 }
        phase = .inspecting
        if !preserveTaskStatus { status = "正在读取音轨…" }
        if markQueueAsReading { updateQueueStatus(for: url, to: "读取信息…") }

        Task {
            if let item = queueItems.first(where: { $0.url == url }), !item.audioTracks.isEmpty, item.isRenderable {
                guard currentID == inspectionID else { return }
                tracks = item.audioTracks
                selectedTrack = item.preferredTrack
                if !isBatchRendering, queueContainsTrueHDCBI { synchronizeEngineLayout() }
                if isTrueHDInput && !isBatchRendering && !usesDecodeProfiles {
                    outputMode = .speakerLayout
                    outputADM = false
                    if !outputMultichannel && selectedMonoIndices.isEmpty { outputMultichannel = true }
                    synchronizeEngineLayout()
                }
                sampleRate = item.sampleRate > 0 ? "\(item.sampleRate / 1000) kHz" : "采样率未知"
                duration = Self.timeString(item.durationSeconds)
                durationSeconds = item.durationSeconds
                phase = .idle
                if markQueueAsReading { updateQueueStatus(for: url, to: "待渲染") }
                if !preserveTaskStatus { status = "" }
                if isBatchRendering { launchCurrentBatchItem() }
                return
            }
            let asset = AVURLAsset(url: url)
            do {
                let assetTracks = try await asset.load(.tracks)
                let audioTracks = assetTracks.filter { $0.mediaType == .audio }
                var summaries: [AudioTrackSummary] = []
                var rates: [Int] = []
                for (index, track) in audioTracks.enumerated() {
                    let descriptions = try await track.load(.formatDescriptions)
                    let description = descriptions.first
                    let stream = description.flatMap(CMAudioFormatDescriptionGetStreamBasicDescription)?.pointee
                    let channelCount = Int(stream?.mChannelsPerFrame ?? 0)
                    let code = description.map { Self.fourCC(CMFormatDescriptionGetMediaSubType($0)) } ?? ""
                    let codec = Self.codecName(code)
                    if let rate = stream?.mSampleRate, rate > 0 { rates.append(Int(rate)) }
                    summaries.append(AudioTrackSummary(index: index, channels: channelCount, codec: codec))
                }
                let assetDuration = try await asset.load(.duration)
                let seconds = CMTimeGetSeconds(assetDuration)
                guard currentID == inspectionID else { return }
                tracks = summaries
                sampleRate = rates.first.map { "\($0 / 1000) kHz" } ?? "采样率未知"
                duration = Self.timeString(seconds)
                durationSeconds = seconds.isFinite && seconds > 0 ? seconds : 0
                phase = .idle
                if summaries.isEmpty {
                    updateQueueStatus(for: url, to: "不支持")
                } else if markQueueAsReading {
                    updateQueueStatus(for: url, to: "待渲染")
                }
                if !preserveTaskStatus {
                    status = summaries.isEmpty
                        ? "未发现音轨。请换用受支持的音频文件。"
                        : ""
                }
                if self.isBatchRendering { self.launchCurrentBatchItem() }
            } catch {
                guard currentID == inspectionID else { return }
                phase = .failed("无法读取此文件的音轨信息。\(error.localizedDescription)")
                updateQueueStatus(for: url, to: "读取失败")
                if !preserveTaskStatus { status = "读取失败：\(error.localizedDescription)" }
                if self.isBatchRendering { self.finishBatchItem(success: false, details: "无法读取音轨信息：\(error.localizedDescription)") }
            }
        }
    }

    func chooseOutputFolder(_ url: URL) {
        outputFolderURL = url
        customOutputFolderURL = url
        outputLocation = .customFolder
        refreshOutputURL()
        status = "输出文件夹已设置。"
    }

    func useSourceFolder() {
        outputLocation = .sourceFolder
        if let inputURL { outputFolderURL = inputURL.deletingLastPathComponent() }
        refreshOutputURL()
    }

    func useCustomFolder() {
        outputLocation = .customFolder
        outputFolderURL = customOutputFolderURL
        refreshOutputURL()
    }

    func selectSourceFile(_ url: URL) { loadInput(url) }

    func updateOutputNames() { refreshOutputURL() }

    private func updateQueueStatus(for url: URL, to value: String) {
        guard let index = queueItems.firstIndex(where: { $0.url.standardizedFileURL == url.standardizedFileURL }) else { return }
        queueItems[index].status = value
    }

    private func refreshOutputURL() {
        guard let inputURL else { outputURL = nil; return }
        outputURL = plannedOutputURL(for: inputURL, mode: configuredPasses.first ?? outputMode)
    }

    func requestRender() {
        guard canRender else { return }
        guard !queueItems.isEmpty else { status = "任务列表为空。请先添加音频。"; return }
        let planned = renderableQueueItems.flatMap { plannedExportURLs(for: $0.url) }
        let uniquePaths = Set(planned.map { $0.standardizedFileURL })
        guard uniquePaths.count == planned.count else {
            status = "多个任务会生成同名输出文件。请将输出位置设为原文件夹，或整理源文件名后再渲染。"
            return
        }
        for item in queueItems {
            guard !planned.contains(where: { $0.standardizedFileURL == item.url.standardizedFileURL }) else {
                status = "输出文件与源音频重名：\(item.url.lastPathComponent)。请选择其他输出位置。"
                return
            }
        }
        if planned.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            showOverwriteConfirmation = true
        } else {
            render(replacingExistingFile: false)
        }
    }

    func render(replacingExistingFile: Bool) {
        guard canRender, !queueItems.isEmpty else { return }
        batchQueue = renderableQueueItems.flatMap { decodeJobs(for: $0) }
        failedDecodeJobs.removeAll()
        batchIndex = 0
        batchSucceeded = 0
        batchFailed = []
        batchReplacingExistingFiles = replacingExistingFile
        isBatchRendering = true
        clearOutputLog()
        for item in queueItems where !item.isRenderable {
            appendLog("跳过 \(item.url.lastPathComponent)：\(item.skipReason ?? item.codec)", module: "Queue", level: .warning)
        }
        status = "准备渲染 \(batchQueue.count) 个任务…"
        beginCurrentBatchItem()
    }

    func retryFailedTasks() {
        guard canRender else { return }
        let failedIDs = renderableQueueItems.filter { $0.status.contains("失败") }
            .flatMap { decodeJobs(for: $0) }.filter { failedDecodeJobs.contains($0) }
        guard !failedIDs.isEmpty else { return }
        batchQueue = failedIDs
        batchIndex = 0
        batchSucceeded = 0
        batchFailed = []
        batchReplacingExistingFiles = true
        isBatchRendering = true
        status = "仅重试 \(batchQueue.count) 个失败任务…"
        beginCurrentBatchItem()
    }

    private func beginCurrentBatchItem() {
        guard isBatchRendering else { return }
        guard batchIndex < batchQueue.count,
              let item = queueItems.first(where: { $0.id == batchQueue[batchIndex].id }) else {
            finishBatch()
            return
        }
        progress = Double(batchIndex) / Double(max(batchQueue.count, 1))
        activeItemAttempt = 0
        activeAttemptNotes = []
        itemPasses = activeDecodePlan?.passes ?? configuredPasses
        itemPassIndex = 0
        pendingOutputs = []
        let transaction = outputFolder(for: item)
            .appendingPathComponent(".SpatialAudio-exports-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: transaction, withIntermediateDirectories: true)
            itemTransactionDirectory = transaction
        } catch {
            finishBatchItem(success: false, details: "无法创建输出临时文件夹：\(error.localizedDescription)")
            return
        }
        selectedQueueItemID = item.id
        inspectInput(item.url, markQueueAsReading: true)
        status = "读取任务 \(batchIndex + 1)/\(batchQueue.count)：\(item.url.lastPathComponent)…"
    }

    private func finishBatchItem(success: Bool, details: String = "") {
        guard isBatchRendering else { return }
        if let transaction = itemTransactionDirectory { try? FileManager.default.removeItem(at: transaction) }
        itemTransactionDirectory = nil
        pendingOutputs = []
        let job = batchQueue[batchIndex]
        if success { failedDecodeJobs.remove(job) }
        else { failedDecodeJobs.insert(job) }
        if let item = queueItems.first(where: { $0.id == job.id }) {
            let itemFailed = failedDecodeJobs.contains { $0.id == job.id }
            let hasMore = batchQueue.dropFirst(batchIndex + 1).contains { $0.id == job.id }
            if !hasMore { updateQueueStatus(for: item.url, to: itemFailed ? "渲染失败" : "已完成") }
        }
        appendLog(success ? "任务完成" : "任务失败：\(details)", module: "Queue", level: success ? .info : .error)
        if success { batchSucceeded += 1 }
        else if let item = queueItems.first(where: { $0.id == batchQueue[batchIndex].id }) {
            let presentation = job.presentation.map { " · 呈现 #\($0 + 1)" } ?? ""
            batchFailed.append((item.url.lastPathComponent + presentation, details))
        }
        batchIndex += 1
        guard batchIndex < batchQueue.count else { finishBatch(); return }
        beginCurrentBatchItem()
    }

    private func finishBatch() {
        isBatchRendering = false
        progress = 1
        if batchFailed.isEmpty {
            phase = .finished
            status = "全部渲染完成：\(batchSucceeded) 个任务。"
        } else {
            phase = .failed(batchFailed.map { "\($0.name)：\($0.details)" }.joined(separator: "\n\n"))
            status = "渲染结束：成功 \(batchSucceeded) 个，失败 \(batchFailed.count) 个。失败项已保留在列表中，可单独重试。"
        }
    }

    private func launchCurrentBatchItem() {
        // A batch has exactly one renderer process at a time. The next item is
        // launched only after the current process exits and outputs are committed.
        guard process == nil else { return }
        let engine = renderEngine
        let outputMode = renderOutputMode
        guard isBatchRendering,
              batchIndex < batchQueue.count,
              let inputURL,
              let engineURL = engineURL(for: engine),
              let transaction = itemTransactionDirectory,
              !tracks.isEmpty else {
            if isBatchRendering { finishBatchItem(success: false, details: "无法读取音轨或启动渲染引擎。") }
            return
        }
        let outputURL = plannedOutputURL(for: inputURL, mode: outputMode)
        if selectedTrack >= tracks.count { selectedTrack = 0 }
        let outputs = expectedOutputs(outputURL: outputURL, inputURL: inputURL)
        // OpenJOC's diagnostic sidecar is not an application output. Remove
        // stale reports before checking destinations so only the ADM BWF WAV
        // participates in overwrite handling.
        if outputMode == .admBWFAtmos && engine == .openJOC {
            try? FileManager.default.removeItem(at: admReportURL(for: outputURL))
        }
        if !batchReplacingExistingFiles, outputs.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            updateQueueStatus(for: inputURL, to: "输出已存在")
            finishBatchItem(success: false, details: "输出文件已存在。")
            return
        }
        phase = .preparing
        setPassProgress(0)
        let retryLabel = activeItemAttempt > 0 ? "（自动重试 \(activeItemAttempt)/10）" : ""
        status = "正在渲染任务 \(batchIndex + 1)/\(batchQueue.count)：\(inputURL.lastPathComponent)\(retryLabel)…"
        updateQueueStatus(for: inputURL, to: activeItemAttempt > 0 ? "重试中" : "渲染中")
        appendLog("[准备] \(inputURL.lastPathComponent)：正在启动 \(engine.title)…")
        appendLog("导出阶段 \(itemPassIndex + 1)/\(itemPasses.count)：\(outputMode == .admBWFAtmos ? "ADM BWF" : renderLayout.name)\n目标：\(outputs.map(\.lastPathComponent).joined(separator: "、"))", module: "Export")
        let task = Process()
        task.executableURL = engineURL
        if engine == .openJOC, let openJOCURL {
            var environment = ProcessInfo.processInfo.environment
            let bundledToolDirectory = openJOCURL.deletingLastPathComponent().path
            environment["PATH"] = "\(bundledToolDirectory):\(environment["PATH"] ?? "/usr/bin:/bin")"
            task.environment = environment
        }
        let stagedOutputURL = stagingURL(for: transaction.appendingPathComponent(outputURL.lastPathComponent))
        let isAC4IMSDecode = engine == .dolbyAC4IMS
        let imsRawPCMURL = isAC4IMSDecode ? stagedOutputURL.appendingPathExtension("rawpcm") : nil
        if let imsRawPCMURL, !FileManager.default.createFile(atPath: imsRawPCMURL.path, contents: nil) {
            finishBatchItem(success: false, details: "无法创建 AC-4 IMS PCM 临时文件。")
            return
        }
        let imsPCMHandle = imsRawPCMURL.flatMap { try? FileHandle(forWritingTo: $0) }
        if isAC4IMSDecode && imsPCMHandle == nil {
            finishBatchItem(success: false, details: "无法写入 AC-4 IMS PCM 临时文件。")
            return
        }

        let trueHDADM = engine == .dolbyTrueHD && outputMode == .admBWFAtmos
        let isDolbyEngine = engine == .dolbyReferencePlayer || (engine == .dolbyTrueHD && !trueHDADM)

        var engineInputURL = inputURL
        var engineOutputURL = stagedOutputURL
        let discDuration = engine == .dolbyJOC ? PlaybackMetadataReader.eb3Duration(inputURL) : nil
        if trueHDADM, let resources = Bundle.main.resourceURL {
            // Capture the original object slots before any speaker rendering.
            task.executableURL = URL(fileURLWithPath: "/bin/sh")
            task.arguments = ["-ec", """
                cd "$1"
                export TMPDIR="$1"
                "$2/truededecode" --truehd-atmos --truehd-objects-only --track "$3" --dolby-root "$2/DRPCore" --truehd-object-pcm slots.raw --truehd-object-metadata metadata.txt "$4" - 2.0 >/dev/null
                "$2/SpecJOC/specjoc" truehd-positions metadata.txt >positions.ndjson
                exec "$2/admbwfoutput" truehd slots.raw positions.ndjson "$5"
                """, "TrueHD-ADM", transaction.path, resources.path, String(selectedTrack), inputURL.path, stagedOutputURL.path]
        } else if isDolbyEngine {
            // The Dolby helper embeds paths in a GStreamer launch string. Give it
            // simple temporary paths so quotes/backslashes in user paths cannot
            // alter the pipeline. The original files remain untouched.
            let workDirectory = engineTemporaryDirectoryURL
                .appendingPathComponent("job-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: engineTemporaryDirectoryURL, withIntermediateDirectories: true)
                try FileManager.default.createDirectory(at: workDirectory, withIntermediateDirectories: true)
                let extensionName = inputURL.pathExtension.isEmpty ? "audio" : inputURL.pathExtension
                let helperInput = workDirectory.appendingPathComponent("input.\(extensionName)")
                let helperOutput = workDirectory.appendingPathComponent("output.wav")
                do {
                    // GStreamer may treat an M4A reached through a symlink as a
                    // partial stream. A hard link preserves the original bytes
                    // and inode; use a copy when the input is on another volume.
                    try FileManager.default.linkItem(at: inputURL, to: helperInput)
                } catch {
                    try FileManager.default.copyItem(at: inputURL, to: helperInput)
                }
                var environment = ProcessInfo.processInfo.environment
                // The Dolby helper stores its GStreamer registry under TMPDIR.
                // Isolate every job: reusing one registry across sequential
                // tracks can make later decodes terminate early.
                environment["TMPDIR"] = workDirectory.path
                task.environment = environment
                engineInputURL = helperInput
                engineOutputURL = helperOutput
                activeEngineWorkingDirectory = workDirectory
            } catch {
                try? FileManager.default.removeItem(at: workDirectory)
                phase = .preparing
                finishBatchItem(success: false, details: "无法准备临时渲染路径：\(error.localizedDescription)")
                return
            }
            // Dolby 解码内核：S32LE（32bit 整数）输出。多声道与后续拆分的
            // 单声道文件都保持 32bit，不做位深截断。
            let layoutName = outputMode == .speakerLayout ? renderLayout.name : "7.1.4"
            let expectedBytes = Int64(Double(renderLayout.channels * 48000 * 4) * max(durationSeconds, 0))
            var args: [String] = [
                "--dolby-root", Bundle.main.resourceURL?.appendingPathComponent("DRPCore").path ?? "",
                "--track", String(selectedTrack),
                "--format", "S32LE",
                "--progress-total", String(expectedBytes),
                engineInputURL.path,
                engineOutputURL.path,
                layoutName
            ]
            if let option = tracks.first(where: { $0.index == selectedTrack })?.trueHDDecodeOption {
                args.insert(option, at: 0)
            }
            task.arguments = args
        } else if engine == .ac4PCM || engine == .dolbyAC4 {
            guard let runtime = Bundle.main.resourceURL?.appendingPathComponent("SpecAC4") else {
                finishBatchItem(success: false, details: "无法找到 AC-4 解码器。")
                return
            }
            var environment = ProcessInfo.processInfo.environment
            environment["SPECAC4_QUEUE_PROGRESS"] = "1"
            environment["SPECAC4_FORGE"] = runtime.appendingPathComponent("forge").path
            task.environment = environment
            task.arguments = [runtime.appendingPathComponent("specac4.py").path, "decode",
                              inputURL.path, stagedOutputURL.path, "--presentation",
                              String(activeDecodePlan?.presentation ?? 0),
                              "--format", engine == .ac4PCM ? "pcm" : "adm"]
            if engine == .ac4PCM { task.arguments?.append(contentsOf: ["--layout", renderLayout.name]) }
        } else if engine == .dolbyAC4IMS {
            appendLog("[启动 MacindecodeAC4 · IMS] 参考解码器输出固定 48 kHz、2.0 浮点 PCM。\n")
            task.arguments = ["stream-ims-pcm", inputURL.path]
        } else if engine == .dolbyJOC {
            appendLog("[启动 Dolby JOC] 公开规范实验实现，重构对象 PCM 和动态 ADM；非杜比官方 SDK。\n")
            task.arguments = ["reconstruct", inputURL.path, stagedOutputURL.path,
                              "--adm-policy", "compatibility-sidecar"]
            let compatibility = activeDecodePlan.map { $0.objectDecoder == .dolbyJOCCompatibility } ?? dolbyResearchCompatibility
            if compatibility { task.arguments?.append("--research-allow-missing-codecdata") }
        } else if engine == .ac4AJOC {
            appendLog("[启动 MacindecodeAC4 · A-JOC] 独立 A-JOC 矩阵解码；使用 RF64/dbmd 兼容配置，不经过 DRP。\n")
            task.arguments = ["export-full-adm-bwf", "--presentation", "0", "--compatibility", "logic",
                              "--output", stagedOutputURL.path, inputURL.path]
        } else if engine == .openJOC {
            if outputMode == .admBWFAtmos {
                appendLog("[启动 OpenJOC] export-adm：\(inputURL.lastPathComponent)\n")
                task.arguments = ["export-adm", inputURL.path, "--output", stagedOutputURL.path, "--adm-policy", "strict", "--overwrite"]
                openJOCExpectedOutputBytes = Int64(max(0, durationSeconds) * 21 * 48_000 * 3)
            } else {
                appendLog("[启动 OpenJOC] render-joc：\(renderLayout.name)，\(renderLayout.channels) 声道，32 位浮点 \(speakerOutputExtension.uppercased())\n[声道顺序] \(renderLayout.channelOrder)\n")
                task.arguments = ["render-joc", inputURL.path, "--layout", renderLayout.name,
                                  "--output", stagedOutputURL.path, "--overwrite"]
                openJOCExpectedOutputBytes = Int64(max(0, durationSeconds) * Double(renderLayout.channels) * 48_000 * 4)
            }
        } else {
            task.arguments = [
                "-input", inputURL.path,
                "-track", String(selectedTrack),
                "-target", outputMode == .speakerLayout ? renderLayout.name : "7.1.4",
                "-format", outputMode == .speakerLayout ? "PCM_LE" : "ADM_BWF_Atmos",
                "-output", stagedOutputURL.path
            ]
        }
        let helperOutputURL = engineOutputURL
        let requiresADMMetadata = outputMode == .admBWFAtmos && engine == .cavernRenderer
        let expectedDurationBytes = Double(renderLayout.channels * 48000 * 4) * max(durationSeconds, 0)
        let minimumOutputBytes = isDolbyEngine
            ? Int64(min(expectedDurationBytes * 0.90, max(0, expectedDurationBytes - Double(renderLayout.channels * 48000 * 4))))
            : 0
        let validationChannelCount = renderLayout.channels
        let validationSourceDuration = duration
        let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("CavernizeSwift-\(UUID().uuidString).log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            phase = .preparing
            finishBatchItem(success: false, details: "无法创建渲染日志。")
            return
        }
        let jobID = UUID()
        activeJobID = jobID
        let logModule = engine.title
        let stdoutLog = EngineLogStream()
        let stderrLog = EngineLogStream()
        let progressPipe = Pipe()
        let errorPipe = Pipe()
        if isAC4IMSDecode {
            task.standardOutput = imsPCMHandle!
        } else {
            task.standardOutput = progressPipe
        }
        task.standardError = errorPipe
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            try? logHandle.write(contentsOf: data)
            let lines = stderrLog.consume(data)
            // macinac4 emits one-line JSON diagnostics on stderr. Render
            // mapping warnings as readable warnings instead of dumping the
            // encoded diagnostic into the decoder log as ordinary info.
            let loggedLines = lines.map { line -> (String, OutputLogLevel) in
                guard let data = line.data(using: .utf8),
                      let diagnostic = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      diagnostic["level"] as? String == "warning" else {
                    return (line, .info)
                }
                let context = diagnostic["context"] as? [String: Any] ?? [:]
                let field = context["field"] as? String ?? "metadata"
                let detail = context["detail"] as? String ?? diagnostic["message"] as? String ?? line
                return ("AC-4 映射告警（\(field)）：\(detail)", .warning)
            }
            Task { @MainActor in
                guard let self, self.activeJobID == jobID else { return }
                for (line, level) in loggedLines {
                    self.appendLog(line, module: logModule, level: level)
                }
                if self.renderEngine == .dolbyJOC,
                   let percent = lines.reversed().compactMap({ line -> Double? in
                       guard line.hasPrefix("progress=") else { return nil }
                       return Double(line.dropFirst(9))
                   }).first {
                    self.setPassProgress(min(95, max(0, percent)) / 100)
                    self.status = "Dolby 正在重构对象 PCM 和 ADM BWF… \(Int(percent))%"
                }
            }
        }
        if !isAC4IMSDecode { progressPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            try? logHandle.write(contentsOf: data)
            let line = stdoutLog.consume(data).joined(separator: "\n")
            Task { @MainActor in
                guard let self else { return }
                guard self.activeJobID == jobID else { return }
                self.appendLog(line, module: logModule)
            }
            let matches = line.split(whereSeparator: \.isNewline).compactMap { row -> Double? in
                guard let marker = row.range(of: "progress=") else { return nil }
                return Double(row[marker.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "%", with: ""))
            }
            guard let latest = matches.last else { return }
            Task { @MainActor in
                guard let self else { return }
                guard self.activeJobID == jobID else { return }
                self.setPassProgress(latest / 100)
            }
        } }
        process = task
        activeOutputURL = stagedOutputURL
        let helperWorkDirectory = activeEngineWorkingDirectory
        let isOpenJOCOutput = engine == .openJOC && outputMode == .admBWFAtmos
        let isOpenJOCSpeaker = engine == .openJOC && outputMode == .speakerLayout
        let isSpecADM = engine == .dolbyJOC && outputMode == .admBWFAtmos
        let isAC4ADM = engine == .ac4AJOC && outputMode == .admBWFAtmos
        let speakerDuration = discDuration ?? (activeDecodePlan?.presentation == nil ? durationSeconds : 0)
        task.terminationHandler = { [weak self] process in
            progressPipe.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            try? imsPCMHandle?.close()
            // Drain both pipes after exit. The readability callbacks can still
            // have buffered the final diagnostic line when the process closes.
            let remainingOutput = isAC4IMSDecode ? Data() : progressPipe.fileHandleForReading.readDataToEndOfFile()
            let remainingError = errorPipe.fileHandleForReading.readDataToEndOfFile()
            if !remainingOutput.isEmpty { try? logHandle.write(contentsOf: remainingOutput) }
            if !remainingError.isEmpty { try? logHandle.write(contentsOf: remainingError) }
            try? logHandle.close()
            let data = (try? Data(contentsOf: logURL)) ?? Data()
            let engineLog = String(data: data, encoding: .utf8) ?? ""
            try? FileManager.default.removeItem(at: logURL)
            Task.detached(priority: .utility) { [weak self] in
                let imsConversionIssue: String?
                if let imsRawPCMURL {
                    do {
                        try Self.wrapIMSFloatPCM(rawURL: imsRawPCMURL, outputURL: stagedOutputURL)
                        try? FileManager.default.removeItem(at: imsRawPCMURL)
                        imsConversionIssue = nil
                    } catch {
                        imsConversionIssue = "AC-4 IMS PCM 转换失败：\(error.localizedDescription)"
                    }
                } else {
                    imsConversionIssue = nil
                }
                // ADM metadata is appended only when the renderer closes its
                // writer. Parse it off the UI executor before accepting output.
                let shouldValidateADM = outputMode == .admBWFAtmos
                    && process.terminationStatus == 0
                    && FileManager.default.fileExists(atPath: stagedOutputURL.path)
                let admMetadataIssue: String?
                if shouldValidateADM {
                    do {
                        if requiresADMMetadata {
                            try ADMOutputValidator.normalizeRIFFChunkPadding(at: stagedOutputURL)
                        }
                        try await ADMExportMetadata.finalize(stagedOutputURL, source: inputURL)
                        admMetadataIssue = ADMOutputValidator.validationIssue(at: stagedOutputURL, requiresDolbyMetadata: true)
                    } catch {
                        admMetadataIssue = error.localizedDescription
                    }
                } else {
                    admMetadataIssue = nil
                }
                let specDurationIssue = (isSpecADM || trueHDADM) && process.terminationStatus == 0
                    ? Self.validateADMPCM(at: stagedOutputURL, duration: speakerDuration) : nil
                let openJOCValidationIssue: String?
                if isOpenJOCOutput, process.terminationStatus == 0,
                   FileManager.default.fileExists(atPath: stagedOutputURL.path) {
                    openJOCValidationIssue = Self.validateOpenJOCOutput(executable: engineURL, output: stagedOutputURL)
                } else {
                    openJOCValidationIssue = nil
                }
                let speakerIssue = (isOpenJOCSpeaker || isAC4IMSDecode || engine == .ac4PCM) && process.terminationStatus == 0
                    ? Self.validateSpeakerOutput(at: stagedOutputURL, channels: validationChannelCount, duration: speakerDuration)
                    : nil
                await MainActor.run {
                guard let self else { return }
                guard self.activeJobID == jobID else {
                    self.removeStagedOutput(at: stagedOutputURL)
                    if let helperWorkDirectory { try? FileManager.default.removeItem(at: helperWorkDirectory) }
                    return
                }
                let tail = stdoutLog.consume(remainingOutput, final: true) + stderrLog.consume(remainingError, final: true)
                self.appendLog(tail.joined(separator: "\n"), module: logModule)
                self.appendLog("进程退出，退出码 \(process.terminationStatus)", module: logModule,
                               level: process.terminationStatus == 0 ? .info : .error)
                if isOpenJOCSpeaker || isAC4IMSDecode, process.terminationStatus == 0, speakerIssue == nil {
                    self.appendLog("[校验 PCM] 声道数、采样率和时长检查通过，正在保存输出…\n")
                }
                self.process = nil
                self.activeOutputURL = nil
                self.activeEngineWorkingDirectory = nil
                if isOpenJOCOutput, process.terminationStatus == 0 {
                    self.appendLog("[完成生成] OpenJOC 进程已结束，正在检查 ADM BWF 临时文件…\n")
                }
                let outputExists = FileManager.default.fileExists(atPath: helperOutputURL.path)
                let outputSize = (try? FileManager.default.attributesOfItem(atPath: helperOutputURL.path)[.size] as? NSNumber)?.int64Value ?? 0
                let outputIsComplete = !isDolbyEngine || outputSize >= minimumOutputBytes
                if process.terminationStatus == 0,
                   outputExists,
                   outputSize > 0, outputIsComplete,
                   admMetadataIssue == nil,
                   openJOCValidationIssue == nil, speakerIssue == nil, specDurationIssue == nil, imsConversionIssue == nil {
                    if isDolbyEngine, helperOutputURL != stagedOutputURL {
                        do { try FileManager.default.moveItem(at: helperOutputURL, to: stagedOutputURL) }
                        catch {
                            if let helperWorkDirectory { try? FileManager.default.removeItem(at: helperWorkDirectory) }
                            self.phase = .preparing
                            self.finishBatchItem(success: false, details: "无法准备输出文件：\(error.localizedDescription)")
                            return
                        }
                    }
                    if let helperWorkDirectory { try? FileManager.default.removeItem(at: helperWorkDirectory) }
                    do {
                        if isOpenJOCOutput {
                            self.appendLog("[验证 ADM] RIFF/RF64、AXML、CHNA、DBMD 结构验证通过，正在保存输出…\n")
                        }
                        try self.finishOutputs(stagedURL: stagedOutputURL, outputURL: outputURL)
                        self.itemPassIndex += 1
                        if self.itemPassIndex < self.itemPasses.count {
                            self.activeItemAttempt = 0
                            self.activeAttemptNotes = []
                            self.phase = .preparing
                            self.launchCurrentBatchItem()
                        } else {
                            try self.commitPendingOutputs()
                            self.finishBatchItem(success: true)
                        }
                    } catch {
                        self.removeStagedOutput(at: stagedOutputURL)
                        self.phase = .preparing
                        self.updateQueueStatus(for: inputURL, to: "保存失败")
                        self.finishBatchItem(success: false, details: "无法保存输出文件：\(error.localizedDescription)")
                    }
                } else {
                    self.removeStagedOutput(at: stagedOutputURL)
                    if isOpenJOCOutput {
                        let reason = openJOCValidationIssue ?? engineLog
                        self.appendLog("[失败] OpenJOC 输出未通过：\(reason.isEmpty ? "未返回详细错误" : reason)\n")
                    }
                    if let helperWorkDirectory { try? FileManager.default.removeItem(at: helperWorkDirectory) }
                    // The Dolby pipeline can occasionally signal EOS before it
                    // has emitted the full track. Never publish that WAV: rerun
                    // with a fresh helper process/registry and verify again.
                    let actualSeconds = Double(max(0, outputSize - 128)) / Double(validationChannelCount * 48000 * 4)
                    let attemptSummary = String(format: "第 %d 次：退出码 %d，输出约 %.1f 秒", self.activeItemAttempt + 1, process.terminationStatus, actualSeconds)
                    let shouldRetryDolbyRender = isDolbyEngine
                        && self.activeItemAttempt < 10
                        && (process.terminationStatus != 0 || !outputIsComplete)
                    let shouldRetryADMRender = requiresADMMetadata
                        && self.activeItemAttempt < 3
                        && (process.terminationStatus != 0 || admMetadataIssue != nil)
                    if shouldRetryDolbyRender || shouldRetryADMRender {
                        self.activeAttemptNotes.append(attemptSummary)
                        self.activeItemAttempt += 1
                        let maximumAttempts = isDolbyEngine ? 10 : 3
                        self.updateQueueStatus(for: inputURL, to: "自动重试 \(self.activeItemAttempt)/\(maximumAttempts)")
                        let delay = min(0.5 * pow(2.0, Double(self.activeItemAttempt - 1)), 8.0)
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(delay))
                            guard self.activeJobID == jobID, self.isBatchRendering else { return }
                            self.launchCurrentBatchItem()
                        }
                        return
                    }
                    let details: String
                    if isSpecADM,
                       let unsupportedTrim = engineLog.split(whereSeparator: \.isNewline)
                        .first(where: { $0.contains("Unsupported: OAMD trim at sample") }) {
                        let renderedSpeakerPass = self.itemPasses.prefix(self.itemPassIndex)
                            .contains(.speakerLayout)
                        let transactionNote = renderedSpeakerPass
                            ? "此前暂存的 \(self.renderLayout.name) 声道文件已随失败事务回滚。"
                            : "本次只执行 ADM BWF 阶段，没有已完成的声道输出被回滚。"
                        details = "错误代码：DOLBY_ADM_UNSUPPORTED_OAMD_TRIM（当前公开规范实验引擎无法把输入中的 OAMD warp/trim 或自定义扬声器配置映射为 ADM，因此拒绝生成不准确的文件。）\n引擎诊断：\(unsupportedTrim)\n\(transactionNote)若只需要扬声器声道 PCM，请改选扬声器布局渲染并关闭 ADM BWF 输出；若需要对象 ADM，请使用能处理这些 OAMD 控制的引擎，或调整源内容中的相关控制。"
                    } else if isSpecADM && process.terminationStatus != 0 {
                        let engineDetails = engineLog.isEmpty ? "引擎未提供更多错误信息。" : engineLog
                        details = "错误代码：DOLBY_ADM_RENDER_FAILED（Dolby 公开规范实验引擎退出码 \(process.terminationStatus)，没有生成有效的 ADM 文件。）\n\(engineDetails)"
                    } else if isSpecADM || trueHDADM, let issue = admMetadataIssue ?? specDurationIssue {
                        details = "错误代码：DOLBY_ADM_INVALID（\(issue)）。已丢弃未通过校验的输出。"
                    } else if let imsConversionIssue {
                        details = imsConversionIssue
                    } else if let speakerIssue {
                        details = "错误代码：\(isAC4IMSDecode ? "AC4_IMS_PCM_INVALID" : "OPENJOC_PCM_INVALID")（\(speakerIssue)）。已丢弃不完整输出。"
                    } else if self.renderEngine == .openJOC,
                       engineLog.contains("strict ADM export requires a verified audio-to-spatial-metadata binding") {
                        details = "错误代码：OPENJOC_ADM_AUTOMATION_UNAVAILABLE（当前 JOC/OAMD 配置未通过 OpenJOC 动态对象绑定校验）。为避免导出没有运动自动化的静态 ADM，已拒绝并丢弃输出。\n\(engineLog)"
                    } else if self.renderEngine == .openJOC, !outputExists,
                              !engineLog.isEmpty {
                        details = "错误代码：OPENJOC_EXPORT_FAILED（OpenJOC 在生成或校验阶段失败，未留下输出文件）。\n\(engineLog)"
                    } else if !outputExists || outputSize == 0 {
                        let engineDetails = engineLog.isEmpty ? "引擎未提供更多错误信息。" : engineLog
                        let engineName = self.renderEngine.title
                        details = "错误代码：OUTPUT_FILE_MISSING（\(engineName)，进程退出码 \(process.terminationStatus)，退出原因：\(self.terminationReasonText(process.terminationReason))）。渲染进程没有生成输出文件。\n\(engineDetails)"
                    } else if let admMetadataIssue {
                        details = "错误代码：ADM_METADATA_INCOMPLETE（\(admMetadataIssue)）。渲染进程退出码 \(process.terminationStatus)，退出原因：\(self.terminationReasonText(process.terminationReason))。已丢弃未完成文件。"
                    } else if self.renderEngine == .openJOC, let openJOCValidationIssue {
                        details = "错误代码：OPENJOC_ADM_INVALID（OpenJOC validate-adm 未通过：\(openJOCValidationIssue)）。已丢弃未通过结构校验的文件。"
                    } else if !outputIsComplete {
                        let attempts = (self.activeAttemptNotes + [attemptSummary]).joined(separator: "；")
                        details = String(format: "错误代码：OUTPUT_DURATION_MISMATCH（进程退出码 %d，退出原因：%@）。输出约 %.1f 秒，源音频为 %@。尝试记录：%@。已丢弃不完整文件。", process.terminationStatus, self.terminationReasonText(process.terminationReason), actualSeconds, validationSourceDuration, attempts)
                    } else {
                        let engineDetails = engineLog.isEmpty ? "引擎未提供更多错误信息。" : engineLog
                        details = "错误代码：RENDER_PROCESS_EXIT_\(process.terminationStatus)（退出原因：\(self.terminationReasonText(process.terminationReason))）。\n\(engineDetails)"
                    }
                    self.updateQueueStatus(for: inputURL, to: "渲染失败")
                    self.phase = .preparing
                    self.finishBatchItem(success: false, details: details)
                }
                }
            }
        }
        do {
            try task.run()
            phase = .rendering
            status = engine == .dolbyAC4IMS ? "MacindecodeAC4 正在解码 2.0…"
                : engine == .openJOC ? "OpenJOC 正在读取并解析 JOC/OAMD…" : "正在渲染 \(inputURL.lastPathComponent)…"
            if isSpecADM { status = "Dolby 正在重构对象 PCM 和 ADM BWF…" }
            if isAC4ADM { status = "MacindecodeAC4 正在解码对象 PCM 和 ADM BWF…" }
            if engine == .openJOC {
                openJOCProgressStart = Date()
                openJOCLastLog = Date.distantPast
                startOpenJOCProgress(jobID: jobID)
            }
        } catch {
            try? imsPCMHandle?.close()
            if let imsRawPCMURL { try? FileManager.default.removeItem(at: imsRawPCMURL) }
            process = nil
            if FileManager.default.fileExists(atPath: stagedOutputURL.path) {
                removeStagedOutput(at: stagedOutputURL)
            }
            if let activeEngineWorkingDirectory {
                try? FileManager.default.removeItem(at: activeEngineWorkingDirectory)
            }
            self.activeEngineWorkingDirectory = nil
            activeOutputURL = nil
            phase = .preparing
            updateQueueStatus(for: inputURL, to: "启动失败")
            let launchLog = outputLog.isEmpty ? "引擎未提供更多错误信息。" : outputLog
            finishBatchItem(success: false, details: "无法启动渲染程序：\(error.localizedDescription)\n\(launchLog)")
        }
    }

    private func startOpenJOCProgress(jobID: UUID) {
        Task { @MainActor in
            while self.activeJobID == jobID, self.process != nil, self.isBatchRendering {
                try? await Task.sleep(for: .milliseconds(400))
                guard self.activeJobID == jobID, self.process != nil, self.isBatchRendering else { return }
                let elapsed = Date().timeIntervalSince(self.openJOCProgressStart)
                let bytes = self.openJOCPartialOutputBytes()
                let outputFraction = self.openJOCExpectedOutputBytes > 0
                    ? min(0.90, Double(bytes) / Double(self.openJOCExpectedOutputBytes) * 0.90)
                    : 0
                let itemFraction = min(0.95, 0.05 + outputFraction)
                self.setPassProgress(itemFraction)
                let target = self.renderOutputMode == .admBWFAtmos ? "ADM BWF" : self.renderLayout.name
                let stage = bytes > 0 ? "写入 PCM" : "解析输入"
                let now = Date()
                if now.timeIntervalSince(self.openJOCLastLog) >= 2 {
                    self.openJOCLastLog = now
                    let mb = Double(bytes) / 1_048_576.0
                    let percent = Int(itemFraction * 100)
                    self.appendLog(String(format: "[%@] OpenJOC %@，临时文件 %.1f MB，估算进度 %d%%，已运行 %.0f 秒…\n", stage, target, mb, percent, elapsed))
                }
                self.status = "OpenJOC \(stage)：\(target)… \(Int(itemFraction * 100))%"
            }
        }
    }

    private func openJOCPartialOutputBytes() -> Int64 {
        guard let staged = activeOutputURL else { return 0 }
        let directory = staged.deletingLastPathComponent()
        let prefix = ".\(staged.deletingPathExtension().lastPathComponent)"
        let candidates = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return candidates.filter { $0.lastPathComponent.hasPrefix(prefix) && ($0.lastPathComponent.contains(".partial-") || $0.lastPathComponent.hasSuffix(".openjoc-partial")) }
            .compactMap { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) }
            .max() ?? 0
    }

    private func appendLog(_ addition: String, module: String = "Renderer", level: OutputLogLevel = .info) {
        logStore.append(addition, module: module, level: addition.hasPrefix("[失败]") ? .error : level)
        outputLog = logStore.text(minimum: minimumLogLevel)
    }

    /// Independently validate OpenJOC's ADM structure before publishing it.
    private nonisolated static func validateOpenJOCOutput(executable: URL, output: URL) -> String? {
        let validator = Process()
        let pipe = Pipe()
        validator.executableURL = executable
        validator.arguments = ["validate-adm", output.path]
        validator.standardOutput = pipe
        validator.standardError = pipe
        do {
            try validator.run()
            validator.waitUntilExit()
        } catch {
            return "无法启动 OpenJOC ADM 验证：\(error.localizedDescription)"
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let diagnostics = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard validator.terminationStatus == 0 else {
            return diagnostics.isEmpty ? "OpenJOC validate-adm 退出码 \(validator.terminationStatus)" : diagnostics
        }
        return nil
    }

    private func terminationReasonText(_ reason: Process.TerminationReason) -> String {
        switch reason {
        case .exit: "进程自行退出"
        case .uncaughtSignal: "被信号终止"
        @unknown default: "未知退出原因"
        }
    }

    func cancel() {
        process?.terminate()
        activeJobID = UUID()
        inspectionID = UUID()
        isBatchRendering = false
        if let transaction = itemTransactionDirectory { try? FileManager.default.removeItem(at: transaction) }
        itemTransactionDirectory = nil
        pendingOutputs = []
        itemPasses = []
        batchQueue = []
        process = nil
        if let activeOutputURL, FileManager.default.fileExists(atPath: activeOutputURL.path) {
            try? FileManager.default.removeItem(at: activeOutputURL)
        }
        if let activeEngineWorkingDirectory {
            try? FileManager.default.removeItem(at: activeEngineWorkingDirectory)
        }
        self.activeEngineWorkingDirectory = nil
        self.activeOutputURL = nil
        if let inputURL { updateQueueStatus(for: inputURL, to: "已取消") }
        phase = .idle
        progress = 0
        status = "已取消渲染。"
    }

    private func plannedOutputURL(for inputURL: URL, mode: RenderOutputMode, plan: DecodePlan? = nil) -> URL {
        let folder = outputLocation == .sourceFolder ? inputURL.deletingLastPathComponent() : (customOutputFolderURL ?? inputURL.deletingLastPathComponent())
        let plan = plan ?? activeDecodePlan
        let renderer = plan?.engine(for: mode) ?? engine(for: mode)
        let layout = plan?.layout ?? layout
        let suffix = mode == .speakerLayout ? "_\(layout.name)"
            : (renderer == .ac4AJOC ? "_AC4_AJOC_ADM" : (renderer == .dolbyJOC ? "_Dolby_ADM" : (renderer == .openJOC ? "_OpenJOC_ADM" : "_Atmos")))
        let ext = mode == .speakerLayout && renderer == .openJOC && !layout.hasStandardWaveMask && layout.name != "22.2" ? "caf" : "wav"
        let presentationSuffix = plan?.presentation.map { "_P\($0 + 1)" } ?? ""
        return folder.appendingPathComponent(inputURL.deletingPathExtension().lastPathComponent + presentationSuffix + suffix + "." + ext)
    }

    /// Includes every selected artifact, including the independent ADM pass.
    func plannedExportURLs(for inputURL: URL) -> [URL] {
        if usesDecodeProfiles, let item = queueItems.first(where: { $0.url == inputURL }) {
            return decodeJobs(for: item).flatMap { job in
                let plan = decodePlan(for: item, presentation: job.presentation)
                return plan.passes.flatMap { mode in
                    expectedOutputs(outputURL: plannedOutputURL(for: inputURL, mode: mode, plan: plan), inputURL: inputURL, mode: mode, plan: plan)
                }
            }
        }
        return configuredPasses.flatMap { mode in
            expectedOutputs(outputURL: plannedOutputURL(for: inputURL, mode: mode), inputURL: inputURL, mode: mode)
        }
    }

    private func expectedOutputs(outputURL: URL, inputURL: URL, mode: RenderOutputMode? = nil, plan: DecodePlan? = nil) -> [URL] {
        let outputMode = mode ?? renderOutputMode
        let plan = plan ?? activeDecodePlan
        let renderer = plan?.engine(for: outputMode) ?? engine(for: outputMode)
        if outputMode == .admBWFAtmos, renderer == .dolbyJOC {
            return [outputURL, rendererControlsSidecarURL(for: outputURL)]
        }
        guard outputMode == .speakerLayout else { return [outputURL] }
        if renderer == .dolbyAC4IMS || renderer == .ac4PCM { return [outputURL] }
        var urls: [URL] = []
        if plan?.multichannel ?? outputMultichannel { urls.append(outputURL) }
        let mono = RenderFileNaming.channelFiles(input: inputURL, layout: plan?.layout ?? layout)
        urls += (plan?.mono ?? selectedMonoIndices).map { outputURL.deletingLastPathComponent().appendingPathComponent(mono[$0].lastPathComponent) }
        return urls
    }

    /// Prepare all passes before publishing any artifact for this source file.
    private func finishOutputs(stagedURL: URL, outputURL: URL) throws {
        let engine = renderEngine
        if engine == .dolbyAC4IMS || engine == .ac4PCM {
            pendingOutputs.append((stagedURL, outputURL))
            return
        }
        if renderOutputMode == .admBWFAtmos {
            if engine == .cavernRenderer {
                try validateAudioSignal(at: stagedURL)
            }
            try? FileManager.default.removeItem(at: stagedURL.appendingPathExtension("report.json"))
            try? FileManager.default.removeItem(at: admReportURL(for: stagedURL))
            pendingOutputs.append((stagedURL, outputURL))
            if engine == .dolbyJOC {
                let stagedSidecar = rendererControlsSidecarURL(for: stagedURL)
                guard FileManager.default.fileExists(atPath: stagedSidecar.path) else {
                    throw NSError(domain: "SpatialAudioTools", code: 1, userInfo: [NSLocalizedDescriptionKey: "Dolby 兼容导出缺少 OAMD 控制 sidecar，已取消发布 ADM。"])
                }
                pendingOutputs.append((stagedSidecar, rendererControlsSidecarURL(for: outputURL)))
                appendLog("兼容 ADM 包含重构对象 PCM 和动态位置。原始 OAMD warp/trim 已另存；普通 ADM 渲染器不会自动应用这些控制。", module: "Export", level: .warning)
            }
            return
        }
        guard let transaction = itemTransactionDirectory else { throw CocoaError(.fileWriteUnknown) }
        let layout = renderLayout
        let outputMultichannel = activeDecodePlan?.multichannel ?? outputMultichannel
        let indices = activeDecodePlan?.mono ?? selectedMonoIndices
        let names = RenderFileNaming.channelFiles(input: inputURL ?? outputURL, layout: layout)
        let finalMonoURLs = indices.map { outputURL.deletingLastPathComponent().appendingPathComponent(names[$0].lastPathComponent) }
        let temporaryMonoURLs = finalMonoURLs.map { transaction.appendingPathComponent($0.lastPathComponent) }
        if !indices.isEmpty {
            appendLog("拆分声道：\(indices.map { layout.exportChannelNames[$0] }.joined(separator: "、"))", module: "Export")
            if engine == .openJOC {
                try Self.splitOpenJOCPCM(stagedURL, channels: layout.channels, indices: indices, outputs: temporaryMonoURLs)
            } else {
                // CBI's 7.1 WAV carries the standard mask and orders back
                // surrounds before side surrounds. File names use player order.
                let pcmIndices = selectedTrackIsTrueHDCBI && layout.name == "7.1"
                    ? indices.map { $0 < 4 ? $0 : $0 ^ 2 }
                    : indices
                try splitPCMWAV(stagedURL, channels: layout.channels, indices: pcmIndices, outputs: temporaryMonoURLs)
            }
        }
        if outputMultichannel { pendingOutputs.append((stagedURL, outputURL)) }
        pendingOutputs += zip(temporaryMonoURLs, finalMonoURLs).map { ($0, $1) }
        if !outputMultichannel { try FileManager.default.removeItem(at: stagedURL) }
    }

    private func commitPendingOutputs() throws {
        guard let transaction = itemTransactionDirectory else { throw CocoaError(.fileWriteUnknown) }
        // Recheck destinations after both render passes, protecting files created
        // by another application while a long export was running.
        if !batchReplacingExistingFiles,
           pendingOutputs.contains(where: { FileManager.default.fileExists(atPath: $0.destination.path) }) {
            throw CocoaError(.fileWriteFileExists)
        }
        var backups: [(backup: URL, destination: URL)] = []
        var committed: [URL] = []
        do {
            for operation in pendingOutputs where FileManager.default.fileExists(atPath: operation.destination.path) {
                let backup = transaction.appendingPathComponent("backup-\(UUID().uuidString)")
                try FileManager.default.moveItem(at: operation.destination, to: backup)
                backups.append((backup, operation.destination))
            }
            for operation in pendingOutputs {
                try FileManager.default.moveItem(at: operation.source, to: operation.destination)
                committed.append(operation.destination)
            }
        } catch {
            for destination in committed { try? FileManager.default.removeItem(at: destination) }
            for backup in backups { try? FileManager.default.moveItem(at: backup.backup, to: backup.destination) }
            throw error
        }
        for output in committed {
            let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            appendLog("已保存：\(output.path)（\(size) 字节）", module: "Export")
        }
    }

    private func admReportURL(for outputURL: URL) -> URL {
        outputURL.deletingPathExtension().appendingPathExtension("adm-report.json")
    }

    private func rendererControlsSidecarURL(for outputURL: URL) -> URL {
        outputURL.deletingPathExtension().appendingPathExtension("oamd-controls.json")
    }

    /// ADM BWF is only committed when its decoded PCM essence contains a
    /// measurable non-silent sample. Metadata-only or blank renders are rejected.
    private func validateAudioSignal(at url: URL) throws {
        let file = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
        let format = file.processingFormat
        guard file.length > 0, format.channelCount > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192),
              let channels = buffer.floatChannelData else {
            throw NSError(domain: "CavernizeSwift", code: 1001, userInfo: [NSLocalizedDescriptionKey: "错误代码：ADM_OUTPUT_NO_AUDIO_SIGNAL（ADM 输出没有可读取的音频采样）。已丢弃空白文件。"])
        }
        var peak: Float = 0
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 8192)
            let frames = Int(buffer.frameLength)
            if frames == 0 { break }
            for channel in 0..<Int(format.channelCount) {
                for frame in 0..<frames {
                    let sample = abs(channels[channel][frame])
                    if sample.isFinite, sample > peak { peak = sample }
                }
            }
            if peak > 0.000_000_1 { return }
        }
        throw NSError(domain: "CavernizeSwift", code: 1001, userInfo: [NSLocalizedDescriptionKey: "错误代码：ADM_OUTPUT_NO_AUDIO_SIGNAL（所有音频声道均为静音或接近静音）。已丢弃空白文件。"])
    }

    nonisolated static func wrapIMSFloatPCM(rawURL: URL, outputURL: URL) throws {
        let raw = try FileHandle(forReadingFrom: rawURL)
        defer { try? raw.close() }
        guard let streamHeader = try raw.read(upToCount: 8), streamHeader.count == 8 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        func read32(_ offset: Int) -> UInt32 {
            UInt32(streamHeader[offset]) | UInt32(streamHeader[offset + 1]) << 8
                | UInt32(streamHeader[offset + 2]) << 16 | UInt32(streamHeader[offset + 3]) << 24
        }
        let sampleRate = read32(0)
        let channels = read32(4)
        let fileSize = (try FileManager.default.attributesOfItem(atPath: rawURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        guard sampleRate == 48_000, channels == 2, fileSize >= 8 else { throw CocoaError(.fileReadCorruptFile) }
        let pcmSize = fileSize - 8
        guard pcmSize > 0, pcmSize.isMultiple(of: 8) else { throw CocoaError(.fileReadCorruptFile) }

        var header = Data()
        func ascii(_ value: String) { header.append(contentsOf: value.utf8) }
        func append16(_ value: UInt16) {
            header.append(UInt8(value & 0xff)); header.append(UInt8(value >> 8))
        }
        func append32(_ value: UInt32) {
            for shift in stride(from: 0, to: 32, by: 8) { header.append(UInt8((value >> shift) & 0xff)) }
        }
        func append64(_ value: UInt64) {
            for shift in stride(from: 0, to: 64, by: 8) { header.append(UInt8((value >> shift) & 0xff)) }
        }
        if pcmSize <= UInt64(UInt32.max) - 36 {
            ascii("RIFF"); append32(UInt32(36 + pcmSize)); ascii("WAVE")
        } else {
            ascii("RF64"); append32(UInt32.max); ascii("WAVE")
            ascii("ds64"); append32(28)
            append64(72 + pcmSize); append64(pcmSize); append64(pcmSize / 8); append32(0)
        }
        ascii("fmt "); append32(16); append16(3); append16(2)
        append32(sampleRate); append32(sampleRate * 8); append16(8); append16(32)
        ascii("data"); append32(pcmSize <= UInt64(UInt32.max) ? UInt32(pcmSize) : UInt32.max)

        guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: outputURL)
        defer { try? output.close() }
        try output.write(contentsOf: header)
        var remaining = pcmSize
        while remaining > 0 {
            let block = try raw.read(upToCount: Int(min(remaining, 1_048_576))) ?? Data()
            guard !block.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            try output.write(contentsOf: block)
            remaining -= UInt64(block.count)
        }
    }

    private nonisolated static func validateSpeakerOutput(at url: URL, channels: Int, duration: Double) -> String? {
        do {
            let file = try AVAudioFile(forReading: url)
            guard file.fileFormat.channelCount == channels, file.length > 0,
                  file.fileFormat.sampleRate == 48_000 else {
                return "输出声道数、采样率或采样数不符合所选布局"
            }
            let actual = Double(file.length) / file.fileFormat.sampleRate
            if duration > 0, abs(actual - duration) > 1 {
                return String(format: "输出时长 %.2f 秒，输入时长 %.2f 秒", actual, duration)
            }
            return nil
        } catch { return "无法读取扬声器 PCM：\(error.localizedDescription)" }
    }

    private nonisolated static func validateADMPCM(at url: URL, duration: Double) -> String? {
        do {
            guard let input = try ADMBWFInput(url: url), let axml = input.chunks["axml"],
                  let chna = input.chunks["chna"], axml.size <= 512 * 1024 * 1024 else {
                return "缺少 ADM 对象及声道绑定数据"
            }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            try handle.seek(toOffset: axml.offset)
            let timeline = try ADMObjectTimeline.read(data: handle.read(upToCount: Int(axml.size)) ?? Data(), includingSpeakers: true)
            let file = try AVAudioFile(forReading: url)
            try handle.seek(toOffset: chna.offset)
            let countBytes = try handle.read(upToCount: 2) ?? Data()
            guard countBytes.count == 2, !timeline.tracks.isEmpty,
                  Int(countBytes[0]) | Int(countBytes[1]) << 8 == Int(file.fileFormat.channelCount),
                  file.length > 0, file.fileFormat.sampleRate > 0 else {
                return "ADM 声道数量与 PCM 不匹配或没有音频采样"
            }
            let seconds = Double(file.length) / file.fileFormat.sampleRate
            if duration > 0 && abs(seconds - duration) > 0.1 {
                return String(format: "ADM 输出 %.3f 秒，源音频 %.3f 秒", seconds, duration)
            }
            if abs(timeline.availableUntil - seconds) > 0.1 { return "ADM 位置时间线与 PCM 时长不匹配" }
            return nil
        } catch { return "无法读取 ADM BWF：\(error.localizedDescription)" }
    }

    /// Read WAV/RF64 or CAF in bounded blocks, preserving OpenJOC's float32
    /// samples and canonical channel order in the named mono WAV files.
    private nonisolated static func splitOpenJOCPCM(_ source: URL, channels: Int, indices: [Int], outputs: [URL]) throws {
        let input = try AVAudioFile(forReading: source, commonFormat: .pcmFormatFloat32, interleaved: false)
        guard input.processingFormat.channelCount == channels, outputs.count == indices.count,
              indices.allSatisfy({ (0..<channels).contains($0) }),
              input.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
        guard input.length <= (Int64(UInt32.max) - 4096) / 4 else {
            throw NSError(domain: "CavernizeSwift", code: 1002, userInfo: [NSLocalizedDescriptionKey:
                "单声道 WAV 将超过 4 GiB，请仅选择多声道输出。"])
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: input.processingFormat.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false
        ]
        let writers = try outputs.map {
            try AVAudioFile(forWriting: $0, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 8192),
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                            sampleRate: input.processingFormat.sampleRate,
                                            channels: 1, interleaved: false),
              let mono = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: 8192) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var copied: AVAudioFramePosition = 0
        while copied < input.length {
            try input.read(into: buffer, frameCount: 8192)
            guard buffer.frameLength > 0, let planes = buffer.floatChannelData,
                  let destination = mono.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
            mono.frameLength = buffer.frameLength
            for (writer, channel) in zip(writers, indices) {
                destination.update(from: planes[channel], count: Int(buffer.frameLength))
                try writer.write(from: mono)
            }
            copied += AVAudioFramePosition(buffer.frameLength)
        }
        guard copied == input.length else { throw CocoaError(.fileReadCorruptFile) }
    }

    /// 拆分多声道 WAV 为单声道 WAV，**保留源位深与格式**。
    ///
    /// 支持标准 PCM（format=1）与 Extensible（format=0xFFFE，Dolby 内核输出）
    /// 两种 WAV 头。位深 16 / 24 / 32 位均按原样逐样本拷贝，不做截断：
    ///   - Dolby 内核输出 S32LE（32bit）→ 单声道文件也是 32bit
    ///   - Cavern 输出 Int24（24bit）→ 单声道文件也是 24bit
    /// 32bit 输入若源为 IEEE float（subformat=3）会输出 32bit float WAV。
    private func splitPCMWAV(_ source: URL, channels: Int, indices: [Int], outputs: [URL]) throws {
        let data = try Data(contentsOf: source, options: .mappedIfSafe)
        guard data.count >= 44, channels > 0, outputs.count == indices.count,
              indices.allSatisfy({ (0..<channels).contains($0) }) else { throw CocoaError(.fileReadCorruptFile) }
        func u32(_ offset: Int) -> UInt32 { data[offset..<(offset + 4)].enumerated().reduce(0) { $0 | UInt32($1.element) << (8 * $1.offset) } }
        func u16(_ offset: Int) -> UInt16 { UInt16(data[offset]) | UInt16(data[offset + 1]) << 8 }
        guard String(data: data[0..<4], encoding: .ascii) == "RIFF", String(data: data[8..<12], encoding: .ascii) == "WAVE" else { throw CocoaError(.fileReadCorruptFile) }
        var fmtOffset: Int?, audioOffset: Int?, audioSize = 0
        var cursor = 12
        while cursor + 8 <= data.count {
            let id = String(bytes: data[cursor..<(cursor + 4)], encoding: .ascii) ?? ""
            let size = Int(u32(cursor + 4))
            let body = cursor + 8
            if id == "fmt " { fmtOffset = body }
            if id == "data" { audioOffset = body; audioSize = min(size, data.count - body); break }
            cursor = body + size + (size & 1)
        }
        guard let fmtOffset, let audioOffset, audioSize > 0 else { throw CocoaError(.fileReadCorruptFile) }
        let format = u16(fmtOffset)
        let ch = u16(fmtOffset + 2)
        let sampleRate = u32(fmtOffset + 4)
        let bits = u16(fmtOffset + 14)
        guard format == 1 || format == 0xFFFE, ch == channels else { throw CocoaError(.fileReadCorruptFile) }
        guard bits == 16 || bits == 24 || bits == 32 else { throw CocoaError(.fileReadCorruptFile) }

        // Extensible 头里 subformat GUID 前 4 字节判定是否为 IEEE float（3 = PCM 整数，1 = float）。
        var isFloat = false
        if format == 0xFFFE, fmtOffset + 24 <= data.count {
            isFloat = u32(fmtOffset + 24) == 3
        }

        let bytesPerSample = Int(bits / 8)
        let bytesPerFrame = Int(ch) * bytesPerSample
        let frameCount = audioSize / bytesPerFrame
        try FileManager.default.createDirectory(at: outputs[0].deletingLastPathComponent(), withIntermediateDirectories: true)

        for (output, channel) in zip(outputs, indices) {
            var pcm = Data(capacity: frameCount * bytesPerSample)
            for frame in 0..<frameCount {
                let start = audioOffset + frame * bytesPerFrame + channel * bytesPerSample
                pcm.append(data[start..<(start + bytesPerSample)])
            }
            var wav = Data()
            func appendASCII(_ text: String) { wav.append(contentsOf: text.utf8) }
            func append16(_ value: UInt16) { wav.append(UInt8(value & 0xff)); wav.append(UInt8(value >> 8)) }
            func append32(_ value: UInt32) { for i in 0..<4 { wav.append(UInt8((value >> (8 * i)) & 0xff)) } }
            let blockAlign = UInt16(bytesPerSample)
            let byteRate = sampleRate * UInt32(bytesPerSample)
            appendASCII("RIFF"); append32(UInt32(36 + pcm.count)); appendASCII("WAVEfmt "); append32(16)
            // 单声道不需要 channel mask，统一写标准 PCM 头以获得最大 DAW 兼容性。
            append16(isFloat ? 3 : 1); append16(1); append32(sampleRate)
            append32(byteRate); append16(blockAlign); append16(UInt16(bits))
            appendASCII("data"); append32(UInt32(pcm.count)); wav.append(pcm)
            try wav.write(to: output, options: .atomic)
        }
    }

    private func stagingURL(for outputURL: URL) -> URL {
        let name = outputURL.deletingPathExtension().lastPathComponent
        return outputURL.deletingLastPathComponent()
            .appendingPathComponent(".\(name).\(UUID().uuidString).rendering")
            .appendingPathExtension(outputURL.pathExtension.isEmpty ? "wav" : outputURL.pathExtension)
    }

    private func removeStagedOutput(at url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.appendingPathExtension("report.json"))
        try? FileManager.default.removeItem(at: admReportURL(for: url))
        try? FileManager.default.removeItem(at: rendererControlsSidecarURL(for: url))
    }

    private nonisolated static func timeString(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds > 0 else { return "时长未知" }
        let value = Int(seconds)
        return String(format: "%d:%02d", value / 60, value % 60)
    }

    private nonisolated static func fourCC(_ value: FourCharCode) -> String {
        let bytes = [24, 16, 8, 0].map { UInt8((value >> $0) & 0xFF) }
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .controlCharacters) ?? "Audio"
    }

    private nonisolated static func codecName(_ code: String) -> String {
        switch code {
        case "ec-3": return "E-AC-3 JOC"
        case "ac-3": return "AC-3"
        case "lpcm": return "PCM"
        default: return code.isEmpty ? "音频" : code
        }
    }

    nonisolated static func audioArtwork(for url: URL) async -> Data? {
        let asset = AVURLAsset(url: url)
        guard let metadata = try? await asset.load(.commonMetadata) else { return nil }
        guard let artwork = metadata.first(where: { $0.commonKey == .commonKeyArtwork }) else { return nil }
        return try? await artwork.load(.dataValue)
    }
}

/// Codec identity comes from the stream header, independently of current rendering support.
struct QueueAudioInspection: Sendable {
    let codec: String
    let duration: Double
    let skipReason: String?
    let tracks: [AudioTrackSummary]
    let sampleRate: Int
    let preferredTrack: Int
    let ac4MinimalCompatibilityLevel: Int?
    let ac4PresentationLevels: [Int?]
    var ac4PresentationLayouts: [String?] = []
    var ac4PresentationLabels: [Int: String] = [:]

    static let unreadable = Self(codec: "编码未知", duration: 0, skipReason: "无法读取音轨信息",
                                 tracks: [], sampleRate: 0, preferredTrack: 0,
                                 ac4MinimalCompatibilityLevel: nil, ac4PresentationLevels: [])

    private struct Probe: Decodable {
        struct Stream: Decodable {
            let codec_name: String?
            let profile: String?
            let channels: Int?
            let sample_rate: String?
            let duration: String?

            func title(ac4Level: Int?) -> String {
                switch codec_name ?? "" {
                case "eac3": return profile?.lowercased().contains("atmos") == true ? "E-AC-3 JOC" : "E-AC-3"
                case "truehd": return TrueHDInput.formatTitle(profile: profile)
                case "ac4":
                    return AC4PresentationRoute(minimalCompatibilityLevel: ac4Level).formatTitle
                case "ac3": return "AC-3"
                case "aac": return "AAC"
                case "flac": return "FLAC"
                case "mp3": return "MP3"
                case "alac": return "ALAC"
                case let name where name.hasPrefix("pcm_"): return "PCM"
                case "": return "编码未知"
                default: return codec_name!.uppercased()
                }
            }
        }
        struct Format: Decodable { let duration: String? }
        let streams: [Stream]?
        let format: Format?
    }

    static func inspect(_ url: URL, executable: URL?, acceptsDolbyDigital: Bool = false) async -> Self {
        await Task.detached(priority: .userInitiated) {
            let rawAC4 = url.pathExtension.lowercased() == "ac4"
            let rawInspection = rawAC4 ? inspectAC4(url) : (presentations: [], duration: nil, layouts: [], labels: [:])
            let rawPresentations = rawInspection.presentations
            func rawFallback() -> Self {
                guard !rawPresentations.isEmpty else { return .unreadable }
                let level = rawPresentations.first ?? nil
                let route = AC4PresentationRoute(minimalCompatibilityLevel: level)
                return Self(codec: route.formatTitle, duration: rawInspection.duration ?? 0,
                            skipReason: (acceptsDolbyDigital && rawPresentations.count > 1) || route.supportsAJOCAudio || route == .immersiveStereo || (acceptsDolbyDigital && route == .channelBased)
                                ? nil : "已识别 AC-4，当前呈现尚未接入队列导出。",
                            tracks: [AudioTrackSummary(index: 0, channels: 0, codec: route.formatTitle)],
                            sampleRate: 0, preferredTrack: 0,
                            ac4MinimalCompatibilityLevel: level, ac4PresentationLevels: rawPresentations,
                            ac4PresentationLayouts: rawInspection.layouts,
                            ac4PresentationLabels: rawInspection.labels)
            }

            guard let executable, FileManager.default.isExecutableFile(atPath: executable.path) else { return rawFallback() }
            let process = Process()
            let pipe = Pipe()
            process.executableURL = executable
            process.arguments = ["-v", "error", "-select_streams", "a", "-show_entries",
                                 "stream=codec_name,profile,channels,sample_rate,duration:format=duration", "-of", "json"]
                + TrueHDInput.rawDemuxerArguments(for: url) + [url.path]
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
                let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
                defer { timeout.cancel() }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                guard process.terminationStatus == 0,
                      let probe = try? JSONDecoder().decode(Probe.self, from: data) else { return rawFallback() }
                let streams = probe.streams ?? []
                if rawAC4 && !streams.contains(where: { $0.codec_name == "ac4" }) { return rawFallback() }
                let preferred = streams.firstIndex { $0.codec_name == "eac3" }
                    ?? streams.firstIndex { $0.codec_name == "truehd" }
                    ?? (acceptsDolbyDigital ? streams.firstIndex { $0.codec_name == "ac3" } : nil)
                let track = streams.isEmpty ? nil : streams[preferred ?? 0]
                let ac4Inspection = rawAC4 ? rawInspection
                    : streams.contains(where: { $0.codec_name == "ac4" }) ? inspectAC4(url) : (presentations: [], duration: nil, layouts: [], labels: [:])
                let ac4Presentations = ac4Inspection.presentations
                let ac4Level = ac4Presentations.first ?? nil
                let metadataDurations = [track?.duration, probe.format?.duration]
                let validDurations = metadataDurations.compactMap { value in
                    Double(value ?? "")
                }
                var seconds = validDurations.first { $0.isFinite && $0 > 0 } ?? 0
                if seconds == 0 {
                    switch track?.codec_name {
                    case "ac4":
                        seconds = ac4Inspection.duration ?? 0
                    case "truehd", "mlp":
                        seconds = TrueHDInput.rawDuration(url)
                            ?? decodedDuration(url, track: preferred ?? 0, probe: executable)
                            ?? 0
                    default:
                        break
                    }
                }
                let summaries = streams.enumerated().map { index, stream in
                    let title = stream.title(ac4Level: ac4Level)
                    let cbi = title == TrueHDInput.atmosFormat &&
                        TrueHDInput.isCBI(url, track: index, resources: Bundle.main.resourceURL)
                    return AudioTrackSummary(index: index, channels: stream.channels ?? 0,
                                             codec: cbi ? TrueHDInput.cbiFormat : title)
                }
                var seen: Set<String> = []
                let codec = summaries.map(\.codec).filter { seen.insert($0).inserted }.joined(separator: " / ")
                let route = AC4PresentationRoute(minimalCompatibilityLevel: ac4Level)
                let isAJOC = route.supportsAJOCAudio
                let isIMS = route == .immersiveStereo
                return Self(codec: codec.isEmpty ? "无音频" : codec,
                            duration: seconds.isFinite && seconds > 0 ? seconds : 0,
                            skipReason: preferred != nil || (acceptsDolbyDigital && ac4Presentations.count > 1) || isAJOC || isIMS || (acceptsDolbyDigital && route == .channelBased) ? nil : streams.isEmpty ? "未发现音轨"
                                : ac4Level == 1 || ac4Level == 2 ? "AC-4 声道型（当前未接入此解码路线）"
                                : streams.contains(where: { $0.codec_name == "ac4" }) ? "AC-4 呈现未识别；无法安全选择 A-JOC 解码路线"
                                : "\(codec)（非杜比全景声音频）",
                            tracks: summaries, sampleRate: Int(track?.sample_rate ?? "") ?? 0,
                            preferredTrack: preferred ?? 0,
                            ac4MinimalCompatibilityLevel: preferred == nil ? ac4Level : nil,
                            ac4PresentationLevels: ac4Presentations, ac4PresentationLayouts: ac4Inspection.layouts,
                            ac4PresentationLabels: ac4Inspection.labels)
            } catch { return rawFallback() }
        }.value
    }

    private static func decodedDuration(_ url: URL, track: Int, probe: URL) -> Double? {
        let executable = probe.deletingLastPathComponent().appendingPathComponent("ffmpeg")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        let process = Process(), pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["-v", "error", "-nostdin", "-nostats", "-progress", "pipe:1"]
            + TrueHDInput.rawDemuxerArguments(for: url)
            + ["-i", url.path, "-map", "0:a:\(track)", "-af", "asetpts=N/SR/TB", "-f", "null", "-"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: timeout)
            defer { timeout.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else { return nil }
            let key = "out_time_us="
            guard let line = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
                .last(where: { $0.hasPrefix(key) }),
                  let micros = Double(line.dropFirst(key.count)), micros.isFinite, micros > 0 else { return nil }
            return micros / 1_000_000
        } catch { return nil }
    }

    private static func inspectAC4(_ url: URL) -> (presentations: [Int?], duration: Double?, layouts: [String?], labels: [Int: String]) {
        func presentationLabels(_ levels: [Int?], entries: [[String: Any]]) -> [Int: String] {
            guard levels.count > 1 else { return [:] }
            let metadata = PlaybackMetadataReader.mediaInfoPresentations(url)
            var names: [Int: String] = [:]
            for index in levels.indices {
                let entry = entries.indices.contains(index) ? entries[index] : [:]
                let code = (entry["language"] as? [String: Any])?["value"] as? String
                let language = PlaybackMetadataReader.languageName(code)
                    ?? PlaybackMetadataReader.languageName(metadata[index]?.language) ?? "未知语言"
                let format = metadata[index]?.format ?? ""
                names[index] = format.isEmpty ? language : "\(language) ( \(format) )"
            }
            return names
        }
        func fallback() -> (presentations: [Int?], duration: Double?, layouts: [String?], labels: [Int: String]) {
            let catalogue = inspectAC4Catalogue(url)
            return (catalogue.presentations, catalogue.duration, catalogue.layouts,
                    presentationLabels(catalogue.presentations, entries: []))
        }
        guard let executable = Bundle.main.resourceURL?.appendingPathComponent("MacinDecodeAC4/macinac4"),
              FileManager.default.isExecutableFile(atPath: executable.path) else { return fallback() }
        let process = Process(), pipe = Pipe()
        process.executableURL = executable
        process.arguments = ["inspect", "--format", "json", url.path]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            defer { timeout.cancel() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = root["result"] as? [String: Any],
                  let inspection = result["inspectResult"] as? [String: Any],
                  let presentations = inspection["presentations"] as? [[String: Any]] else { return fallback() }
            let levels = presentations.map { presentation -> Int? in
                guard let compatibility = presentation["minimal_compatibility_level"] as? [String: Any],
                      compatibility["status"] as? String == "present" else { return nil }
                return compatibility["value"] as? Int
            }
            let source = inspection["source"] as? [String: Any]
            let field = source?["duration"] as? [String: Any]
            let seconds = field?["value"] as? Double
            let layouts = presentations.map { entry -> String? in
                let summary = (entry["summary"] as? [String: Any])?["value"] as? String
                return supportedAC4Layout(summary?.split(separator: " ").first.map(String.init))
            }
            if zip(levels, layouts).contains(where: { ($0.0 == 1 || $0.0 == 2) && $0.1 == nil }) {
                let catalogue = inspectAC4Catalogue(url)
                if catalogue.presentations == levels {
                    return (levels, seconds ?? catalogue.duration,
                            zip(layouts, catalogue.layouts).map { $0 ?? $1 }, presentationLabels(levels, entries: presentations))
                }
            }
            return (levels, seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }, layouts, presentationLabels(levels, entries: presentations))
        } catch { return fallback() }
    }

    static func inspectAC4Catalogue(_ url: URL, resources: URL? = Bundle.main.resourceURL) -> (presentations: [Int?], duration: Double?, layouts: [String?]) {
        guard let resources else { return ([], nil, []) }
        let runtime = resources.appendingPathComponent("SpecAC4")
        let executable = resources.appendingPathComponent("ADMOptimizer/run-python")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return ([], nil, []) }
        let task = Process(), output = Pipe()
        task.executableURL = executable
        task.arguments = [runtime.appendingPathComponent("specac4.py").path, "presentations", url.path]
        var environment = ProcessInfo.processInfo.environment
        environment["SPECAC4_FORGE"] = runtime.appendingPathComponent("forge").path
        task.environment = environment
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
            defer { timeout.cancel() }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = root["presentations"] as? [[String: Any]] else { return ([], nil, []) }
            let ordered = entries.sorted { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }
            let levels = ordered.map { $0["md_compat"] as? Int }
            let layouts = ordered.map { entry -> String? in
                guard let channels = entry["channels"] as? [String] else { return nil }
                return ["2.0", "5.1", "7.1", "5.1.2", "7.1.2", "5.1.4", "7.1.4"].first { name in
                    guard let layout = RenderLayout.supported.first(where: { $0.name == name }) else { return false }
                    // Native AC-4 surround labels (Ls/Rs) can differ from export labels (Lrs/Rrs).
                    guard layout.channels == channels.count else { return false }
                    let source = Set(channels)
                    return source == Set(layout.channelNames) || source == Set(layout.exportChannelNames)
                }
            }
            return (levels, root["coded_duration_seconds"] as? Double, layouts)
        } catch { return ([], nil, []) }
    }


    private static func supportedAC4Layout(_ name: String?) -> String? {
        guard let name, ["2.0", "5.1", "7.1", "5.1.2", "7.1.2", "5.1.4", "7.1.4"].contains(name),
              RenderLayout.supported.contains(where: { $0.name == name }) else { return nil }
        return name
    }

}

@MainActor
final class WindowState: ObservableObject {
    @Published var isDropTargeted = false
}

private enum ADMOutputValidator {
    private struct Chunk {
        let id: String
        let start: UInt64
        let end: UInt64
        let size: UInt64
    }

    static func normalizeRIFFChunkPadding(at url: URL) throws {
        guard let handle = try? FileHandle(forUpdating: url) else {
            throw NSError(domain: "CavernizeSwift", code: 1002, userInfo: [NSLocalizedDescriptionKey: "无法规范化 ADM WAV 数据块"])
        }
        defer { try? handle.close() }
        var fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 12,
              let header = read(handle, offset: 0, count: 12),
              let container = String(data: header.prefix(4), encoding: .ascii),
              ["RIFF", "RF64", "BW64"].contains(container),
              String(data: header.suffix(4), encoding: .ascii) == "WAVE" else { return }

        var offset: UInt64 = 12
        var ds64DataSize: UInt64?
        var ds64RiffSize: UInt64?
        var chunks: [Chunk] = []
        for _ in 0..<128 where offset + 8 <= fileSize {
            var parsedChunk = readChunk(handle, at: offset, fileSize: fileSize, ds64DataSize: ds64DataSize)
            if parsedChunk == nil, offset > 12,
               let recoveredOffset = (offset - 1...offset + 1).first(where: {
                   readChunk(handle, at: $0, fileSize: fileSize, ds64DataSize: ds64DataSize) != nil
               }) {
                offset = recoveredOffset
                parsedChunk = readChunk(handle, at: recoveredOffset, fileSize: fileSize, ds64DataSize: ds64DataSize)
            }
            guard let chunk = parsedChunk else { break }
            chunks.append(chunk)
            if chunk.id == "ds64", chunk.size >= 28,
               let ds64 = read(handle, offset: chunk.start + 8, count: 28) {
                ds64RiffSize = littleEndian64(ds64, at: 0)
                ds64DataSize = littleEndian64(ds64, at: 8)
            }
            guard chunk.end < fileSize else { break }
            let candidates = [chunk.end, chunk.end + 1]
            guard let next = candidates.first(where: {
                readChunk(handle, at: $0, fileSize: fileSize, ds64DataSize: ds64DataSize) != nil
            }) else { break }
            offset = next
        }

        guard chunks.contains(where: { $0.id == "data" }),
              chunks.contains(where: { $0.id == "axml" }),
              chunks.contains(where: { $0.id == "chna" }),
              chunks.contains(where: { $0.id == "dbmd" }) else { return }

        var adjustments: [(offset: UInt64, amount: Int)] = []
        for index in 0..<(chunks.count - 1) {
            let current = chunks[index]
            let next = chunks[index + 1]
            guard next.start >= current.end else { continue }
            let actualGap = next.start - current.end
            guard actualGap <= 1 else { continue }
            let expectedGap = Int(current.size & 1)
            let delta = expectedGap - Int(actualGap)
            if delta != 0 { adjustments.append((current.end, delta)) }
        }

        var totalDelta = 0
        for adjustment in adjustments.reversed() {
            if adjustment.amount > 0 {
                try insertZeroBytes(adjustment.amount, at: adjustment.offset, fileSize: fileSize, in: handle)
            } else {
                try removeBytes(-adjustment.amount, at: adjustment.offset, fileSize: fileSize, in: handle)
            }
            fileSize = UInt64(Int64(fileSize) + Int64(adjustment.amount))
            totalDelta += adjustment.amount
        }
        guard totalDelta != 0 else { return }

        if container == "RIFF" {
            guard let riffSizeData = read(handle, offset: 4, count: 4) else { return }
            let previous = Int64(littleEndian32(riffSizeData, at: 0))
            try writeLittleEndian(UInt64(max(0, previous + Int64(totalDelta))), at: 4, in: handle)
        } else if let ds64RiffSize {
            try writeLittleEndian(UInt64(max(0, Int64(ds64RiffSize) + Int64(totalDelta))), at: 20, in: handle)
        }
    }

    static func validationIssue(at url: URL, requiresDolbyMetadata: Bool = true) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "无法打开 ADM 临时输出文件" }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        guard fileSize >= 12,
              let header = read(handle, offset: 0, count: 12),
              let container = String(data: header.prefix(4), encoding: .ascii),
              ["RIFF", "RF64", "BW64"].contains(container),
              String(data: header.suffix(4), encoding: .ascii) == "WAVE" else {
            return "WAV/BW64 文件头不完整"
        }

        var offset: UInt64 = 12
        var ds64DataSize: UInt64?
        var axml: Data?
        var chna: Data?
        var dbmd: Data?
        while offset + 8 <= fileSize {
            guard var chunkHeader = read(handle, offset: offset, count: 8),
                  var chunkID = String(data: chunkHeader.prefix(4), encoding: .ascii) else {
                return "ADM 数据块头不完整"
            }
            if !isKnownChunk(chunkID) {
                // Some existing renderer outputs differ by one byte in RIFF
                // padding around odd-sized chunks. Recover only when the
                // adjacent location contains a known, length-valid chunk.
                let candidates = [offset > 12 ? offset - 1 : offset, offset + 1]
                if let recovered = candidates.first(where: { candidate in
                    guard candidate != offset,
                          let header = read(handle, offset: candidate, count: 8),
                          let id = String(data: header.prefix(4), encoding: .ascii),
                          isKnownChunk(id) else { return false }
                    let length = UInt64(littleEndian32(header, at: 4))
                    if length == UInt64(UInt32.max), id == "data", let ds64DataSize {
                        return candidate + 8 <= fileSize && ds64DataSize <= fileSize - (candidate + 8)
                    }
                    return candidate + 8 <= fileSize && length <= fileSize - (candidate + 8)
                }), let recoveredHeader = read(handle, offset: recovered, count: 8),
                   let recoveredID = String(data: recoveredHeader.prefix(4), encoding: .ascii) {
                    offset = recovered
                    chunkHeader = recoveredHeader
                    chunkID = recoveredID
                } else {
                    return "无法定位 ADM 数据块（\(chunkID)）"
                }
            }
            var chunkSize = UInt64(littleEndian32(chunkHeader, at: 4))
            let payloadOffset = offset + 8
            if chunkID == "ds64", chunkSize >= 28,
               let ds64 = read(handle, offset: payloadOffset, count: 28) {
                ds64DataSize = littleEndian64(ds64, at: 8)
            }
            if chunkSize == UInt64(UInt32.max) {
                guard chunkID == "data", let ds64DataSize else { return "超大 WAV 的数据块长度信息缺失" }
                chunkSize = ds64DataSize
            }
            guard payloadOffset <= fileSize, chunkSize <= fileSize - payloadOffset else {
                return "\(chunkID) 数据块尚未完整写入"
            }
            switch chunkID {
            case "axml":
                guard chunkSize <= 512 * 1024 * 1024,
                      let bytes = read(handle, offset: payloadOffset, count: Int(chunkSize)) else {
                    return "ADM XML 数据块无法读取"
                }
                axml = bytes
            case "chna":
                guard chunkSize <= 64 * 1024 * 1024,
                      let bytes = read(handle, offset: payloadOffset, count: Int(chunkSize)) else {
                    return "声道分配数据块无法读取"
                }
                chna = bytes
            case "dbmd":
                guard chunkSize <= 64 * 1024 * 1024,
                      let bytes = read(handle, offset: payloadOffset, count: Int(chunkSize)) else {
                    return "Dolby 元数据数据块无法读取"
                }
                dbmd = bytes
            default:
                break
            }
            let paddedSize = chunkSize + (chunkSize & 1)
            guard paddedSize <= UInt64.max - payloadOffset else { return "WAV 数据块长度溢出" }
            let paddedOffset = payloadOffset + paddedSize
            let unpaddedOffset = payloadOffset + chunkSize
            let paddedID = readChunkID(at: paddedOffset, in: handle)
            let unpaddedID = readChunkID(at: unpaddedOffset, in: handle)
            if chunkSize & 1 == 1, chunkID == "data",
               paddedID.map(isKnownChunk) != true,
               unpaddedID.map(isKnownChunk) == true {
                // Cavern's ADM writer may append metadata immediately after an
                // odd byte-count PCM payload without a RIFF pad byte. Accept
                // that layout while still requiring all metadata chunks.
                offset = unpaddedOffset
            } else {
                offset = paddedOffset
            }
        }

        guard let axml else { return "缺少 ADM axml 数据块" }
        guard let chna, chna.count >= 4,
              littleEndian16(chna, at: 0) > 0,
              littleEndian16(chna, at: 0) == littleEndian16(chna, at: 2) else {
            return "ADM chna 声道分配数据块不完整"
        }
        if requiresDolbyMetadata {
            guard let dbmd, hasValidDolbyAtmosSegment(dbmd) else {
                return "缺少完整且校验通过的 Dolby Atmos dbmd 元数据"
            }
        }
        guard isCompleteADMXML(axml) else {
            return "ADM axml XML 不完整或缺少必要的 ADM 元素"
        }
        return nil
    }

    private static func isCompleteADMXML(_ data: Data) -> Bool {
        guard let xml = String(data: data, encoding: .utf8),
              xml.contains("<audioFormatExtended"),
              xml.contains("<audioProgramme"),
              xml.contains("<audioObject"),
              xml.contains("</ebuCoreMain>") else { return false }
        let pattern = #"<(/?)([A-Za-z_][A-Za-z0-9_.:-]*)(?:\s[^<>]*?)?(/?)>"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(xml.startIndex..., in: xml)
        let matches = expression.matches(in: xml, range: range)
        var stack: [String] = []
        var root: String?
        for match in matches {
            guard let nameRange = Range(match.range(at: 2), in: xml),
                  let slashRange = Range(match.range(at: 1), in: xml),
                  let selfCloseRange = Range(match.range(at: 3), in: xml) else { return false }
            let name = String(xml[nameRange])
            let isClosing = !xml[slashRange].isEmpty
            let isSelfClosing = !xml[selfCloseRange].isEmpty
            if isClosing {
                guard stack.popLast() == name else { return false }
            } else {
                if root == nil { root = name }
                if !isSelfClosing { stack.append(name) }
            }
        }
        return root == "ebuCoreMain" && stack.isEmpty
    }

    private static func hasValidDolbyAtmosSegment(_ data: Data) -> Bool {
        guard data.count >= 10 else { return false }
        var offset = 4
        var hasAtmosSegment = false
        while offset + 4 <= data.count {
            let segmentID = data[offset]
            let length = Int(littleEndian16(data, at: offset + 1))
            let bodyStart = offset + 3
            let checksumIndex = bodyStart + length
            guard length > 0, checksumIndex < data.count else { return false }
            var checksum = UInt32(length) + UInt32(data[checksumIndex])
            for byte in data[bodyStart..<checksumIndex] { checksum += UInt32(byte) }
            guard checksum & 0xFF == 0 else { return false }
            if segmentID == 9 { hasAtmosSegment = true }
            offset = checksumIndex + 1
        }
        // Cavern serializes a zero segment terminator plus one trailing zero
        // byte after the checksummed segments. Those bytes are part of the
        // valid dbmd payload and must not make the Atmos segment look absent.
        let trailingBytes = data[offset...]
        return hasAtmosSegment && trailingBytes.count <= 2 && trailingBytes.allSatisfy { $0 == 0 }
    }

    private static func read(_ handle: FileHandle, offset: UInt64, count: Int) -> Data? {
        guard count >= 0 else { return nil }
        do {
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else { return nil }
            return data
        } catch { return nil }
    }

    private static func readChunkID(at offset: UInt64, in handle: FileHandle) -> String? {
        guard let bytes = read(handle, offset: offset, count: 4) else { return nil }
        return String(data: bytes, encoding: .ascii)
    }

    private static func readChunk(_ handle: FileHandle, at offset: UInt64, fileSize: UInt64, ds64DataSize: UInt64?) -> Chunk? {
        guard offset + 8 <= fileSize,
              let header = read(handle, offset: offset, count: 8),
              let id = String(data: header.prefix(4), encoding: .ascii),
              isKnownChunk(id) else { return nil }
        var size = UInt64(littleEndian32(header, at: 4))
        if size == UInt64(UInt32.max) {
            guard id == "data", let ds64DataSize else { return nil }
            size = ds64DataSize
        }
        let payloadStart = offset + 8
        guard size <= fileSize - payloadStart else { return nil }
        return Chunk(id: id, start: offset, end: payloadStart + size, size: size)
    }

    private static func insertZeroBytes(_ count: Int, at offset: UInt64, fileSize: UInt64, in handle: FileHandle) throws {
        guard count > 0 else { return }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(repeating: 0, count: count))
        var cursor = fileSize
        while cursor > offset {
            let length = Int(min(UInt64(4 * 1024 * 1024), cursor - offset))
            let sourceOffset = cursor - UInt64(length)
            guard let bytes = read(handle, offset: sourceOffset, count: length) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try handle.seek(toOffset: sourceOffset + UInt64(count))
            try handle.write(contentsOf: bytes)
            cursor = sourceOffset
        }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: Data(repeating: 0, count: count))
    }

    private static func removeBytes(_ count: Int, at offset: UInt64, fileSize: UInt64, in handle: FileHandle) throws {
        guard count > 0, UInt64(count) <= fileSize - offset else { return }
        var sourceOffset = offset + UInt64(count)
        while sourceOffset < fileSize {
            let length = Int(min(UInt64(4 * 1024 * 1024), fileSize - sourceOffset))
            guard let bytes = read(handle, offset: sourceOffset, count: length) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try handle.seek(toOffset: sourceOffset - UInt64(count))
            try handle.write(contentsOf: bytes)
            sourceOffset += UInt64(length)
        }
        try handle.truncate(atOffset: fileSize - UInt64(count))
    }

    private static func writeLittleEndian(_ value: UInt64, at offset: UInt64, in handle: FileHandle) throws {
        var littleEndianValue = value.littleEndian
        let data = withUnsafeBytes(of: &littleEndianValue) { Data($0) }
        try handle.seek(toOffset: offset)
        try handle.write(contentsOf: data)
    }

    private static func isKnownChunk(_ id: String) -> Bool {
        ["axml", "chna", "dbmd", "data", "fmt ", "JUNK", "junk", "bext", "iXML", "ds64", "fact", "LIST"].contains(id)
    }

    private static func littleEndian16(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | UInt16(data[offset + 1]) << 8
    }

    private static func littleEndian32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8
            | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }

    private static func littleEndian64(_ data: Data, at offset: Int) -> UInt64 {
        UInt64(littleEndian32(data, at: offset)) | UInt64(littleEndian32(data, at: offset + 4)) << 32
    }
}
