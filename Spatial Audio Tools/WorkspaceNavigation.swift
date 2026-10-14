import Combine

enum WorkspacePage: String, CaseIterable, Identifiable {
    case dolbyPlayback
    case atmosRendering
    case raPlayback
    case decode360RA
    case decodeAudioVivid
    case admRendering

    var id: Self { self }

    var title: String {
        switch self {
        case .dolbyPlayback: "Dolby Atmos 播放器"
        case .decode360RA: "360RA 解码"
        case .raPlayback: "360RA 播放器"
        case .decodeAudioVivid: "Audio Vivid 解码"
        case .atmosRendering: "Dolby Atmos 解码"
        case .admRendering: "ADM BWF 渲染"
        }
    }

    var symbol: String {
        switch self {
        case .dolbyPlayback: "play.circle"
        case .decode360RA: "waveform.circle"
        case .raPlayback: "play.circle"
        case .decodeAudioVivid: "waveform"
        case .atmosRendering: "hifispeaker.2"
        case .admRendering: "waveform.path.ecg"
        }
    }

    var unsupportedFormat: String? {
        switch self {
        case .decodeAudioVivid: "Audio Vivid"
        default: nil
        }
    }
}

@MainActor
final class WorkspaceNavigation: ObservableObject {
    @Published var page: WorkspacePage = .dolbyPlayback
    @Published var atmosOutputMode: RenderOutputMode = .speakerLayout
    @Published var creditTaps = 0
    @Published var playlistPresented = true
    @Published var layoutGuidePresented = false
    @Published var objectMonitorFullscreen = false
}
