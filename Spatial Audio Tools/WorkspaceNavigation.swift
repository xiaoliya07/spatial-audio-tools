import Combine

enum WorkspacePage: String, CaseIterable, Identifiable {
    case home
    case spatialPlayback
    case atmosRendering
    case decode360RA
    case decodeAudioVivid
    case admRendering

    var id: Self { self }

    var title: String {
        switch self {
        case .home: "主页"
        case .spatialPlayback: "空间音频播放器"
        case .decode360RA: "360RA 解码"
        case .decodeAudioVivid: "Audio Vivid 解码"
        case .atmosRendering: "Dolby Atmos 解码"
        case .admRendering: "ADM BWF 渲染"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .spatialPlayback: "play.circle"
        case .decode360RA: "waveform.circle"
        case .decodeAudioVivid: "waveform"
        case .atmosRendering: "hifispeaker.2"
        case .admRendering: "waveform.path.ecg"
        }
    }


}

@MainActor
final class WorkspaceNavigation: ObservableObject {
    enum Inspector { case playlist, lyrics }

    @Published var page: WorkspacePage = .home
    @Published var atmosOutputMode: RenderOutputMode = .speakerLayout
    @Published var creditTaps = 0
    @Published var inspector: Inspector? = .playlist
    var inspectorPresented: Bool {
        get { inspector != nil }
        set { if !newValue { inspector = nil } }
    }
    var playlistPresented: Bool {
        get { inspector == .playlist }
        set { if newValue { inspector = .playlist } else if inspector == .playlist { inspector = nil } }
    }
    var lyricsPresented: Bool {
        get { inspector == .lyrics }
        set { if newValue { inspector = .lyrics } else if inspector == .lyrics { inspector = nil } }
    }
    @Published var layoutGuidePresented = false
    @Published var objectMonitorFullscreen = false

    func presentImportedAudio() {
        objectMonitorFullscreen = false
        layoutGuidePresented = false
        page = .spatialPlayback
        inspector = .lyrics
    }

    func toggleFullscreenMonitor() {
        // The monitor overlays whichever page the user selected.
        objectMonitorFullscreen.toggle()
    }
}
