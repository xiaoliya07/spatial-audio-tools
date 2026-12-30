import Combine
import AppKit
import SwiftUI

@MainActor
final class MonitorVideoExportQueue: ObservableObject {
    static let shared = MonitorVideoExportQueue()

    @Published var sourceFiles: [URL] = []
    @Published var selectedURL: URL?
    @Published var destination: URL?
    @Published var queueProgress: [URL: Double] = [:]
    @Published var activeSource: URL?
    @Published var currentSegment = 0
    @Published var totalSegments = 0
    @Published var exportStatus: LocalizedStringKey?
    var exportTask: Task<Void, Never>?
    @Published var titles: [URL: String] = [:]
    @Published var artworks: [URL: NSImage] = [:]
    let exportLog = DecoderOutputLog()

    func append(_ urls: [URL]) {
        let newURLs = urls.filter { !sourceFiles.contains($0) }
        guard !newURLs.isEmpty else { return }
        sourceFiles.append(contentsOf: newURLs)
        if selectedURL == nil {
            selectedURL = sourceFiles.first
            updateDefaultDestination()
        }
        for url in newURLs {
            Task { @MainActor in
                let metadata = await PlaybackMetadataReader.read(url)
                guard self.sourceFiles.contains(url) else { return }
                self.titles[url] = metadata.title
                if let data = metadata.artworkData, let image = NSImage(data: data) {
                    self.artworks[url] = image
                }
            }
        }
    }

    func remove(_ url: URL) {
        sourceFiles.removeAll { $0 == url }
        titles[url] = nil
        artworks[url] = nil
        queueProgress[url] = nil
        if selectedURL == url {
            selectedURL = sourceFiles.first
            updateDefaultDestination()
        }
    }

    func clear() {
        exportTask?.cancel()
        sourceFiles.removeAll()
        selectedURL = nil
        destination = nil
        queueProgress.removeAll()
        activeSource = nil
        currentSegment = 0
        totalSegments = 0
        exportStatus = nil
        exportTask = nil
        titles.removeAll()
        artworks.removeAll()
    }

    func updateDefaultDestination() {
        guard let source = selectedURL else {
            destination = nil
            return
        }
        destination = source.deletingLastPathComponent()
            .appendingPathComponent("\(source.deletingPathExtension().lastPathComponent)-monitor.mp4")
    }
}

enum WorkspacePage: String, CaseIterable, Identifiable {
    case home
    case appleMusicDownload
    case speakerLayout
    case spatialPlayback
    case atmosRendering
    case decode360RA
    case decodeAudioVivid
    case admRendering
    case monitorVideoExport
    case admOptimization
    case settings

    var id: Self { self }

    static let decoderFormats: [Self] = [.atmosRendering, .decode360RA, .decodeAudioVivid]
    var isDecoder: Bool { Self.decoderFormats.contains(self) }

    static let mainPages: [Self] = [.home, .appleMusicDownload]
    static let otherPages: [Self] = [.admOptimization, .monitorVideoExport, .speakerLayout, .settings]

    static func audioToolPages(showsADMEncoding: Bool) -> [Self] {
        ADMEncodingPagePreference.isAvailable && showsADMEncoding
            ? [.spatialPlayback, .atmosRendering, .admRendering]
            : [.spatialPlayback, .atmosRendering]
    }

    var title: String {
        switch self {
        case .home: "主页"
        case .appleMusicDownload: "Apple Music"
        case .speakerLayout: "扬声器布局"
        case .spatialPlayback: "空间音频播放器"
        case .decode360RA: "360RA 解码"
        case .decodeAudioVivid: "Audio Vivid 解码"
        case .atmosRendering: "空间音频解码器"
        case .admRendering: "杜比全景声编码器"
        case .monitorVideoExport: "导出监视器视频"
        case .admOptimization: "ADM 优化"
        case .settings: "设置"
        }
    }

    var symbol: String {
        switch self {
        case .home: "house"
        case .appleMusicDownload: "music.note"
        case .speakerLayout: "hifispeaker"
        case .spatialPlayback: "play.circle"
        case .decode360RA: "waveform.circle"
        case .decodeAudioVivid: "waveform"
        case .atmosRendering: "hifispeaker.2"
        case .admRendering: "waveform.path.ecg"
        case .monitorVideoExport: "rectangle.inset.filled.and.person.filled"
        case .admOptimization: "slider.horizontal.3"
        case .settings: "gearshape"
        }
    }


}

@MainActor
final class WorkspaceNavigation: ObservableObject {
    enum Inspector { case playlist, lyrics }

    private(set) var lastDecoder: WorkspacePage = .atmosRendering
    @Published var page: WorkspacePage = .home {
        didSet { if page.isDecoder { lastDecoder = page } }
    }
    @Published var atmosOutputMode: RenderOutputMode = .speakerLayout
    @Published var creditTaps = 0
    private(set) var lastInspector: Inspector = .playlist
    @Published var inspector: Inspector? {
        didSet { if let inspector { lastInspector = inspector } }
    }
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
    @Published var objectMonitorFullscreen = false
    func presentFullscreenPlayback() {
        objectMonitorFullscreen = true
    }
}
