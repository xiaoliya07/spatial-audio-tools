import AVFoundation
import AVKit
import AppKit
import Combine
import CoreImage
import CoreText
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum MusicSection: String, CaseIterable, Identifiable {
    case search = "搜索", download = "下载", settings = "设置"
    var id: Self { self }
    var symbol: String {
        switch self {
        case .download: "arrow.down.circle"
        case .search: "magnifyingglass"
        case .settings: "slider.horizontal.3"
        }
    }
}

struct MusicArtistCredit: Identifiable {
    let id: String
    let name: String
}

struct MusicSearchResult: Identifiable, Decodable {
    let trackId: Int?
    let collectionId: Int?
    var trackName: String?
    var collectionName: String?
    let artistName: String?
    let artworkUrl100: String?
    let trackViewUrl: String?
    let collectionViewUrl: String?
    let kind: String?
    let primaryGenreName: String?
    var audioTraits: [String] = []
    /// 是否带 Explicit 标记。
    var isExplicit: Bool = false
    /// 艺人结果的艺人 id。艺人没有 trackId/collectionId，单独存一份避免借用其它字段。
    var artistID: String? = nil
    var artistCredits: [MusicArtistCredit] = []
    /// 曲目所属专辑的 id，用于在列表里点击专辑名跳转。
    var albumID: String? = nil
    var releaseYear: String? = nil
    var editorialSummary: String? = nil
    var shelfHeading: String? = nil
    var releaseCaption: String? = nil
    var trackCountCaption: String? = nil
    var durationMilliseconds: Int? = nil
    var isPlayable = true
    var playbackArtworkURL: URL? = nil
    var animatedArtworkURL: URL? = nil
    var portraitPoster: URL? = nil
    var portraitVideo: URL? = nil

    /// 把 "IVE & Saweetie" 这类合作串拆成多个艺人名。
    /// 艺人实体本身（如 "Wu Bai & China Blue"）由调用方决定不拆。
    static func splitArtistNames(_ name: String) -> [String] {
        let separators = [" & ", " / ", " feat. ", " featuring ", " with "]
        var parts = [name]
        for sep in separators {
            parts = parts.flatMap { $0.components(separatedBy: sep) }
        }
        let cleaned = parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return cleaned.isEmpty ? [name] : cleaned
    }

    /// 合作艺人拆分后的展示列表。
    ///
    /// Apple 对「合作曲」只给一个拼接字符串（如 "IVE & Saweetie"），
    /// 而真正以组合身份存在的艺人（如 "Wu Bai & China Blue"）是独立实体。
    /// 因此只有非 artist 类型的条目才拆分，艺人结果本身保持完整。
    var displayArtists: [String] {
        guard let name = artistName, !name.isEmpty else { return [] }
        // 艺人条目是独立实体，不拆。
        if kind == "artist" { return [name] }
        return Self.splitArtistNames(name)
    }
    private enum CodingKeys: String, CodingKey {
        case trackId, collectionId, trackName, collectionName, artistName, artworkUrl100, trackViewUrl, collectionViewUrl, kind, primaryGenreName
    }
    /// 解析艺人 id：优先用显式 artistID，iTunes 回退路径没有它时从 url 末段取数字。
    var resolvedArtistID: String? {
        if let artistID, !artistID.isEmpty { return artistID }
        let last = url.split(separator: "/").last ?? ""
        let digits = last.prefix { $0.isNumber }
        return digits.isEmpty ? nil : String(digits)
    }
    var id: String { "\(artistID ?? trackId.map(String.init) ?? collectionId.map(String.init) ?? "0")-\(trackName ?? collectionName ?? artistName ?? "result")" }
    var title: String { trackName ?? collectionName ?? "未命名" }
    var subtitle: String { collectionName == nil || collectionName == title ? (artistName ?? "Apple Music") : "\(artistName ?? "Apple Music") · \(collectionName!)" }
    var url: String { trackViewUrl ?? collectionViewUrl ?? "" }
    var playlistID: String? {
        guard kind == "playlist", let id = URL(string: url)?.lastPathComponent, id.hasPrefix("pl.") else { return nil }
        return id
    }

    func withCatalogName(_ names: [String: String]) -> Self {
        var result = self
        if kind == "artist", let id = resolvedArtistID, let name = names[id] {
            result.trackName = name
        } else if let id = playlistID, let name = names[id] {
            result.collectionName = name
        }
        return result
    }
    /// 列表缩略图 34pt、播放条 36pt，100×100 已覆盖 2x 屏，无需拉 600×600 大图。
    var artworkURL: URL? { artworkUrl100.flatMap { URL(string: $0) } }
}

struct MusicSearchResponse: Decodable { let results: [MusicSearchResult] }

/// 专辑详情：专辑信息 + 曲目列表，用于点开专辑后挑选歌曲。
struct MusicAlbumDetail: Identifiable {
    struct Track: Identifiable {
        let id: String
        let number: Int
        let disc: Int
        let title: String
        let durationMilliseconds: Int
        let audioTraits: [String]
        let url: String
        let artist: String
        /// 是否带 Explicit 标记。
        let isExplicit: Bool
        /// 是否为视频曲目（MV）。专辑曲目里没有该字段，通过 url 是否含 music-video 判定。
        let isVideo: Bool
        /// 是否为热门歌曲（网页版 showPopularityIndicator）。
        var isPopular: Bool = false
        var artistCredits: [MusicArtistCredit] = []
        var isPlayable = true

        var durationText: String {
            guard durationMilliseconds > 0 else { return "--:--" }
            let total = durationMilliseconds / 1000
            return String(format: "%d:%02d", total / 60, total % 60)
        }
    }

    let id: String
    let name: String
    let artist: String
    var artistCredits: [MusicArtistCredit] = []
    /// 高清静态封面（不小于 1200px），专辑页用它，避免放大后发虚。
    let artworkURL: URL?
    /// 动态封面（1:1 方形）：HLS m3u8。为空表示该专辑没有动态封面。
    let animatedVideoURL: URL?
    /// 动态封面（3:4 竖版）：下载时两种尺寸都要。
    var animatedTallURL: URL? = nil
    var squarePosterURL: URL? = nil
    var tallPosterURL: URL? = nil
    var stillArtworkURL: URL? = nil

    func poster(tall: Bool) -> URL? {
        let square = squarePosterURL ?? artworkURL
        return tall ? (tallPosterURL ?? square) : (square ?? tallPosterURL)
    }

    func motion(tall: Bool) -> URL? {
        tall ? (animatedTallURL ?? (tallPosterURL == nil ? animatedVideoURL : nil)) : animatedVideoURL
    }
    let genre: String?
    let releaseDate: String?
    let copyright: String?
    /// 专辑是否带 Explicit 标记（Apple 的 contentRating == "explicit"）。
    let isExplicit: Bool
    let audioTraits: [String]
    var tracks: [Track]

    /// 其他版本（views=other-versions 返回的数据）。
    var otherVersions: [OtherVersion] = []
    var moreByArtist: [MusicSearchResult] = []
    var featuredOn: [MusicSearchResult] = []
    var relatedAlbums: [MusicSearchResult] = []

    struct OtherVersion: Identifiable {
        let id: String
        let name: String
        let artistName: String?
        let isExplicit: Bool
        let artworkURL: URL?
        let url: String
        let trackCount: Int
    }

    var releaseYear: String? {
        guard let releaseDate, releaseDate.count >= 4 else { return nil }
        return String(releaseDate.prefix(4))
    }
}

/// 播放列表详情：基本信息 + 曲目。
struct PlaylistDetail: Identifiable {
    let id: String
    let name: String
    let curator: String?
    let artworkURL: URL?
    let description: String?
    var tracks: [MusicSearchResult]
    var hasMoreTracks = false
    var featuredArtists: [CuratorItem] = []
    var animatedArtwork: URL? = nil
    var tallMotion: URL? = nil
    var tallPoster: URL? = nil

    /// 列表里是否有支持杜比全景声的曲目。
    /// 只要有一首支持就返回 true（下载按钮会只处理支持的曲目）。
    var supportsAtmos: Bool {
        tracks.contains { track in
            track.audioTraits.contains {
                let t = $0.lowercased()
                return t.contains("atmos") || t.contains("spatial")
            }
        }
    }

    /// 列表里是否有支持无损的曲目；有一首即显示按钮。
    var supportsLossless: Bool {
        tracks.contains { track in
            track.audioTraits.contains {
                let t = $0.lowercased()
                return t.contains("lossless") || t.contains("hi-res")
            }
        }
    }

    /// 把播放列表包装成专辑上下文，复用专辑的档位面板。
    var asAlbumContext: MusicAlbumDetail {
        MusicAlbumDetail(
            id: id,
            name: name,
            artist: curator ?? "",
            artworkURL: artworkURL,
            animatedVideoURL: animatedArtwork,
            animatedTallURL: tallMotion,
            tallPosterURL: tallPoster,
            genre: nil,
            releaseDate: nil,
            copyright: nil,
            isExplicit: false,
            audioTraits: [],
            tracks: [],
            otherVersions: []
        )
    }
}

/// 艺人页数据：基本资料 + 代表作 + 按类型分组的专辑。
struct ArtistHeaderMedia {
    let portrait: URL?
    let banner: URL?
    let video: URL?
    let logo: URL?
    var alternateLogo: URL? = nil
    var downloadLogo: URL? = nil
    var downloadBackground: URL? = nil
    var backgroundHex: String? = nil
    var keyColorHex: String? = nil
}

struct ArtistProfile: Identifiable {
    let id: String
    let name: String
    let artworkURL: URL?
    let genre: String?
    /// 代表作：热门歌曲。
    var topSongs: [MusicSearchResult]
    /// 精选专辑（views=featured-albums），网页版置顶的「代表作」区。
    var featuredAlbums: [MusicSearchResult]
    /// 录音室专辑（views=full-albums），按发行时间倒序。
    let albums: [MusicSearchResult]
    /// EP 与单曲（views=singles-and-eps + 名称后缀归类）。
    let singlesAndEPs: [MusicSearchResult]
    /// 现场专辑（views=live-albums）。
    let liveAlbums: [MusicSearchResult]
    /// 合集 / 合辑（views=compilation-albums）。
    let compilations: [MusicSearchResult]
    /// 艺人相关播放列表（views=playlists）。
    let playlists: [MusicSearchResult]
    /// 参演作品（views=appears-on）。
    let appearsOn: [MusicSearchResult]

    var headerMedia: ArtistHeaderMedia? = nil
    var latestRelease: MusicSearchResult? = nil
    var musicVideos: [MusicSearchResult] = []
    var moreToSee: [MusicSearchResult] = []
    var catalogLoadComplete = false
    var similarArtists: [MusicSearchResult] = []
    var origin: String? = nil
    var birthDate: String? = nil

    /// 用于副标题统计的总作品数。
    var releaseCount: Int {
        albums.count + singlesAndEPs.count + liveAlbums.count + compilations.count
    }
}

/// 综合搜索结果：专辑、单曲、艺人、播放列表、MV 混排。
enum MusicSearchHit: Identifiable {
    case album(MusicSearchResult)
    case song(MusicSearchResult)
    case artist(MusicSearchResult)
    case playlist(MusicSearchResult)
    case musicVideo(MusicSearchResult)

    var result: MusicSearchResult {
        switch self {
        case let .album(r), let .song(r), let .artist(r),
             let .playlist(r), let .musicVideo(r): r
        }
    }

    var id: String {
        switch self {
        case let .album(r): "album-\(r.id)"
        case let .song(r): "song-\(r.id)"
        case let .artist(r): "artist-\(r.resolvedArtistID ?? r.id)"
        case let .playlist(r): "playlist-\(r.playlistID ?? r.id)"
        case let .musicVideo(r): "mv-\(r.id)"
        }
    }

    /// 分区归类：搜索结果页每个分区占一行、可横向滑动。
    enum Section: String, CaseIterable, Identifiable {
        case topResults = "综合"
        case artists = "艺人"
        case albums = "专辑"
        case songs = "歌曲"
        case playlists = "播放列表"
        case musicVideos = "音乐视频"

        var id: Self { self }

        var itemLabel: String {
            switch self {
            case .songs: "歌曲"
            case .musicVideos: "MV"
            default: rawValue
            }
        }

        /// 分区顺序与 Apple Music 网页版一致：综合置顶，其后按类型。
        static var ordered: [Section] {
            [.topResults, .artists, .albums, .songs, .playlists, .musicVideos]
        }
    }

    /// 分区归类；「综合」由跨类型的 Top Results 单独生成，不来自单个 case。
    var section: Section {
        switch self {
        case .artist: .artists
        case .album: .albums
        case .song: .songs
        case .playlist: .playlists
        case .musicVideo: .musicVideos
        }
    }
}

/// 一条下载任务，用于在下载页以 GUI 形式呈现。
struct MusicDownloadJob: Identifiable, Equatable {
    enum Kind: String {
        case atmos = "杜比全景声"
        case alac = "ALAC 无损"
        case aac = "高品质"
        case lyricsPlain = "LRC 歌词"
        case lyricsLine = "TTML 逐句歌词"
        case lyricsWord = "TTML 逐字歌词"
        case animated = "动态插图"
        case musicVideo = "音乐视频"
    }
    enum State: Equatable {
        case queued
        case running(percent: Int?)
        case finished
        case failed(String)
    }

    let id = UUID()
    let title: String
    let artist: String?
    let artworkURL: URL?
    let kind: Kind
    /// 具体品质档位描述，如「高品质 · 128 Kbps · 下混」，显示在任务列表里。
    var qualityDetail: String?
    var state: State = .queued

    var stateText: String {
        switch state {
        case .queued: "排队中"
        case let .running(percent): percent.map { "\($0)%" } ?? "下载中"
        case .finished: "已完成"
        case let .failed(message): message
        }
    }

    var isActive: Bool {
        if case .running = state { return true }
        if case .queued = state { return true }
        return false
    }
}

@MainActor
final class AppleMusicDownloadModel: ObservableObject {
    @Published var section: MusicSection = .search
    @Published var urlText = ""
    @Published var quality = "alac"
    /// 搜索类型：all 综合（默认）/ album / song / artist。
    /// 搜索类型：专辑 / 单曲 / 艺人，默认专辑。
    /// 「综合」入口已移除；搜索页本身按分区横向展示，不需要再手动选一次。
    @Published var searchMode = "album"
    @Published var searchText = ""
    /// 综合搜索结果（专辑 / 单曲 / 艺人混排）。
    @Published var searchResults: [MusicSearchHit] = []
    @Published var isSearching = false
    @Published var searchError: String?
    /// 最近一次真正发起过的搜索词；为空表示还没搜过，搜索页此时展示浏览分类。
    @Published var lastSearchedTerm = ""
    /// 已打开的分类页；非 nil 时搜索页让位给分类内容。
    @Published var openedCategory: BrowseCategory?
    @Published var categoryAlbums: [MusicSearchResult] = []
    /// 分类页的编辑推荐分区（运行时从 curator 页面抓取）。
    @Published var categorySections: [CuratorSection] = []
    @Published private(set) var chartGenre = "34"
    @Published var isLoadingCategory = false
    @Published var categoryError: String?
    /// 已打开的艺人页；与分类页互斥，进入新的一页会先清掉另一个。
    @Published var openedArtist: ArtistProfile?
    @Published var isLoadingArtist = false
    @Published var artistError: String?
    /// 已打开的播放列表详情。
    @Published var openedPlaylist: PlaylistDetail?
    @Published var isLoadingPlaylist = false
    @Published var playlistError: String?
    /// 已打开的专辑详情；nil 表示停留在搜索结果列表。
    @Published var openedAlbum: MusicAlbumDetail?
    @Published var isLoadingAlbum = false
    @Published var albumError: String?
    /// 当前查看音频档位的曲目 id 与分析结果。
    @Published var audioProfileTrackID: String?
    @Published var audioProfile: TrackAudioProfile?
    /// 制作人员（出演艺人 / 作曲作词 / 制作混音）。
    @Published var credits: [TrackCreditsSection] = []
    /// 专辑聚合后的档位类别（下载其他品质面板使用）。
    @Published var albumCategories: [TrackAudioProfile.VariantCategory] = []
    /// 每首歌的档位缓存（trackID → profile），供按档位下载整张专辑。
    private var albumProfiles: [String: TrackAudioProfile] = [:]
    @Published var isLoadingAudioProfile = false
    /// 「下载」悬浮窗是否展开。
    @Published var downloadVariantsPresented = false
    /// 悬浮窗是否为专辑聚合模式（只显示音乐，不含歌词/元数据）。
    @Published var isAlbumVariantsMode = false
    /// 当前要下载档位的曲目（供档位面板取标题与链接）。
    @Published var variantTrack: MusicAlbumDetail.Track?
    @Published var variantAlbum: MusicAlbumDetail?
    /// 从播放列表进入档位面板时记录来源，用于标题与下载链接。
    @Published var variantPlaylist: PlaylistDetail?
    /// 搜索请求代次：连续搜索时只认最后一次的结果。
    private var searchGeneration = 0
    private var searchRequest: Task<Void, Never>?
    private struct CatalogSearchPage {
        let hits: [MusicSearchHit]
        let topResults: [MusicSearchHit]
        let nextByType: [String: String]
    }

    @Published private var rankedSearchResults: [MusicSearchHit] = []
    private var searchCache: [String: (date: Date, hits: [MusicSearchHit], top: [MusicSearchHit])] = [:]

    /// 详情请求代次：每次清空层级或发起新搜索都自增。
    /// 异步请求返回时若代次已变，说明用户已经离开该页面，丢弃结果，
    /// 否则会把刚清空的详情又写回来，表现为「搜索后仍停在原页面」。
    private var artistRequest: Task<Void, Never>?
    private var detailGeneration = 0
    private var albumRequest: Task<Void, Never>?
    private var playlistRequest: Task<Void, Never>?

    /// 详情页返回栈：保存每一层的完整数据快照。
    /// 只记层级标记不够——从播放列表进入专辑时会清空列表，
    /// 返回时列表数据已丢失，只能跳回根列表。存快照才能真正回到上一页。
    private var detailStack: [DetailSnapshot] = []

    /// 一层详情页的完整状态。
    struct DetailSnapshot {
        enum Level { case category, artist, playlist, album }
        let level: Level
        var category: BrowseCategory?
        var artist: ArtistProfile?
        var playlist: PlaylistDetail?
        var album: MusicAlbumDetail?
    }

    /// 是否隐藏音质 logo、直接显示每首歌的最高质量。
    @Published var detectBestQuality = false
    /// 每首歌的真实最高品质描述（trackID → 文本），由 m3u8 解析得到。
    @Published var bestQualityLabels: [String: String] = [:]
    /// 正在探测的曲目，避免重复请求。
    private var qualityProbeTask: Task<Void, Never>?
    private var audioProfileCache: [String: TrackAudioProfile] = [:]
    /// 下载任务列表（搜索页不再显示，统一在下载页呈现）。
    @Published var jobs: [MusicDownloadJob] = []
    @Published var queuedCount = 0
    @Published var selectionInput = ""
    @Published var awaitingSelection = false
    @Published var output = ""
    @Published var isRunning = false
    @Published var library: [URL] = []
    @Published var configText = ""
    @Published var config = AMDLConfigValues()
    @Published var statusExpanded = false
    @Published var loginPresented = false
    @Published var username = ""
    @Published var password = ""
    @Published var twoFactorCode = ""
    @Published var needsTwoFactor = false
    @Published var loginInProgress = false
    @Published var loginStep = ""
    @Published var loginDetail = ""
    @Published var wrapperRunning = false
    @Published private(set) var wrapperStarting = false
    @Published var loginCached = false
    @Published var ffmpegAvailable = false
    @Published var statusMessage = ""

    private var process: Process?
    private var inputPipe: Pipe?
    private var pendingCommands: [(URL, [String], Bool, UUID)] = []
    private var loginMonitor: Task<Void, Never>?
    private let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/amdl", isDirectory: true)
    private var configURL: URL { support.appendingPathComponent("config.yaml") }
    private var wrapperData: URL { support.appendingPathComponent("wrapper-data", isDirectory: true) }
    private var downloadRoot: URL { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/amdl", isDirectory: true) }
    private var wrapperAddress: URL { URL(string: "http://127.0.0.1:12340/status")! }

    var coreURL: URL? {
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("AppleMusic/amdl"),
           FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled }
        return nil
    }

    private var bundledResources: URL? { Bundle.main.resourceURL?.appendingPathComponent("AppleMusic", isDirectory: true) }
    fileprivate var bundledFFmpeg: URL? {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("FFmpeg/ffmpeg") else { return nil }
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    func refreshLoginStatus() {
        let cached = FileManager.default.fileExists(atPath: wrapperData.appendingPathComponent("token_cache.json").path)
            || !(configValue("authorization-token") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if loginCached != cached { loginCached = cached }
    }

    func refresh(checkWrapper: Bool = true) {
        refreshLoginStatus()
        ffmpegAvailable = bundledFFmpeg != nil
        guard checkWrapper else { return }
        Task {
            var request = URLRequest(url: wrapperAddress, timeoutInterval: 2)
            request.httpMethod = "GET"
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                wrapperRunning = (response as? HTTPURLResponse).map { $0.statusCode < 500 } ?? false
            } catch { wrapperRunning = false }
            if coreURL == nil { statusMessage = "未找到 amdl 核心" }
            else { statusMessage = wrapperRunning ? "wrapper-lite 已连接" : loginCached ? "已登录，可启动 wrapper-lite" : "需要登录 Apple Music" }
        }
    }

    func loadLibrary() {
        let paths = ["AM-Lossless", "AM-Atmos", "AM-AAC", "AM-MV"].map { downloadRoot.appendingPathComponent($0, isDirectory: true) }
        library = paths.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func loadConfig() {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: configURL.path),
           let template = Bundle.main.url(forResource: "config.yaml.example", withExtension: nil, subdirectory: "AppleMusic"),
           let templateText = try? String(contentsOf: template, encoding: .utf8) {
            try? templateText.write(to: configURL, atomically: true, encoding: .utf8)
        }
        let text = (try? String(contentsOf: configURL, encoding: .utf8)) ?? "# amdl config.yaml\n"
        configText = text
        config = AMDLConfigCodec.decodeValues(from: text)
    }

    func saveConfig() {
        do {
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
            try configText.write(to: configURL, atomically: true, encoding: .utf8)
            refreshLoginStatus()
            append("配置已保存：\(configURL.path)")
        } catch { append("保存配置失败：\(error.localizedDescription)") }
    }

    /// GUI 表单字段变动后立即写回 config.yaml，并保留注释与空行。
    private var configSaveTask: Task<Void, Never>?
    func persistConfigChange() {
        configSaveTask?.cancel()
        configSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return }
            let updated = AMDLConfigCodec.encode(self.config, into: self.configText)
            guard updated != self.configText else { return }
            self.configText = updated
            do {
                try FileManager.default.createDirectory(at: self.support, withIntermediateDirectories: true)
                try updated.write(to: self.configURL, atomically: true, encoding: .utf8)
                self.refreshLoginStatus()
            } catch { self.append("写入配置失败：\(error.localizedDescription)") }
        }
    }

    func startDownload(search: Bool = false) {
        let values = search ? [searchText.trimmingCharacters(in: .whitespacesAndNewlines)] : urlText
            .components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !values.isEmpty else { append(search ? "请输入搜索关键词" : "请先粘贴 Apple Music 链接"); return }
        guard let binary = coreURL else { append("没有找到 amdl 核心，请将下载器放入 ~/Downloads/amdl"); return }
        let kind: MusicDownloadJob.Kind = quality == "atmos" ? .atmos : quality == "aac" ? .aac : .alac
        let commands: [(URL, [String], Bool, UUID)] = values.map { value in
            var args = ["--config", configURL.path]
            if search { args += ["--search", searchMode, value] }
            else { if quality == "atmos" { args.append("--atmos") }; if quality == "aac" { args += ["--aac", "--aac-type", "aac-lc"] }; args.append(value) }
            let job = MusicDownloadJob(title: value, artist: nil, artworkURL: nil, kind: kind)
            jobs.insert(job, at: 0)
            return (binary, args, search, job.id)
        }
        pendingCommands.append(contentsOf: commands)
        updateQueuedCount()
        runNext()
    }

    var topResults: [MusicSearchHit] {
        Array((rankedSearchResults.isEmpty ? searchResults : rankedSearchResults).prefix(16))
    }

    /// 清空搜索框时复位搜索状态，让页面回到浏览分类。
    func resetSearchState() {
        searchRequest?.cancel()
        searchRequest = nil
        searchGeneration &+= 1
        lastSearchedTerm = ""
        searchError = nil
        isSearching = false
        searchResults = []
        rankedSearchResults = []
    }

    /// 综合搜索：等同 Apple Music 的直接搜索，一次返回专辑、单曲与艺人。
    /// 走 amp-api（有完整 audioTraits），失败回退 iTunes search。
    func searchCatalog() {
        let term = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        // 空关键词不是错误：搜索页此时本来就应该停在浏览分类。
        guard !term.isEmpty else { return }

        // 在任何页面发起搜索，都跳回搜索结果列表：
        // 必须清空全部详情层级，否则会停在原来的专辑/艺人/播放列表页，
        // 看起来像「回车搜索没反应」。
        section = .search
        clearDetailStack()
        resetSearchState()
        lastSearchedTerm = term
        let generation = searchGeneration

        loadConfig()
        searchError = nil

        guard let token = catalogToken() else {
            searchResults = []
            searchError = loginCached
                ? "登录状态已存在，但没有找到 Apple Music Catalog token。请检查目录授权配置。"
                : "请先登录 Apple Music，登录后会自动保存登录 token。"
            return
        }

        isSearching = true
        let mode = searchMode
        searchRequest = Task {
            defer {
                if generation == searchGeneration {
                    isSearching = false
                    searchRequest = nil
                }
            }
            let storefront = await catalogStorefront()
            guard generation == searchGeneration, !Task.isCancelled else { return }
            let key = "\(storefront)|\(MusicCatalogRequests.prefersEnglish)|\(term)"
            if let cached = searchCache[key], Date().timeIntervalSince(cached.date) < 60 {
                rankedSearchResults = cached.top
                searchResults = cached.hits
                return
            }
            let types = ["artists", "albums", "songs", "playlists", "music-videos"]
            if let page = await fetchCatalogSearch(term: term, storefront: storefront, token: token, types: types) {
                guard generation == searchGeneration, !Task.isCancelled else { return }
                rankedSearchResults = page.topResults
                searchResults = page.hits

                await withTaskGroup(of: [MusicSearchHit].self) { group in
                    for type in types {
                        let next = page.nextByType[type]
                        // 综合接口会缩减部分分区，即使没有下一页也可通过单类搜索补齐。
                        guard next != nil || type != "songs" else { continue }
                        group.addTask {
                            await self.fetchCatalogSearch(term: term, storefront: storefront, token: token,
                                                          types: [type], next: next)?.hits ?? []
                        }
                    }
                    var seen = Set(page.hits.map(\.id))
                    for await hits in group {
                        guard generation == searchGeneration, !Task.isCancelled else {
                            group.cancelAll()
                            return
                        }
                        let additions = hits.filter { seen.insert($0.id).inserted }
                        if !additions.isEmpty { searchResults.append(contentsOf: additions) }
                    }
                }
                guard generation == searchGeneration, !Task.isCancelled else { return }
                if searchCache.count >= 24,
                   let oldest = searchCache.min(by: { $0.value.date < $1.value.date })?.key {
                    searchCache.removeValue(forKey: oldest)
                }
                searchCache[key] = (Date(), searchResults, rankedSearchResults)
                return
            }
            guard !Task.isCancelled else { return }
            let legacy = await fetchLegacySearch(term: term, mode: mode, storefront: storefront, token: token)
            guard generation == searchGeneration, !Task.isCancelled else { return }
            if let legacy {
                searchResults = legacy
            } else {
                searchError = "搜索失败，请稍后重试"
            }
        }
    }

    private func fetchCatalogSearch(term: String, storefront: String, token: String,
                                    types: [String], next: String? = nil) async -> CatalogSearchPage? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "amp-api.music.apple.com"
        components.path = "/v1/catalog/\(storefront)/search"
        if let next {
            guard let cursor = URLComponents(string: next),
                  cursor.scheme == nil, cursor.host == nil, cursor.path == components.path else { return nil }
            components.percentEncodedQuery = cursor.percentEncodedQuery
        } else {
            components.queryItems = [
                URLQueryItem(name: "term", value: term),
                URLQueryItem(name: "types", value: types.joined(separator: ",")),
                URLQueryItem(name: "limit", value: "25"),
            ]
            if types.count > 1 {
                components.queryItems?.append(URLQueryItem(name: "with", value: "topResults"))
            }
        }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: types.count > 1 ? 15 : 6)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: Any] else { return nil }

        var hits: [MusicSearchHit] = []

        // 专辑
        if let albums = (results["albums"] as? [String: Any])?["data"] as? [[String: Any]] {
            for entry in albums {
                guard let attributes = entry["attributes"] as? [String: Any],
                      let name = attributes["name"] as? String else { continue }
                hits.append(.album(MusicSearchResult(
                    trackId: nil,
                    collectionId: Int(entry["id"] as? String ?? ""),
                    trackName: nil,
                    collectionName: name,
                    artistName: attributes["artistName"] as? String,
                    artworkUrl100: artworkTemplate(attributes["artwork"], size: 600),
                    trackViewUrl: nil,
                    collectionViewUrl: attributes["url"] as? String,
                    kind: "album",
                    primaryGenreName: (attributes["genreNames"] as? [String])?.first,
                    audioTraits: (attributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                    isExplicit: (attributes["contentRating"] as? String)?.lowercased() == "explicit"
                )))
            }
        }

        // 单曲
        if let songs = (results["songs"] as? [String: Any])?["data"] as? [[String: Any]] {
            for entry in songs {
                guard let attributes = entry["attributes"] as? [String: Any],
                      let name = attributes["name"] as? String else { continue }
                hits.append(.song(MusicSearchResult(
                    trackId: Int(entry["id"] as? String ?? ""),
                    collectionId: nil,
                    trackName: name,
                    collectionName: attributes["albumName"] as? String,
                    artistName: attributes["artistName"] as? String,
                    artworkUrl100: artworkTemplate(attributes["artwork"], size: 600),
                    trackViewUrl: attributes["url"] as? String,
                    collectionViewUrl: nil,
                    kind: "song",
                    primaryGenreName: (attributes["genreNames"] as? [String])?.first,
                    audioTraits: (attributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                    isExplicit: (attributes["contentRating"] as? String)?.lowercased() == "explicit"
                )))
            }
        }

        // 艺人
        if let artists = (results["artists"] as? [String: Any])?["data"] as? [[String: Any]] {
            for entry in artists {
                guard let attributes = entry["attributes"] as? [String: Any],
                      let name = attributes["name"] as? String else { continue }
                hits.append(.artist(MusicSearchResult(
                    trackId: nil,
                    collectionId: nil,
                    trackName: nil,
                    collectionName: name,
                    artistName: nil,
                    artworkUrl100: artworkTemplate(attributes["artwork"], size: 600),
                    trackViewUrl: nil,
                    collectionViewUrl: attributes["url"] as? String,
                    kind: "artist",
                    primaryGenreName: (attributes["genreNames"] as? [String])?.first,
                    audioTraits: [],
                    artistID: entry["id"] as? String
                )))
            }
        }

        // 播放列表
        if let playlists = (results["playlists"] as? [String: Any])?["data"] as? [[String: Any]] {
            for entry in playlists {
                guard let attributes = entry["attributes"] as? [String: Any],
                      let name = attributes["name"] as? String else { continue }
                hits.append(.playlist(MusicSearchResult(
                    trackId: nil,
                    collectionId: Int(entry["id"] as? String ?? ""),
                    trackName: nil,
                    collectionName: name,
                    artistName: attributes["curatorName"] as? String,
                    artworkUrl100: artworkTemplate(attributes["artwork"], size: 300),
                    trackViewUrl: nil,
                    collectionViewUrl: attributes["url"] as? String,
                    kind: "playlist",
                    primaryGenreName: (attributes["genreNames"] as? [String])?.first,
                    audioTraits: []
                )))
            }
        }

        // 音乐视频
        if let videos = (results["music-videos"] as? [String: Any])?["data"] as? [[String: Any]] {
            for entry in videos {
                guard let attributes = entry["attributes"] as? [String: Any],
                      let name = attributes["name"] as? String else { continue }
                hits.append(.musicVideo(MusicSearchResult(
                    trackId: Int(entry["id"] as? String ?? ""),
                    collectionId: nil,
                    trackName: name,
                    collectionName: attributes["albumName"] as? String,
                    artistName: attributes["artistName"] as? String,
                    // MV 封面是 16:9，按比例取图避免拉伸。
                    artworkUrl100: artworkTemplate(attributes["artwork"], size: 400, aspect: 16.0 / 9.0),
                    trackViewUrl: attributes["url"] as? String,
                    collectionViewUrl: nil,
                    kind: "musicVideo",
                    primaryGenreName: (attributes["genreNames"] as? [String])?.first,
                    audioTraits: []
                )))
            }
        }

        guard !hits.isEmpty else { return nil }
        hits = await localizedSearchHits(hits, storefront: storefront, token: token)
        var hitsByURL: [String: MusicSearchHit] = [:]
        for hit in hits where !hit.result.url.isEmpty {
            hitsByURL[hit.result.url] = hit
        }
        let rankedEntries = (results["topResults"] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        var rankedIDs = Set<String>()
        let topResults = rankedEntries.compactMap { entry -> MusicSearchHit? in
            guard let attributes = entry["attributes"] as? [String: Any],
                  let url = attributes["url"] as? String, let hit = hitsByURL[url],
                  rankedIDs.insert(hit.id).inserted else { return nil }
            return hit
        }
        var nextByType: [String: String] = [:]
        for type in types {
            nextByType[type] = (results[type] as? [String: Any])?["next"] as? String
        }
        return CatalogSearchPage(hits: hits, topResults: topResults, nextByType: nextByType)
    }

    private func localizedSearchHits(_ hits: [MusicSearchHit], storefront: String, token: String) async -> [MusicSearchHit] {
        let results = hits.map(\.result)
        let names = await chineseCatalogNames(
            artistIDs: results.filter { $0.kind == "artist" }.compactMap(\.resolvedArtistID),
            playlistIDs: results.compactMap(\.playlistID), storefront: storefront, token: token
        )
        guard !names.isEmpty else { return hits }
        return hits.map { hit in
            switch hit {
            case .artist(let result): .artist(result.withCatalogName(names))
            case .playlist(let result): .playlist(result.withCatalogName(names))
            default: hit
            }
        }
    }

    private func fetchLegacySearch(term: String, mode: String, storefront: String, token: String) async -> [MusicSearchHit]? {
        let entity = mode == "artist" ? "musicArtist" : mode == "album" ? "album" : "song"
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "limit", value: "40"),
            URLQueryItem(name: "country", value: storefront),
        ]
        guard let url = components.url,
              let (data, response) = try? await MusicCatalogRequests.shared.data(for: URLRequest(url: url)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(MusicSearchResponse.self, from: data) else { return nil }
        let hits = decoded.results.map { result -> MusicSearchHit in
            if result.trackId != nil { return .song(result) }
            if result.collectionId != nil { return .album(result) }
            var artist = result
            artist.trackName = result.artistName ?? result.trackName
            artist.artistID = result.resolvedArtistID
            return .artist(artist)
        }
        return hits.isEmpty ? nil : await localizedSearchHits(hits, storefront: storefront, token: token)
    }

    /// Apple Music 的封面模板是 `{w}x{h}bb.jpg`，替换成具体尺寸。
    /// 批量查询曲目的专辑 / 艺人 id。
    /// 播放列表的 tracks 关系不返回子关系，只能单独查 songs 端点。
    func resolveTrackAlbum(_ track: MusicSearchResult) async -> MusicSearchResult? {
        guard let id = track.trackId.map(String.init), let token = catalogToken() else { return nil }
        let storefront = await catalogStorefront()
        let relations = await fetchTrackRelations(ids: [id], storefront: storefront, token: token)
        guard let albumID = relations[id]?.album else { return nil }
        var resolved = track
        resolved.albumID = albumID
        return resolved
    }

    private func fetchTrackRelations(ids: [String], storefront: String,
                                     token: String) async -> [String: (album: String?, artists: [MusicArtistCredit])] {
        // 单次最多 100 个 id，超出分批。
        var result: [String: (album: String?, artists: [MusicArtistCredit])] = [:]
        for chunk in stride(from: 0, to: ids.count, by: 100) {
            let slice = Array(ids[chunk..<min(chunk + 100, ids.count)])
            var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/songs")!
            components.queryItems = [
                URLQueryItem(name: "ids", value: slice.joined(separator: ",")),
                URLQueryItem(name: "include", value: "albums,artists"),
                URLQueryItem(name: "l", value: "en-US"),
            ]
            var request = URLRequest(url: components.url!, timeoutInterval: 20)
            request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
            request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

            guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = root["data"] as? [[String: Any]] else { continue }

            for entry in entries {
                guard let trackID = entry["id"] as? String else { continue }
                result[trackID] = (album: relationshipID(entry, "albums"),
                                   artists: artistCredits(entry, included: root["included"] as? [[String: Any]] ?? []))
            }
        }
        return result
    }

    private func artistCredits(_ entry: [String: Any], included: [[String: Any]] = []) -> [MusicArtistCredit] {
        let relationships = entry["relationships"] as? [String: Any]
        let relation = relationships?["artists"] as? [String: Any]
        let artists = relation?["data"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        return artists.compactMap { artist in
            let attributes = artist["attributes"] as? [String: Any]
            guard let id = artist["id"] as? String, !id.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let entryAttributes = entry["attributes"] as? [String: Any]
            let includedArtist = included.first { ($0["type"] as? String) == "artists" && ($0["id"] as? String) == id }
            let includedName = (includedArtist?["attributes"] as? [String: Any])?["name"] as? String
            let name = attributes?["name"] as? String ?? includedName
                ?? (artists.count == 1 ? entryAttributes?["artistName"] as? String : nil)
            guard let name, !name.isEmpty else { return nil }
            return MusicArtistCredit(id: id, name: name)
        }
    }

    /// 从条目的 relationships 里取第一个关联对象的 id。
    /// 播放列表曲目靠它拿专辑 / 艺人 id，供列表内跳转使用。
    private func relationshipID(_ entry: [String: Any], _ key: String) -> String? {
        guard let relationships = entry["relationships"] as? [String: Any],
              let relation = relationships[key] as? [String: Any],
              let data = relation["data"] as? [[String: Any]],
              let first = data.first else { return nil }
        return first["id"] as? String
    }

    /// 生成封面地址。
    /// `aspect` 为宽高比（默认 1 表示方图）。视频是 16:9，横幅类内容按各自比例传值，
    /// 否则把宽高都填同一尺寸会把画面拉伸变形。
    private func artworkTemplate(_ artwork: Any?, size: Int, aspect: CGFloat = 1) -> String? {
        guard let dict = artwork as? [String: Any], let template = dict["url"] as? String else { return nil }
        let height = aspect > 0 ? Int((CGFloat(size) / aspect).rounded()) : size
        return template
            .replacingOccurrences(of: "{w}", with: "\(size)")
            .replacingOccurrences(of: "{h}", with: "\(height)")
            .replacingOccurrences(of: "{f}", with: "jpg")
    }

    /// 打开专辑详情，列出全部曲目供挑选。
    /// 优先走 amp-api（能拿到 audioTraits、类别与动态封面），失败回退 iTunes lookup。
    private final class CachedAlbum {
        let detail: MusicAlbumDetail
        let savedAt = Date()

        init(_ detail: MusicAlbumDetail) { self.detail = detail }
    }

    private let albumDetails: NSCache<NSString, CachedAlbum> = {
        let cache = NSCache<NSString, CachedAlbum>()
        cache.countLimit = 40
        return cache
    }()

    func openAlbum(collectionID: String, fallbackName: String, fallbackArtist: String?, artworkURL: URL?) {
        // 只有当前没有打开任何专辑时才显示整页加载态；
        // 从「其他版本」跳转时保留旧内容，等新数据到达后平滑替换，避免闪白。
        guard openedAlbum?.id != collectionID else { return }
        let isSwitching = openedAlbum != nil
        // 详情层级互斥：从播放列表点进专辑时清掉列表，否则两者同时存在，
        // 路由会优先渲染播放列表，看起来像「专辑点不动」，返回也会退错层。
        openedPlaylist = nil
        openedCategory = nil
        if !isSwitching {
            pushDetail(DetailSnapshot(level: .album))
            isLoadingAlbum = true
        }
        albumError = nil
        // 记录发起时的代次，await 回来后校验是否已过期。
        albumRequest?.cancel()
        let generation = detailGeneration

        albumRequest = Task {
            defer { if generation == detailGeneration, !Task.isCancelled { isLoadingAlbum = false } }
            let storefront = await catalogStorefront()
            guard generation == detailGeneration, !Task.isCancelled else { return }
            let cacheKey = "\(storefront):\(collectionID)" as NSString
            if let cached = albumDetails.object(forKey: cacheKey),
               Date().timeIntervalSince(cached.savedAt) < 300 {
                if isSwitching { detailStack.append(DetailSnapshot(level: .album, album: cached.detail)) }
                openedAlbum = cached.detail
                refreshTopSnapshot()
                return
            }

            // 主请求：不带 views，最快返回曲目列表并立即渲染。
            if let token = catalogToken(),
               let detail = await fetchAlbumViaAPI(collectionID: collectionID, storefront: storefront, token: token) {
                guard generation == detailGeneration, !Task.isCancelled else { return }
                if isSwitching { detailStack.append(DetailSnapshot(level: .album, album: detail)) }
                openedAlbum = detail
                refreshTopSnapshot()
            } else if !Task.isCancelled, let detail = await fetchAlbumViaLookup(collectionID: collectionID,
                                                             storefront: storefront,
                                                             name: fallbackName,
                                                             artist: fallbackArtist,
                                                             artworkURL: artworkURL) {
                guard generation == detailGeneration, !Task.isCancelled else { return }
                if isSwitching { detailStack.append(DetailSnapshot(level: .album, album: detail)) }
                openedAlbum = detail
                refreshTopSnapshot()
            } else {
                guard generation == detailGeneration, !Task.isCancelled else { return }
                if !isSwitching {
                    albumError = "无法加载专辑曲目，请稍后重试"
                }
                return
            }

            isLoadingAlbum = false
            async let popularity = fetchPopularity(collectionID: collectionID, storefront: storefront)
            if let token = catalogToken() {
                let albumArtist = openedAlbum?.artist ?? ""
                let tracks = openedAlbum?.tracks ?? []
                let guestTrackIDs = tracks.filter {
                    !$0.isVideo
                        && !$0.artist.isEmpty && $0.artist.caseInsensitiveCompare(albumArtist) != .orderedSame
                }.map(\.id)
                async let guestCredits = fetchTrackRelations(ids: guestTrackIDs, storefront: storefront, token: token)
                let artistID = openedAlbum?.artistCredits.first?.id
                async let artistAlbums = fetchMoreByArtist(artistID: artistID, collectionID: collectionID,
                                                           storefront: storefront, token: token)
                async let recommendations = fetchAlbumRecommendations(collectionID: collectionID,
                                                                      storefront: storefront, token: token)
                async let versions = fetchOtherVersions(collectionID: collectionID, storefront: storefront, token: token)

                let credits = await guestCredits
                guard generation == detailGeneration, !Task.isCancelled, var album = openedAlbum,
                      album.id == collectionID else { return }
                for index in album.tracks.indices {
                    if let artists = credits[album.tracks[index].id]?.artists, !artists.isEmpty {
                        album.tracks[index].artistCredits = artists
                    }
                }
                openedAlbum = album
                refreshTopSnapshot()

                let shelves = await recommendations
                guard generation == detailGeneration, !Task.isCancelled, openedAlbum?.id == collectionID else { return }
                openedAlbum?.featuredOn = shelves.playlists
                openedAlbum?.relatedAlbums = shelves.albums
                refreshTopSnapshot()

                let more = await artistAlbums
                guard generation == detailGeneration, !Task.isCancelled, openedAlbum?.id == collectionID else { return }
                openedAlbum?.moreByArtist = more
                refreshTopSnapshot()

                if let versions = await versions,
                   generation == detailGeneration, !Task.isCancelled, openedAlbum?.id == collectionID {
                    openedAlbum?.otherVersions = versions
                    refreshTopSnapshot()
                }
            }

            if let popularity = await popularity, generation == detailGeneration, !Task.isCancelled,
               var album = openedAlbum {
                for index in album.tracks.indices {
                    album.tracks[index].isPopular = popularity[album.tracks[index].id] ?? false
                }
                openedAlbum = album
                refreshTopSnapshot()
            }
            if generation == detailGeneration, !Task.isCancelled, let openedAlbum {
                albumDetails.setObject(CachedAlbum(openedAlbum), forKey: cacheKey)
            }
        }
    }

    func closeAlbum() {
        albumRequest?.cancel()
        openedAlbum = nil
        isLoadingAlbum = false
        albumError = nil
    }

    // MARK: - 分类页

    /// 进入分类页：优先抓 curator 页面复刻编辑推荐分区，失败再回退 genre 排行榜。
    func openCategory(_ category: BrowseCategory) {
        chartGenre = "34"
        openedCategory = category
        openedArtist = nil
        openedAlbum = nil
        openedPlaylist = nil
        pushDetail(DetailSnapshot(level: .category, category: category))
        reloadCategory(category)
    }

    func selectChartGenre(_ genre: String) {
        guard genre != chartGenre, let category = openedCategory, category.isCharts else { return }
        chartGenre = genre
        reloadCategory(category)
    }

    func reloadCategory(_ category: BrowseCategory) {
        categoryRequest?.cancel()
        categoryError = nil
        categoryAlbums = []
        categorySections = []
        isLoadingCategory = true

        let genre = chartGenre
        // 与其它详情页一致：捕获代次，过期结果直接丢弃。
        let generation = detailGeneration
        categoryRequest = Task {
            defer {
                if !Task.isCancelled, generation == detailGeneration, openedCategory == category {
                    isLoadingCategory = false
                }
            }

            let storefront = await catalogStorefront()
            guard !Task.isCancelled, generation == detailGeneration else { return }
            let token = catalogToken()
            if category.isCharts {
                var sections = await fetchChartSections(genre: genre, storefront: storefront)
                if genre == "34", sections?.isEmpty != false, !Task.isCancelled {
                    sections = await CuratorScraper.fetchCharts(storefront: storefront)
                }
                if let results = sections {
                    sections = await localizedCatalogSections(results, storefront: storefront, token: token)
                }
                guard !Task.isCancelled, generation == detailGeneration, openedCategory == category else { return }
                categorySections = sections ?? []
                if categorySections.isEmpty {
                    categoryError = "暂时无法加载此榜单。"
                }
                isLoadingCategory = false
                if let sections, let token {
                    let enriched = await enrichChartSongTraits(sections, storefront: storefront, token: token)
                    guard !Task.isCancelled, generation == detailGeneration, openedCategory == category else { return }
                    categorySections = enriched
                }
                return
            }

            // K-Pop uses a dedicated editorial page. Item details use the account storefront.
            if category.genreID == "51",
               let results = await CuratorScraper.fetch(
                   pageURL: "https://music.apple.com/cn/curator/apple-music-k-pop/1019399551", storefront: "cn"
               ) {
                let sections = await localizedCatalogSections(results, storefront: storefront, token: token)
                guard !Task.isCancelled, generation == detailGeneration, openedCategory == category else { return }
                categorySections = sections
                return
            }

            guard !Task.isCancelled, generation == detailGeneration else { return }
            let curatorURL = category.curatorURL
            if !curatorURL.isEmpty,
               let results = await CuratorScraper.fetch(pageURL: curatorURL, storefront: storefront) {
                let sections = await localizedCatalogSections(results, storefront: storefront, token: token)
                guard !Task.isCancelled, generation == detailGeneration, openedCategory == category else { return }
                categorySections = sections
                return
            }

            // 2) 回退：genre 排行榜 / 关键词搜索，需要 token。
            guard let token else {
                guard !Task.isCancelled, generation == detailGeneration, openedCategory == category else { return }
                categoryError = "需要先登录 Apple Music 才能浏览分类内容。"
                return
            }
            if let genreID = category.genreID {
                // 有 genre id 时按分类拉排行榜：结果严格落在该分类内。
                if let albums = await fetchGenreCharts(genreID: genreID, storefront: storefront, token: token) {
                    guard !Task.isCancelled, generation == detailGeneration, openedCategory == category else { return }
                    categoryAlbums = albums
                    return
                }
            }
            // 编辑类入口（年度艺人、Replay 等）没有 genre，回退到关键词搜索。
            let albums = await fetchCategoryAlbums(term: category.query, storefront: storefront, token: token)
            guard !Task.isCancelled, generation == detailGeneration, openedCategory == category else { return }
            if let albums {
                categoryAlbums = albums
            } else {
                categoryError = "该分类暂时没有内容，换一个试试。"
            }
        }
    }

    private var categoryRequest: Task<Void, Never>?

    private func catalogCardNames(_ items: [CuratorItem], storefront: String, token: String?) async -> [String: String] {
        await chineseCatalogNames(artistIDs: items.filter { $0.kind == .artist }.map(\.itemID),
                                  playlistIDs: items.filter { $0.kind == .playlist }.map(\.itemID),
                                  storefront: storefront, token: token)
    }

    private func localizedCatalogSections(_ sections: [CuratorSection], storefront: String,
                                          token: String?) async -> [CuratorSection] {
        let names = await catalogCardNames(sections.flatMap(\.items), storefront: storefront, token: token)
        guard !names.isEmpty else { return sections }
        return sections.map { section in
            CuratorSection(id: section.id, title: section.title, items: section.items.map { $0.withCatalogName(names) },
                           seeAllURL: section.seeAllURL)
        }
    }

    private func enrichChartSongTraits(_ sections: [CuratorSection], storefront: String,
                                       token: String) async -> [CuratorSection] {
        let ids = sections.flatMap(\.items).filter { $0.kind == .song && $0.audioTraits.isEmpty }
            .map(\.itemID).filter { Int($0) != nil }
        guard !ids.isEmpty else { return sections }
        let entries = await albumShelfEntries(path: "/songs",
                                              query: [URLQueryItem(name: "ids", value: ids.joined(separator: ","))],
                                              storefront: storefront, token: token)
        var traitsByID: [String: [String]] = [:]
        for entry in entries {
            guard let id = entry["id"] as? String,
                  let attributes = entry["attributes"] as? [String: Any],
                  let traits = attributes["audioTraits"] as? [String] else { continue }
            traitsByID[id] = traits
        }
        guard !traitsByID.isEmpty else { return sections }
        return sections.map { section in
            let items = section.items.map { item in
                var item = item
                if item.kind == .song && item.audioTraits.isEmpty {
                    item.audioTraits = traitsByID[item.itemID] ?? []
                }
                return item
            }
            return CuratorSection(id: section.id, title: section.title, items: items, seeAllURL: section.seeAllURL)
        }
    }

    private func fetchChartSections(genre: String, storefront: String) async -> [CuratorSection]? {
        guard let token = catalogToken(),
              storefront.count == 2, storefront.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/charts")!
        components.queryItems = [
            URLQueryItem(name: "types", value: "songs,playlists,albums,music-videos"),
            URLQueryItem(name: "chart", value: "most-played"),
            URLQueryItem(name: "limit", value: "50"),
        ]
        if genre != "34" {
            components.queryItems?.append(URLQueryItem(name: "genre", value: genre))
        }
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return CuratorScraper.parseGenreCharts(data: data)
    }

    func closeCategory() {
        categoryRequest?.cancel()
        isLoadingCategory = false
        openedCategory = nil
        categoryAlbums = []
        categorySections = []
        categoryError = nil
    }

    // MARK: - 艺人页

    /// 进入艺人页：拉艺人资料、热门歌曲与专辑列表。
    func openArtist(artistID: String, fallbackName: String, artworkURL: URL?) {
        openedArtist = ArtistProfile(id: artistID, name: fallbackName,
                                     artworkURL: artworkURL, genre: nil,
                                     topSongs: [], featuredAlbums: [], albums: [],
                                     singlesAndEPs: [], liveAlbums: [], compilations: [],
                                     playlists: [], appearsOn: [])
        openedCategory = nil
        openedAlbum = nil
        openedPlaylist = nil
        pushDetail(DetailSnapshot(level: .artist, artist: openedArtist))
        loadArtistCatalog(artistID: artistID)
    }

    func loadArtistCatalog(artistID: String) {
        guard openedArtist?.id == artistID else { return }
        artistError = nil
        isLoadingArtist = true

        let generation = detailGeneration
        artistRequest?.cancel()
        artistRequest = Task {
            defer { if generation == detailGeneration, !Task.isCancelled { isLoadingArtist = false } }
            guard let token = catalogToken() else {
                if generation == detailGeneration {
                    artistError = "需要先登录 Apple Music 才能查看艺人。"
                }
                return
            }
            let storefront = await catalogStorefront()
            guard generation == detailGeneration, !Task.isCancelled else { return }
            if let profile = await fetchArtistProfile(artistID: artistID, storefront: storefront, token: token, generation: generation) {
                guard generation == detailGeneration, !Task.isCancelled else { return }
                openedArtist = profile
                refreshTopSnapshot()
            } else if generation == detailGeneration, !Task.isCancelled, openedArtist != nil {
                artistError = "艺人资料加载失败，请稍后重试。"
            }
        }
    }

    func closeArtist() {
        openedArtist = nil
        artistError = nil
    }

    // MARK: - 播放列表

    /// 打开播放列表详情并拉取曲目。
    func openPlaylist(id: String, fallbackName: String, curator: String?, artworkURL: URL?) {
        openedPlaylist = PlaylistDetail(id: id, name: fallbackName, curator: curator,
                                        artworkURL: artworkURL, description: nil, tracks: [])
        openedAlbum = nil
        openedCategory = nil
        openedArtist = nil
        pushDetail(DetailSnapshot(level: .playlist, playlist: openedPlaylist))
        playlistError = nil
        isLoadingPlaylist = true

        playlistRequest?.cancel()
        let generation = detailGeneration
        playlistRequest = Task {
            defer { if generation == detailGeneration, !Task.isCancelled { isLoadingPlaylist = false } }
            guard let token = catalogToken() else {
                if generation == detailGeneration {
                    playlistError = "需要先登录 Apple Music 才能查看播放列表。"
                }
                return
            }
            let storefront = await catalogStorefront()
            guard generation == detailGeneration, !Task.isCancelled else { return }
            if let detail = await fetchPlaylist(id: id, storefront: storefront, token: token) {
                guard generation == detailGeneration, !Task.isCancelled else { return }
                openedPlaylist = detail
                refreshTopSnapshot()
                isLoadingPlaylist = false
                var enriched = detail
                enriched.tracks = await enrichPlaylistTracks(detail.tracks, storefront: storefront, token: token)
                guard generation == detailGeneration, !Task.isCancelled else { return }
                openedPlaylist = enriched
                refreshTopSnapshot()
            } else if generation == detailGeneration, !Task.isCancelled {
                playlistError = "播放列表加载失败，请稍后重试。"
            }
        }
    }

    func closePlaylist() {
        playlistRequest?.cancel()
        openedPlaylist = nil
        isLoadingPlaylist = false
        playlistError = nil
    }

    /// 拉取目录歌单并沿 tracks 关系的分页链接加载曲目。
    private func fetchPlaylist(id: String, storefront: String, token: String) async -> PlaylistDetail? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/playlists/\(id)")!
        components.queryItems = [
            // 曲目需要带上专辑与艺人关系，才能做「点专辑 / 点艺人」跳转。
            URLQueryItem(name: "extend", value: "editorialVideo"),
            URLQueryItem(name: "extend[songs]", value: "editorialVideo"),
            URLQueryItem(name: "include", value: "tracks,albums,artists"),
            URLQueryItem(name: "views", value: "featured-artists"),
            URLQueryItem(name: "limit[tracks]", value: "300"),
            URLQueryItem(name: "l", value: "en-US"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 25)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let entry = entries.first else { return nil }

        let views = entry["views"] as? [String: [String: Any]]
        let artistEntries = views?["featured-artists"]?["data"] as? [[String: Any]] ?? []
        var artistIDs = Set<String>()
        let featuredArtists = artistEntries.compactMap { entry -> CuratorItem? in
            guard let id = entry["id"] as? String, artistIDs.insert(id).inserted,
                  let attributes = entry["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String else { return nil }
            let artwork = attributes["artwork"] as? [String: Any]
            return CuratorItem(kind: .artist, title: name, subtitle: "",
                               url: attributes["url"] as? String ?? "", itemID: id,
                               artwork: artwork?["url"] as? String ?? "",
                               originalArtwork: CatalogArtworkImage(original: artwork))
        }
        async let displayNames = chineseCatalogNames(artistIDs: featuredArtists.map(\.itemID), playlistIDs: [id],
                                                     storefront: storefront, token: token)
        let attributes = entry["attributes"] as? [String: Any] ?? [:]
        let name = attributes["name"] as? String ?? "播放列表"
        let curator = attributes["curatorName"] as? String
        let artwork = artworkTemplate(attributes["artwork"], size: 1200).flatMap { URL(string: $0) }
        let animations = attributes["editorialVideo"] as? [String: [String: Any]]
        let motion = animations?["motionDetailSquare"]
        let tall = animations?["motionDetailTall"]
        let animatedArtwork = (motion?["video"] as? String).flatMap { URL(string: $0) }
        let artworkPoster = artworkTemplate(motion?["previewFrame"] ?? motion?["preview"], size: 1200).flatMap { URL(string: $0) } ?? artwork
        let notes = (attributes["description"] as? [String: Any])?["standard"] as? String

        let relationships = entry["relationships"] as? [String: Any]
        let trackRel = relationships?["tracks"] as? [String: Any]
        var trackEntries = trackRel?["data"] as? [[String: Any]] ?? []
        var next = trackRel?["next"] as? String
        var visited = Set<URL>()
        let tracksPath = components.path + "/tracks"
        while let link = next, !link.isEmpty, !Task.isCancelled {
            guard let url = URL(string: link, relativeTo: request.url)?.absoluteURL,
                  url.scheme == "https", url.host == request.url?.host,
                  url.path == tracksPath, visited.insert(url).inserted else { break }
            var pageRequest = request
            pageRequest.url = url
            guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: pageRequest),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let page = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = page["data"] as? [[String: Any]] else { break }
            trackEntries.append(contentsOf: entries)
            next = page["next"] as? String
        }
        guard !Task.isCancelled else { return nil }

        let tracks: [MusicSearchResult] = {
            var tracks: [MusicSearchResult] = []
            let hasPlaybackMetadata = trackEntries.contains {
                ($0["attributes"] as? [String: Any])?["playParams"] is [String: Any]
            }
            for track in trackEntries {
                guard let a = track["attributes"] as? [String: Any],
                      let trackName = a["name"] as? String else { continue }
                let portrait = (a["editorialVideo"] as? [String: [String: Any]])?["motionDetailTall"]
                tracks.append(MusicSearchResult(
                    trackId: Int(track["id"] as? String ?? ""),
                    collectionId: nil,
                    trackName: trackName,
                    collectionName: a["albumName"] as? String,
                    artistName: a["artistName"] as? String,
                    artworkUrl100: artworkTemplate(a["artwork"], size: 100),
                    trackViewUrl: a["url"] as? String,
                    collectionViewUrl: nil,
                    kind: track["type"] as? String == "music-videos" ? "musicVideo" : "song",
                    primaryGenreName: (a["genreNames"] as? [String])?.first,
                    audioTraits: (a["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                    isExplicit: (a["contentRating"] as? String)?.lowercased() == "explicit",
                    artistCredits: artistCredits(track),
                    albumID: relationshipID(track, "albums")
                        ?? (a["url"] as? String).flatMap(Self.collectionID(from:)),
                    durationMilliseconds: a["durationInMillis"] as? Int,
                    isPlayable: !(a["url"] as? String ?? "").isEmpty
                        && (!hasPlaybackMetadata || a["playParams"] is [String: Any]),
                    playbackArtworkURL: artworkTemplate(
                        (a["editorialVideo"] as? [String: [String: Any]])?["motionDetailSquare"]?["preview"] ?? a["artwork"],
                        size: 1200
                    ).flatMap { URL(string: $0) },
                    animatedArtworkURL: ((a["editorialVideo"] as? [String: [String: Any]])?["motionDetailSquare"]?["video"] as? String)
                        .flatMap { URL(string: $0) },
                    portraitPoster: artworkTemplate(portrait?["previewFrame"] ?? portrait?["preview"], size: 1200,
                                                    aspect: 0.75).flatMap { URL(string: $0) },
                    portraitVideo: (portrait?["video"] as? String).flatMap { URL(string: $0) }
                ))
            }
            return tracks
        }()

        let names = await displayNames
        return PlaylistDetail(id: id, name: names[id] ?? name, curator: curator,
                              artworkURL: artworkPoster, description: notes, tracks: tracks,
                              hasMoreTracks: next?.isEmpty == false,
                              featuredArtists: featuredArtists.map { $0.withCatalogName(names) },
                              animatedArtwork: animatedArtwork,
                              tallMotion: (tall?["video"] as? String).flatMap { URL(string: $0) },
                              tallPoster: artworkTemplate(tall?["previewFrame"] ?? tall?["preview"], size: 1200,
                                                          aspect: 0.75).flatMap { URL(string: $0) })
    }

    private func enrichPlaylistTracks(_ initialTracks: [MusicSearchResult], storefront: String,
                                      token: String) async -> [MusicSearchResult] {
        var tracks = initialTracks
        // 曲目自带的 relationships 是空的（include 对 tracks 关系无效），
        // 单独批量查一次 songs 才能拿到专辑与艺人 id，用于列表内跳转。
        let ids = tracks.compactMap { $0.trackId.map(String.init) }
        if !ids.isEmpty {
            let relations = await fetchTrackRelations(ids: ids, storefront: storefront, token: token)
            for index in tracks.indices {
                guard let key = tracks[index].trackId.map(String.init),
                      let rel = relations[key] else { continue }
                tracks[index].albumID = rel.album ?? tracks[index].albumID
                if !rel.artists.isEmpty { tracks[index].artistCredits = rel.artists }
            }
        }

        let names = await chineseCatalogNames(artistIDs: tracks.flatMap(\.artistCredits).map(\.id),
                                              storefront: storefront, token: token)
        if !names.isEmpty {
            for index in tracks.indices {
                tracks[index].artistCredits = tracks[index].artistCredits.map { credit in
                    MusicArtistCredit(id: credit.id, name: names[credit.id] ?? credit.name)
                }
            }
        }
        return tracks
    }


    /// 详情页的返回按钮统一走这里：优先退回上一级，而不是直接跳回分类墙。
    /// 清空全部详情层级，回到列表根。
    /// 切换到下载 / 设置页时调用，避免下次进搜索页直接落在旧详情里。
    func clearDetailStack() {
        qualityProbeTask?.cancel()
        detectBestQuality = false
        categoryRequest?.cancel()
        albumRequest?.cancel()
        playlistRequest?.cancel()
        artistRequest?.cancel()
        detailGeneration &+= 1
        detailStack.removeAll()
        openedPlaylist = nil
        openedAlbum = nil
        openedArtist = nil
        openedCategory = nil
        playlistError = nil
        albumError = nil
        artistError = nil
        categoryError = nil
    }

    func goBackFromDetail() {
        artistRequest?.cancel()
        detailGeneration &+= 1
        albumRequest?.cancel()
        playlistRequest?.cancel()
        qualityProbeTask?.cancel()
        detectBestQuality = false
        // 先弹出当前层，再用新的栈顶快照恢复上一页的完整内容。
        if !detailStack.isEmpty { detailStack.removeLast() }

        guard let snapshot = detailStack.last else {
            // 栈空：回到根列表。
            closePlaylist(); closeAlbum(); closeArtist(); closeCategory()
            return
        }
        // 恢复目标层，其余层清空。
        openedCategory = snapshot.category
        openedArtist = snapshot.artist
        openedPlaylist = snapshot.playlist
        openedAlbum = snapshot.album
        albumError = nil
        artistError = nil
        playlistError = nil
        // 恢复后不再处于加载态。
        isLoadingAlbum = false
        isLoadingArtist = false
        isLoadingPlaylist = false
        isLoadingCategory = false
        if let category = snapshot.category { reloadCategory(category) }
        if let artist = snapshot.artist, !artist.catalogLoadComplete { loadArtistCatalog(artistID: artist.id) }
    }

    /// 数据加载完成后回填栈顶快照，保证返回时能恢复完整内容。
    private func refreshTopSnapshot() {
        guard !detailStack.isEmpty else { return }
        switch detailStack[detailStack.count - 1].level {
        case .category: detailStack[detailStack.count - 1].category = openedCategory
        case .artist:   detailStack[detailStack.count - 1].artist = openedArtist
        case .playlist: detailStack[detailStack.count - 1].playlist = openedPlaylist
        case .album:    detailStack[detailStack.count - 1].album = openedAlbum
        }
    }

    /// 每次进入详情都保留上一页，包括同类型详情。
    private func pushDetail(_ snapshot: DetailSnapshot) {
        artistRequest?.cancel()
        detailGeneration &+= 1
        albumRequest?.cancel()
        playlistRequest?.cancel()
        qualityProbeTask?.cancel()
        detectBestQuality = false
        detailStack.append(snapshot)
    } /// 按 genre 拉排行榜专辑：比关键词搜索精确，是分类页的首选数据源。
    private func fetchGenreCharts(genreID: String, storefront: String, token: String) async -> [MusicSearchResult]? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/charts")!
        components.queryItems = [
            URLQueryItem(name: "types", value: "albums"),
            URLQueryItem(name: "genre", value: genreID),
            URLQueryItem(name: "limit", value: "24"),
            URLQueryItem(name: "l", value: "en-US"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: Any],
              let albums = results["albums"] as? [[String: Any]],
              let chart = albums.first,
              let entries = chart["data"] as? [[String: Any]] else { return nil }

        var items: [MusicSearchResult] = []
        for entry in entries {
            guard let attributes = entry["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String else { continue }
            items.append(MusicSearchResult(
                trackId: nil,
                collectionId: Int(entry["id"] as? String ?? ""),
                trackName: nil,
                collectionName: name,
                artistName: attributes["artistName"] as? String,
                artworkUrl100: artworkTemplate(attributes["artwork"], size: 300),
                trackViewUrl: nil,
                collectionViewUrl: attributes["url"] as? String,
                kind: "album",
                primaryGenreName: (attributes["genreNames"] as? [String])?.first,
                audioTraits: (attributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                isExplicit: (attributes["contentRating"] as? String)?.lowercased() == "explicit"
            ))
        }
        return items.isEmpty ? nil : items
    }

    /// 分类内容：复用搜索接口，限定只取专辑。
    private func fetchCategoryAlbums(term: String, storefront: String, token: String) async -> [MusicSearchResult]? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "types", value: "albums"),
            URLQueryItem(name: "limit", value: "24"),
            URLQueryItem(name: "l", value: "en-US"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: Any],
              let albums = (results["albums"] as? [String: Any])?["data"] as? [[String: Any]] else { return nil }

        var items: [MusicSearchResult] = []
        for entry in albums {
            guard let attributes = entry["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String else { continue }
            items.append(MusicSearchResult(
                trackId: nil,
                collectionId: Int(entry["id"] as? String ?? ""),
                trackName: nil,
                collectionName: name,
                artistName: attributes["artistName"] as? String,
                artworkUrl100: artworkTemplate(attributes["artwork"], size: 300),
                trackViewUrl: nil,
                collectionViewUrl: attributes["url"] as? String,
                kind: "album",
                primaryGenreName: (attributes["genreNames"] as? [String])?.first,
                audioTraits: (attributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                isExplicit: (attributes["contentRating"] as? String)?.lowercased() == "explicit"
            ))
        }
        return items.isEmpty ? nil : items
    }

    /// 艺人资料：一次取回基本信息、热门歌曲与专辑。
    private func fetchArtistProfile(artistID: String, storefront: String, token: String, generation: Int) async -> ArtistProfile? {
        // 一次请求拿全部视图，避免多次往返；Apple 对未知 view 会静默忽略。
        // view 名以实测有效为准：singles / featured-playlists / appears-on-albums，
        // 写错的名字 Apple 会静默忽略，返回空数组。
        let views = [
            "top-songs", "featured-albums", "full-albums", "singles",
            "live-albums", "compilation-albums", "featured-playlists", "appears-on-albums",
            "latest-release", "featured-music-videos", "top-music-videos", "similar-artists",
        ].joined(separator: ",")
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/artists/\(artistID)")!
        components.queryItems = [
            URLQueryItem(name: "views", value: views),
            URLQueryItem(name: "extend", value: "editorialVideo,editorialArtwork"),
            URLQueryItem(name: "l", value: "en-US"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 25)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let entry = entries.first else { return nil }

        let attributes = entry["attributes"] as? [String: Any] ?? [:]
        let name = attributes["name"] as? String ?? "未知艺人"
        let artwork = artworkTemplate(attributes["artwork"], size: 600).flatMap { URL(string: $0) }
        let genre = (attributes["genreNames"] as? [String])?.first
        let entryViews = entry["views"] as? [String: Any] ?? [:]

        func viewData(_ key: String) -> [[String: Any]] {
            (entryViews[key] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        }

        let editorialVideo = attributes["editorialVideo"] as? [String: Any]
        let motion = (editorialVideo?["motionArtistWide16x9"]
            ?? editorialVideo?["motionArtistFullscreen16x9"]
            ?? editorialVideo?["motionArtistSquare1x1"]) as? [String: Any]
        let video = (motion?["video"] as? String).flatMap { URL(string: $0) }
        let poster = artistArtworkURL(motion?["previewFrame"] as? [String: Any],
                                      width: 1440, height: 810, crop: "sr")
        let editorialArtwork = attributes["editorialArtwork"] as? [String: Any]
        let logoArtwork = editorialArtwork?["musicContentColorLogoTrimmed"] as? [String: Any]
        let logo = artistArtworkURL(logoArtwork, width: 640, height: 640, crop: "bb", format: "png")
        let originalLogo = artistArtworkURL(logoArtwork, width: 640, height: 640, crop: "bb")
        async let webPage = fetchArtistWebPage(artistID: artistID, storefront: storefront)
        async let chinesePage = storefront == "cn" ? nil : fetchArtistWebPage(artistID: artistID, storefront: "cn")
        var displayNames = await chineseCatalogNames(
            artistIDs: [artistID] + viewData("similar-artists").compactMap { $0["id"] as? String },
            playlistIDs: viewData("featured-playlists").compactMap { $0["id"] as? String },
            storefront: storefront, token: token
        )

        func nextPage(_ key: String) -> String? {
            (entryViews[key] as? [String: Any])?["next"] as? String
        }

        func parseTopSongs(_ entries: [[String: Any]]) -> [MusicSearchResult] {
            var topSongs: [MusicSearchResult] = []
            var seenSongs = Set<String>()
            for song in entries {
                guard let id = song["id"] as? String, seenSongs.insert(id).inserted else { continue }
                guard let songAttributes = song["attributes"] as? [String: Any],
                      let songName = songAttributes["name"] as? String else { continue }
                topSongs.append(MusicSearchResult(
                    trackId: Int(song["id"] as? String ?? ""),
                    collectionId: nil,
                    trackName: songName,
                    collectionName: songAttributes["albumName"] as? String,
                    artistName: songAttributes["artistName"] as? String,
                    artworkUrl100: artworkTemplate(songAttributes["artwork"], size: 144),
                    trackViewUrl: songAttributes["url"] as? String,
                    collectionViewUrl: nil,
                    kind: "song",
                    primaryGenreName: (songAttributes["genreNames"] as? [String])?.first,
                    audioTraits: (songAttributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                    isExplicit: (songAttributes["contentRating"] as? String)?.lowercased() == "explicit",
                    albumID: relationshipID(song, "albums"),
                    releaseYear: (songAttributes["releaseDate"] as? String).flatMap { date in
                        date.count >= 4 ? String(date.prefix(4)) : nil
                    }
                ))
            }
            return topSongs
        }

        let firstSongPage = (entryViews["top-songs"] as? [String: Any])?["data"] as? [[String: Any]] ?? []

        func makeProfile(page: ArtistWebPage?, addedCompilations: [[String: Any]] = [],
                         topSongs: [MusicSearchResult], addedAlbums: [[String: Any]] = [],
                         addedSingles: [[String: Any]] = [], addedVideos: [[String: Any]] = []) -> ArtistProfile {
            let headerMedia = ArtistHeaderMedia(
                portrait: page?.media.portrait
                    ?? artworkTemplate(attributes["artwork"], size: 1440).flatMap { URL(string: $0) }
                    ?? artwork,
                banner: poster ?? page?.media.banner,
                video: video ?? page?.media.video,
                logo: page?.media.logo ?? logo,
                alternateLogo: originalLogo,
                downloadLogo: page?.media.downloadLogo ?? originalArtistArtwork(logoArtwork, crop: "bb", format: "png"),
                downloadBackground: originalArtistArtwork(motion?["previewFrame"] as? [String: Any], crop: "sr")
                    ?? page?.media.downloadBackground,
                backgroundHex: (motion?["previewFrame"] as? [String: Any])?["bgColor"] as? String
                    ?? page?.media.backgroundHex ?? (attributes["artwork"] as? [String: Any])?["bgColor"] as? String,
                keyColorHex: page?.media.keyColorHex
            )
            // 专辑条目 → 展示模型。
            func albumItems(_ key: String, extra: [[String: Any]] = []) -> [MusicSearchResult] {
                var seen = Set<String>()
                return (viewData(key) + extra).compactMap { item in
                    guard let id = item["id"] as? String, seen.insert(id).inserted,
                          let a = item["attributes"] as? [String: Any],
                          let albumName = a["name"] as? String else { return nil }
                    return MusicSearchResult(
                        trackId: nil,
                        collectionId: Int(item["id"] as? String ?? ""),
                        trackName: nil,
                        collectionName: albumName,
                        artistName: a["artistName"] as? String,
                        artworkUrl100: artworkTemplate(a["artwork"], size: 300),
                        trackViewUrl: nil,
                        collectionViewUrl: a["url"] as? String,
                        kind: "album",
                        primaryGenreName: (a["genreNames"] as? [String])?.first,
                        audioTraits: (a["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                        isExplicit: (a["contentRating"] as? String)?.lowercased() == "explicit",
                        releaseYear: (a["releaseDate"] as? String).map { String($0.prefix(4)) },
                        editorialSummary: (a["editorialNotes"] as? [String: String])?["short"],
                        releaseCaption: a["releaseDate"] as? String,
                        trackCountCaption: (a["trackCount"] as? Int).map { "\($0) 首歌曲" }
                    )
                }
            }

            // 播放列表条目。
            func playlistItems() -> [MusicSearchResult] {
                viewData("featured-playlists").compactMap { item in
                    guard let a = item["attributes"] as? [String: Any],
                          let listName = a["name"] as? String else { return nil }
                    return MusicSearchResult(
                        trackId: nil,
                        collectionId: nil,
                        trackName: nil,
                        collectionName: (item["id"] as? String).flatMap { displayNames[$0] } ?? listName,
                        artistName: a["curatorName"] as? String,
                        artworkUrl100: artworkTemplate(a["artwork"], size: 300),
                        trackViewUrl: nil,
                        collectionViewUrl: a["url"] as? String,
                        kind: "playlist",
                        primaryGenreName: nil,
                        audioTraits: (a["audioTraits"] as? [String] ?? []).map { $0.lowercased() }
                    )
                }
            }

            // 按发行时间倒序，网页版也是新作在前。
            func newestFirst(_ items: [MusicSearchResult], _ entries: [[String: Any]]) -> [MusicSearchResult] {
                var releaseDates: [String: String] = [:]
                for entry in entries {
                    guard let key = entry["id"] as? String else { continue }
                    // 同一 id 可能重复出现，直接覆盖即可，避免 Dictionary(uniqueKeysWithValues:) 崩溃。
                    releaseDates[key] = (entry["attributes"] as? [String: Any])?["releaseDate"] as? String
                }
                return items.sorted { lhs, rhs in
                    let l = releaseDates[String(lhs.collectionId ?? 0)] ?? ""
                    let r = releaseDates[String(rhs.collectionId ?? 0)] ?? ""
                    return l > r
                }
            }

            func artistShelfItems(_ entries: [[String: Any]], isVideo: Bool) -> [MusicSearchResult] {
                var seen = Set<String>()
                return entries.compactMap { entry in
                    guard let id = entry["id"] as? String, seen.insert(id).inserted,
                          let attributes = entry["attributes"] as? [String: Any],
                          let name = attributes["name"] as? String else { return nil }
                    return MusicSearchResult(
                        trackId: isVideo ? Int(id) : nil,
                        collectionId: nil,
                        trackName: name,
                        collectionName: nil,
                        artistName: attributes["artistName"] as? String,
                        artworkUrl100: artworkTemplate(attributes["artwork"], size: 360),
                        trackViewUrl: attributes["url"] as? String,
                        collectionViewUrl: nil,
                        kind: isVideo ? "musicVideo" : "artist",
                        primaryGenreName: nil,
                        artistID: isVideo ? nil : id,
                        releaseYear: (attributes["releaseDate"] as? String).map { String($0.prefix(4)) }
                    )
                }
            }

            let singles = viewData("singles") + addedSingles
            let fullAlbumEntries = viewData("full-albums") + addedAlbums
            let fullAlbums = newestFirst(albumItems("full-albums", extra: addedAlbums), fullAlbumEntries)
            let singlesAndEPs = newestFirst(albumItems("singles", extra: addedSingles), singles)
            let additionalEntries = addedAlbums + addedSingles

            let liveAlbums = albumItems("live-albums")
            let catalogFeatured = albumItems("featured-albums")
            var albumTraits: [Int: [String]] = [:]
            let catalogEntries = entryViews.values.compactMap { ($0 as? [String: Any])?["data"] as? [[String: Any]] }
            for entry in catalogEntries.flatMap({ $0 }) + additionalEntries + addedCompilations {
                guard entry["type"] as? String == "albums",
                      let id = (entry["id"] as? String).flatMap(Int.init),
                      let attributes = entry["attributes"] as? [String: Any],
                      let traits = attributes["audioTraits"] as? [String], !traits.isEmpty else { continue }
                albumTraits[id] = traits
            }
            func withCatalogTraits(_ album: MusicSearchResult) -> MusicSearchResult {
                var album = album
                if album.audioTraits.isEmpty, let id = album.collectionId, let traits = albumTraits[id] {
                    album.audioTraits = traits
                }
                return album
            }
            let compilations = page?.compilations?.map(withCatalogTraits)
                ?? albumItems("compilation-albums", extra: addedCompilations)
            let featuredAlbums = page?.essentials?.map(withCatalogTraits) ?? catalogFeatured
            let playlists = playlistItems()
            let appearsOn = albumItems("appears-on-albums")

            let catalogVideos = artistShelfItems(viewData("featured-music-videos")
                + viewData("top-music-videos") + addedVideos, isVideo: true)
            var seenVideos = Set<String>()
            let videos = ((page?.videos ?? []) + catalogVideos).filter { video in
                seenVideos.insert(video.trackId.map(String.init) ?? video.url).inserted
            }

            return ArtistProfile(
                id: artistID, name: displayNames[artistID] ?? name, artworkURL: artwork, genre: genre,
                topSongs: topSongs,
                featuredAlbums: featuredAlbums,
                albums: fullAlbums,
                singlesAndEPs: singlesAndEPs,
                liveAlbums: liveAlbums,
                compilations: compilations,
                playlists: playlists,
                appearsOn: appearsOn,
                headerMedia: headerMedia,
                latestRelease: page?.featured.map(withCatalogTraits) ?? albumItems("latest-release").first ?? newestFirst(fullAlbums + singlesAndEPs,
                    fullAlbumEntries + singles).first,
                musicVideos: videos,
                moreToSee: (page?.moreToSee ?? []).map { $0.withCatalogName(displayNames) },
                similarArtists: (page?.similar ?? artistShelfItems(viewData("similar-artists"), isVideo: false))
                    .map { $0.withCatalogName(displayNames) },
                origin: attributes["origin"] as? String,
                birthDate: attributes["birthDate"] as? String
            )
        }

        guard !Task.isCancelled, generation == detailGeneration else { return nil }
        openedArtist = makeProfile(page: nil, topSongs: parseTopSongs(firstSongPage))
        isLoadingArtist = false
        refreshTopSnapshot()

        let songPages = Task {
            _ = await fetchArtistPages(next: nextPage("top-songs"), request: request, onPage: { entries in
                guard !Task.isCancelled, generation == self.detailGeneration, var profile = self.openedArtist,
                      profile.id == artistID else { return false }
                let songs = parseTopSongs(firstSongPage + entries)
                if songs.count > profile.topSongs.count {
                    profile.topSongs = songs
                    self.openedArtist = profile
                    self.refreshTopSnapshot()
                }
                return true
            })
        }
        defer { songPages.cancel() }

        var incomplete = false
        // Each collection has its own pagination cursor. Only pages within a collection are serial.
        var addedSingles: [[String: Any]] = []
        let singlesTask = Task {
            addedSingles = await fetchArtistPages(next: nextPage("singles"), request: request, onFailure: { incomplete = true })
        }
        defer { singlesTask.cancel() }
        let addedAlbums = await fetchArtistPages(next: nextPage("full-albums"), request: request, onFailure: { incomplete = true })
        guard !Task.isCancelled, generation == detailGeneration else { return nil }
        await singlesTask.value
        guard !Task.isCancelled, generation == detailGeneration else { return nil }
        if let songs = openedArtist?.topSongs {
            openedArtist = makeProfile(page: nil, topSongs: songs, addedAlbums: addedAlbums, addedSingles: addedSingles)
            refreshTopSnapshot()
        }
        guard let currentSongs = openedArtist?.topSongs else { return nil }
        openedArtist = makeProfile(page: nil, topSongs: currentSongs, addedAlbums: addedAlbums,
                                   addedSingles: addedSingles)
        refreshTopSnapshot()

        let page = await webPage
        let webArtistIDs = ((page?.similar ?? []) + (page?.moreToSee ?? []))
            .filter { $0.kind == "artist" }.compactMap(\.resolvedArtistID)
        let webNames = await chineseCatalogNames(artistIDs: webArtistIDs.filter { displayNames[$0] == nil },
                                                storefront: storefront, token: token)
        displayNames.merge(webNames, uniquingKeysWith: { current, _ in current })
        guard !Task.isCancelled, generation == detailGeneration, let songs = openedArtist?.topSongs else { return nil }
        openedArtist = makeProfile(page: page, topSongs: songs, addedAlbums: addedAlbums,
                                   addedSingles: addedSingles)
        refreshTopSnapshot()

        let localizedPage = await chinesePage
        guard !Task.isCancelled, generation == detailGeneration else { return nil }
        if let localized = localizedPage?.essentials {
            var summaries: [Int: String] = [:]
            for album in localized {
                if let id = album.collectionId, let summary = album.editorialSummary,
                   isLocalizedNote(summary, storefront: "cn") {
                    summaries[id] = summary
                }
            }
            if var profile = openedArtist {
                profile.featuredAlbums = profile.featuredAlbums.map { album in
                    var album = album
                    album.editorialSummary = album.collectionId.flatMap { summaries[$0] } ?? album.editorialSummary
                    return album
                }
                openedArtist = profile
                refreshTopSnapshot()
            }
        }

        let addedCompilations = page?.compilations == nil
            ? await fetchArtistPages(next: nextPage("compilation-albums"), request: request) : []
        guard !Task.isCancelled, generation == detailGeneration else { return nil }
        var videosURL = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        videosURL.path += "/music-videos"
        videosURL.queryItems = [URLQueryItem(name: "limit", value: "100"),
                                URLQueryItem(name: "l", value: "en-US")]
        let addedVideos = await fetchArtistPages(next: videosURL.url?.absoluteString, request: request)
        guard !Task.isCancelled, generation == detailGeneration else { return nil }
        await songPages.value
        guard !Task.isCancelled, generation == detailGeneration, let currentArtist = openedArtist else { return nil }
        var profile = makeProfile(page: page, addedCompilations: addedCompilations, topSongs: currentArtist.topSongs,
                                  addedAlbums: addedAlbums, addedSingles: addedSingles, addedVideos: addedVideos)
        let localizedSummaries = Dictionary(currentArtist.featuredAlbums.compactMap { album in
            album.editorialSummary.map { (album.id, $0) }
        }, uniquingKeysWith: { first, _ in first })
        profile.featuredAlbums = profile.featuredAlbums.map { album in
            var album = album
            album.editorialSummary = localizedSummaries[album.id] ?? album.editorialSummary
            return album
        }
        profile.catalogLoadComplete = !incomplete
        if incomplete { artistError = "部分作品加载失败" }
        return profile
    }

    private struct ArtistWebPage {
        let media: ArtistHeaderMedia
        let featured: MusicSearchResult?
        let essentials: [MusicSearchResult]?
        let compilations: [MusicSearchResult]?
        let videos: [MusicSearchResult]?
        let similar: [MusicSearchResult]?
        let moreToSee: [MusicSearchResult]?
    }

    private var squarePosters: [String: URL] = [:]
    private var tallPosters: [String: URL] = [:]
    private var checkedPosters = Set<String>()

    func loadCollectionPoster(for id: String, playlist: Bool, tall: Bool) async {
        let kind = playlist ? "playlist" : "album"
        let storefront = await catalogStorefront()
        let key = "\(storefront)/\(kind)/\(id)"
        if !checkedPosters.contains(key) {
            let url = URL(string: "https://music.apple.com")!
                .appendingPathComponent(storefront).appendingPathComponent(kind).appendingPathComponent(id)
            guard let sections = await webSections(url), !Task.isCancelled else { return }
            let entries = sections.compactMap { $0["items"] as? [[String: Any]] }.joined()
            guard let header = entries.first(where: {
                guard let headerID = $0["id"] as? String else { return false }
                return headerID == id || headerID.hasSuffix(" - " + id)
            }) else { return }
            func preview(_ field: String, _ shape: String) -> Any? {
                let artwork = header[field] as? [String: Any]
                let dictionary = artwork?["dictionary"] as? [String: Any]
                let motion = dictionary?[shape] as? [String: Any]
                return motion?["previewFrame"] ?? motion?["preview"]
            }
            func imageURL(_ raw: Any?, aspect: CGFloat) -> URL? {
                guard let path = artworkTemplate(raw, size: 1200, aspect: aspect),
                      let image = URL(string: path), image.scheme == "https",
                      image.host?.hasSuffix(".mzstatic.com") == true else { return nil }
                return image
            }
            squarePosters[key] = imageURL(preview("videoArtwork", "motionDetailSquare"), aspect: 1)
            let still = header["tallArtwork"] as? [String: Any]
            tallPosters[key] = imageURL(preview("tallVideoArtwork", "motionDetailTall"), aspect: 0.75)
                ?? imageURL(still?["dictionary"], aspect: 0.75)
            checkedPosters.insert(key)
        }
        guard !Task.isCancelled else { return }
        if !playlist, openedAlbum?.id == id, openedAlbum?.squarePosterURL == nil,
           let square = squarePosters[key], !tall || tallPosters[key] == nil {
            openedAlbum?.squarePosterURL = square
            refreshTopSnapshot()
        }
        guard tall, let image = tallPosters[key] else { return }
        if playlist {
            guard openedPlaylist?.id == id, openedPlaylist?.tallPoster == nil else { return }
            openedPlaylist?.tallPoster = image
        } else {
            guard openedAlbum?.id == id, openedAlbum?.tallPosterURL == nil else { return }
            openedAlbum?.tallPosterURL = image
        }
        refreshTopSnapshot()
    }

    private func webSections(_ url: URL) async -> [[String: Any]]? {
        let request = URLRequest(url: url, timeoutInterval: 8)
        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.pathComponents.dropFirst().first == url.pathComponents.dropFirst().first,
              let html = String(data: data, encoding: .utf8),
              let script = html.range(of: #"id="serialized-server-data">"#),
              let end = html.range(of: "</script>", range: script.upperBound..<html.endIndex),
              let root = try? JSONSerialization.jsonObject(with: Data(html[script.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              let pages = root["data"] as? [[String: Any]] else { return nil }

        let sections = pages.flatMap { ($0["data"] as? [String: Any])?["sections"] as? [[String: Any]] ?? [] }
        return sections
    }

    private func fetchArtistWebPage(artistID: String, storefront: String) async -> ArtistWebPage? {
        // The public artist page supplies the editorial artwork and logo used by Apple Music on the web.
        let url = URL(string: "https://music.apple.com")!
            .appendingPathComponent(storefront).appendingPathComponent("artist").appendingPathComponent(artistID)
        guard let sections = await webSections(url) else { return nil }
        guard let header = sections.lazy.compactMap({ $0["items"] as? [[String: Any]] })
            .joined().first(where: { $0["id"] as? String == artistID && $0.keys.contains("circleArtwork") })
        else { return nil }

        let portrait = header["circleArtwork"] as? [String: Any]
        let wide = header["wideArtwork"] as? [String: Any]
        let wideVideo = (header["wideVideoArtwork"] as? [String: Any])?["dictionary"] as? [String: Any]
        let motion = (wideVideo?["motionArtistWide16x9"] ?? wideVideo?["motionArtistFullscreen16x9"]) as? [String: Any]
        let poster = motion?["previewFrame"] as? [String: Any]
        let logo = (header["artistLogo"] as? [String: Any])?["dictionary"] as? [String: Any]

        let media = ArtistHeaderMedia(
            portrait: artistArtworkURL(portrait?["dictionary"] as? [String: Any], width: 1440, height: 1440,
                                 crop: portrait?["cropStyle"] as? String ?? "sr"),
            banner: artistArtworkURL(poster, width: 1440, height: 810, crop: "sr")
                ?? artistArtworkURL(wide?["dictionary"] as? [String: Any], width: 1440, height: 810,
                              crop: wide?["cropStyle"] as? String ?? "sr"),
            video: (motion?["video"] as? String).flatMap { URL(string: $0) },
            logo: artistArtworkURL(logo, width: 640, height: 640, crop: "bb", format: "png"),
            downloadLogo: originalArtistArtwork(logo, crop: "bb", format: "png"),
            downloadBackground: originalArtistArtwork(poster ?? wide?["dictionary"] as? [String: Any], crop: "sr")
                ?? originalArtistArtwork(portrait?["dictionary"] as? [String: Any], crop: "sr"),
            backgroundHex: (poster ?? wide?["dictionary"] as? [String: Any])?["bgColor"] as? String,
            keyColorHex: header["keyColor"] as? String
        )
        func items(_ marker: String) -> [[String: Any]]? {
            sections.first { ($0["id"] as? String)?.contains(".marker." + marker + "-") == true }?["items"]
                as? [[String: Any]]
        }

        func card(_ item: [String: Any]) -> MusicSearchResult? {
            let square = item["squareLockup"] as? [String: Any] ?? item
            let horizontal = item["horizontalLockup"] as? [String: Any]
            let descriptor = square["contentDescriptor"] as? [String: Any]
            let detail = square["detailText"] as? [String: Any]
            let titles = square["titleLinks"] as? [[String: Any]]
            let subtitles = square["subtitleLinks"] as? [[String: Any]]
            guard let id = square["id"] as? String,
                  let name = (square["title"] ?? titles?.first?["title"] ?? detail?["title"]) as? String,
                  let kind = descriptor?["kind"] as? String,
                  let url = descriptor?["url"] as? String,
                  ["album", "artist", "musicVideo", "artistUploadedVideo"].contains(kind) else { return nil }
            let artwork = square["artwork"] as? [String: Any]
            let year = (subtitles?.first?["title"] ?? detail?["headline"]) as? String
            let yearRange = year?.range(of: #"\b[12][0-9]{3}\b"#, options: .regularExpression)
            let heading = (square["heading"] as? String)?.lowercased()
            let isPinned = heading?.contains("pinned") == true || heading?.contains("spotlight") == true
                || heading?.contains("艺人置顶") == true
            let isLatest = heading?.contains("latest release") == true || heading?.contains("最新发行") == true
            return MusicSearchResult(
                trackId: kind == "musicVideo" ? Int(id) : nil,
                collectionId: kind == "album" ? Int(id) : nil,
                trackName: kind == "album" ? nil : name,
                collectionName: kind == "album" ? name : nil,
                artistName: kind == "musicVideo" ? header["title"] as? String : nil,
                artworkUrl100: artistArtworkURL(artwork?["dictionary"] as? [String: Any],
                                               width: 380, height: kind.hasSuffix("Video") ? 214 : 380,
                                               crop: artwork?["cropStyle"] as? String ?? "sr")?.absoluteString,
                trackViewUrl: kind == "album" ? nil : url,
                collectionViewUrl: kind == "album" ? url : nil,
                kind: kind,
                primaryGenreName: nil,
                isExplicit: (square["showExplicitBadge"] ?? detail?["showExplicitBadge"]) as? Bool ?? false,
                artistID: kind == "artist" ? id : nil,
                releaseYear: yearRange.flatMap { range in year.map { String($0[range]) } },
                editorialSummary: horizontal?["subtitle"] as? String,
                shelfHeading: isPinned ? "艺人置顶" : isLatest ? "最新发行" : nil,
                releaseCaption: detail?["headline"] as? String,
                trackCountCaption: detail?["subtitle"] as? String
            )
        }

        let featured = items("shelfgroup.FeaturedContent.TopSongs")?.first?["featuredContent"] as? [String: Any]
        return ArtistWebPage(
            media: media,
            featured: featured.flatMap(card).flatMap { $0.shelfHeading == nil ? nil : $0 },
            essentials: items("Essentials")?.compactMap(card),
            compilations: items("CompilationAlbums")?.compactMap(card),
            videos: items("MusicVideos")?.compactMap(card),
            similar: items("SimilarArtists")?.compactMap(card),
            moreToSee: items("MoreToSee")?.compactMap(card)
        )

    }

    private func originalArtistArtwork(_ artwork: [String: Any]?, crop: String, format: String = "jpg") -> URL? {
        guard let artwork, let width = artwork["width"] as? Int, let height = artwork["height"] as? Int,
              width > 0, height > 0 else { return nil }
        return artistArtworkURL(artwork, width: width, height: height, crop: crop, format: format)
    }

    private func artistArtworkURL(_ artwork: [String: Any]?, width: Int, height: Int,
                                  crop: String, format: String = "jpg") -> URL? {
        guard let template = artwork?["url"] as? String else { return nil }
        let resolved = template
            .replacingOccurrences(of: "{w}", with: String(width))
            .replacingOccurrences(of: "{h}", with: String(height))
            .replacingOccurrences(of: "{c}", with: crop)
            .replacingOccurrences(of: "{f}", with: format)
        guard let url = URL(string: resolved) else { return nil }
        if format == "png", url.pathExtension.lowercased() == "jpg" {
            return url.deletingPathExtension().appendingPathExtension("png")
        }
        return url
    }

    private func fetchArtistPages(
        next: String?, request: URLRequest,
        onFailure: (() -> Void)? = nil,
        onPage: (([[String: Any]]) -> Bool)? = nil
    ) async -> [[String: Any]] {
        guard let baseURL = request.url else { return [] }
        var next = next
        var pageBase = baseURL
        var visited = Set<URL>()
        var collected: [[String: Any]] = []
        while !Task.isCancelled, let path = next,
              let url = URL(string: path, relativeTo: pageBase)?.absoluteURL,
              url.scheme == baseURL.scheme, url.host == baseURL.host,
              visited.insert(url).inserted {
            var pageRequest = request
            pageRequest.url = url
            guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: pageRequest),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = root["data"] as? [[String: Any]] else { break }
            pageBase = url
            collected.append(contentsOf: entries)
            if onPage?(collected) == false { break }
            next = root["next"] as? String
        }
        if next != nil && !Task.isCancelled { onFailure?() }
        return collected
    }

    /// 打开歌曲下载悬浮窗：先拉档位，再弹出「品质 / 歌词 / 元数据」。
    func openDownloadVariants(track: MusicAlbumDetail.Track, album: MusicAlbumDetail) {
        variantTrack = track
        variantAlbum = album
        isAlbumVariantsMode = false
        loadAudioProfileIfNeeded(trackID: track.id)
        downloadVariantsPresented = true
    }

    /// 打开「下载其他品质」悬浮窗：聚合整张专辑所有曲目的档位，只显示音乐。
    func openAlbumVariants(album: MusicAlbumDetail) {
        variantAlbum = album
        variantTrack = album.tracks.first
        isAlbumVariantsMode = true
        isLoadingAudioProfile = true
        albumCategories = []
        downloadVariantsPresented = true

        Task {
            defer { isLoadingAudioProfile = false }
            // 并行解析所有曲目档位。
            var profiles: [TrackAudioProfile] = []
            for track in album.tracks {
                if Task.isCancelled { return }
                if let profile = await fetchAudioProfile(trackID: track.id) {
                    profiles.append(profile)
                    albumProfiles[track.id] = profile
                }
            }
            albumCategories = TrackAudioProfile.categories(from: profiles)
            if let first = profiles.first { audioProfile = first }
            if albumCategories.isEmpty {
                append("未获取到任何音频档位信息")
            }
        }
    }

    /// 按某个档位下载整张专辑：只下载支持该档位的曲目。
    func enqueueAlbumVariant(album: MusicAlbumDetail, variant: AudioVariant) {
        let jobKind: MusicDownloadJob.Kind
        switch variant.kind {
        case .atmos, .ac3: jobKind = .atmos
        case .alac: jobKind = .alac
        case .aac: jobKind = .aac
        }
        var downloaded = 0
        for track in album.tracks {
            guard let profile = albumProfiles[track.id] else { continue }
            // 找到该曲目里与目标档位匹配（同 groupID）的变体。
            guard profile.variants.contains(where: { $0.groupID == variant.groupID }) else { continue }
            enqueue(title: track.title, artist: track.artist,
                    artworkURL: album.artworkURL, url: track.url,
                    kind: jobKind, includeLyrics: false,
                    variant: variant)
            downloaded += 1
        }
        if downloaded == 0 {
            append("该专辑没有支持此档位的曲目")
        }
    }

    private func loadAudioProfileIfNeeded(trackID: String) {
        guard audioProfileTrackID != trackID || audioProfile == nil else { return }
        audioProfileTrackID = trackID
        audioProfile = nil
        credits = []
        isLoadingAudioProfile = true
        Task {
            defer { isLoadingAudioProfile = false }
            // 档位与制作人员并行拉取。
            async let profileTask = fetchAudioProfile(trackID: trackID)
            async let creditsTask = fetchCredits(trackID: trackID)
            let (profile, fetchedCredits) = await (profileTask, creditsTask)
            if let profile {
                audioProfile = profile
            } else {
                append("无法获取音频档位信息")
            }
            if let fetchedCredits {
                credits = fetchedCredits
            }
        }
    }

    func albumForPlayback(id: String, title: String, artist: String?, artworkURL: URL?,
                          refresh: Bool = false) async -> MusicAlbumDetail? {
        if !refresh, let openedAlbum, openedAlbum.id == id { return openedAlbum }
        let storefront = await catalogStorefront()
        if !refresh, let cached = albumDetails.object(forKey: "\(storefront):\(id)" as NSString) { return cached.detail }
        if let token = catalogToken(),
           let album = await fetchAlbumViaAPI(collectionID: id, storefront: storefront, token: token) {
            return album
        }
        guard !Task.isCancelled else { return nil }
        return await fetchAlbumViaLookup(collectionID: id, storefront: storefront, name: title, artist: artist, artworkURL: artworkURL)
    }

    private func fetchAlbumViaAPI(collectionID: String, storefront: String, token: String) async -> MusicAlbumDetail? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/albums/\(collectionID)")!
        components.queryItems = [
            // 带上 artists 关系，专辑页的歌手名才能点击跳转。
            URLQueryItem(name: "include", value: "tracks,artists"),
            URLQueryItem(name: "extend", value: "editorialVideo,extendedAssetUrls"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let album = entries.first,
              let attributes = album["attributes"] as? [String: Any] else { return nil }

        let tracks = (album["relationships"] as? [String: Any])
            .flatMap { $0["tracks"] as? [String: Any] }
            .flatMap { $0["data"] as? [[String: Any]] } ?? []

        let hasPlaybackMetadata = tracks.contains {
            ($0["attributes"] as? [String: Any])?["playParams"] is [String: Any]
        }
        var items: [MusicAlbumDetail.Track] = []
        for (index, track) in tracks.enumerated() {
            guard let trackAttributes = track["attributes"] as? [String: Any],
                  let name = trackAttributes["name"] as? String else { continue }
            items.append(MusicAlbumDetail.Track(
                id: track["id"] as? String ?? "\(index)",
                number: trackAttributes["trackNumber"] as? Int ?? index + 1,
                disc: trackAttributes["discNumber"] as? Int ?? 1,
                title: name,
                durationMilliseconds: trackAttributes["durationInMillis"] as? Int ?? 0,
                audioTraits: (trackAttributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                url: trackAttributes["url"] as? String ?? "",
                artist: trackAttributes["artistName"] as? String ?? (attributes["artistName"] as? String ?? ""),
                isExplicit: (trackAttributes["contentRating"] as? String)?.lowercased() == "explicit",
                isVideo: track["type"] as? String == "music-videos"
                    || (trackAttributes["playParams"] as? [String: Any])?["kind"] as? String == "musicVideo",
                artistCredits: artistCredits(track),
                isPlayable: !(trackAttributes["url"] as? String ?? "").isEmpty
                    && (!hasPlaybackMetadata || trackAttributes["playParams"] is [String: Any])
            ))
        }
        guard !items.isEmpty else { return nil }

        // 专辑页封面用 1200px，避免放大发虚。
        let staticArtwork = artworkTemplate(attributes["artwork"], size: 1200).flatMap { URL(string: $0) }
        // 动态封面：1:1 与 3:4 两种尺寸，下载时都要。
        let editorial = attributes["editorialVideo"] as? [String: Any]
        let motion = (editorial?["motionDetailSquare"] as? [String: Any])?["video"] as? String
        let animated = motion.flatMap { URL(string: $0) }
        let tallMotion = (editorial?["motionDetailTall"] as? [String: Any])?["video"] as? String
        let animatedTall = tallMotion.flatMap { URL(string: $0) }
        func poster(_ key: String, aspect: CGFloat) -> URL? {
            guard let entry = editorial?[key] as? [String: Any] else { return nil }
            for field in ["previewFrame", "preview"] {
                if let path = artworkTemplate(entry[field], size: 1200, aspect: aspect),
                   let url = URL(string: path) { return url }
            }
            return nil
        }
        let squarePoster = poster("motionDetailSquare", aspect: 1)
        let artwork = squarePoster ?? staticArtwork

        // 其他版本由 fetchOtherVersions 单独异步加载，主请求不再等待。

        return MusicAlbumDetail(
            id: collectionID,
            name: attributes["name"] as? String ?? "",
            artist: attributes["artistName"] as? String ?? "",
            artistCredits: artistCredits(album),
            artworkURL: artwork,
            animatedVideoURL: animated,
            animatedTallURL: animatedTall,
            squarePosterURL: squarePoster,
            tallPosterURL: poster("motionDetailTall", aspect: 0.75),
            stillArtworkURL: staticArtwork,
            genre: (attributes["genreNames"] as? [String])?.first,
            releaseDate: attributes["releaseDate"] as? String,
            copyright: attributes["copyright"] as? String,
            isExplicit: (attributes["contentRating"] as? String)?.lowercased() == "explicit",
            audioTraits: (attributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
            tracks: items,
            otherVersions: []
        )
    }

    private func fetchMoreByArtist(artistID: String?, collectionID: String, storefront: String,
                                   token: String) async -> [MusicSearchResult] {
        guard let artistID else { return [] }
        let entries = await albumShelfEntries(path: "/artists/\(artistID)/albums",
                                              query: [URLQueryItem(name: "limit", value: "25")],
                                              storefront: storefront, token: token)
        return albumShelfCards(entries, excludingAlbum: collectionID)
    }

    private func fetchAlbumRecommendations(collectionID: String, storefront: String, token: String)
        async -> (playlists: [MusicSearchResult], albums: [MusicSearchResult]) {
        let entries = await albumShelfEntries(path: "/albums/\(collectionID)",
                                              query: [URLQueryItem(name: "views", value: "appears-on,related-albums")],
                                              storefront: storefront, token: token)
        let views = entries.first?["views"] as? [String: Any]
        func cards(_ key: String) -> [MusicSearchResult] {
            let view = views?[key] as? [String: Any]
            return albumShelfCards(view?["data"] as? [[String: Any]] ?? [], excludingAlbum: collectionID)
        }
        let playlists = cards("appears-on")
        let albums = cards("related-albums")
        let names = await chineseCatalogNames(playlistIDs: (playlists + albums).compactMap(\.playlistID),
                                              storefront: storefront, token: token)
        return (playlists.map { $0.withCatalogName(names) }, albums.map { $0.withCatalogName(names) })
    }

    fileprivate func musicVideoCatalog(id: String) async -> (metadata: String, more: [MusicSearchResult], related: [MusicSearchResult]) {
        guard let token = catalogToken() else { return ("", [], []) }
        let storefront = await catalogStorefront()
        let entries = await albumShelfEntries(path: "/music-videos/\(id)", query: [
            URLQueryItem(name: "include", value: "artists"),
            URLQueryItem(name: "views", value: "more-by-artist,more-in-genre")
        ], storefront: storefront, token: token)
        guard let entry = entries.first else { return ("", [], []) }
        let attributes = entry["attributes"] as? [String: Any]
        let year = (attributes?["releaseDate"] as? String).map { String($0.prefix(4)) }
        let genre = (attributes?["genreNames"] as? [String])?.first
        let views = entry["views"] as? [String: Any]
        func cards(_ key: String) -> [MusicSearchResult] {
            let view = views?[key] as? [String: Any]
            let rows = view?["data"] as? [[String: Any]] ?? []
            var seen = Set<String>()
            return rows.compactMap { row in
                guard let rawID = row["id"] as? String, rawID != id, let videoID = Int(rawID),
                      let info = row["attributes"] as? [String: Any],
                      let title = info["name"] as? String, let url = info["url"] as? String,
                      seen.insert(rawID).inserted else { return nil }
                return MusicSearchResult(trackId: videoID, collectionId: nil, trackName: title,
                                         collectionName: nil, artistName: info["artistName"] as? String,
                                         artworkUrl100: artworkTemplate(info["artwork"], size: 480, aspect: 16.0 / 9.0),
                                         trackViewUrl: url, collectionViewUrl: nil, kind: "musicVideo", primaryGenreName: nil)
            }
        }
        return ([genre, year].compactMap { $0 }.joined(separator: " · "), cards("more-by-artist"), cards("more-in-genre"))
    }

    private func albumShelfEntries(path: String, query: [URLQueryItem], storefront: String,
                                   token: String) async -> [[String: Any]] {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)")!
        components.path += path
        components.queryItems = query
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [] }
        return root["data"] as? [[String: Any]] ?? []
    }

    /// 按原曲库的条目 ID 查 Apple 提供的简体中文显示名。
    private func chineseCatalogNames(artistIDs: [String] = [], playlistIDs: [String] = [],
                                     storefront: String, token: String?) async -> [String: String] {
        guard !MusicCatalogRequests.prefersEnglish, storefront != "cn", let token else { return [:] }
        let artists = Set(artistIDs.filter { Int($0) != nil }).sorted()
        let playlists = Set(playlistIDs.filter { $0.hasPrefix("pl.") }).sorted()
        let batchSize = 25
        var names: [String: String] = [:]
        for start in stride(from: 0, to: max(artists.count, playlists.count), by: batchSize) {
            guard !Task.isCancelled else { break }
            var query = [
                URLQueryItem(name: "l", value: "zh-Hans-CN"),
                URLQueryItem(name: "omit[resource]", value: "relationships,views"),
            ]
            for (type, ids) in [("artists", artists), ("playlists", playlists)] where start < ids.count {
                let batch = ids[start..<min(start + batchSize, ids.count)]
                query.append(URLQueryItem(name: "ids[\(type)]", value: batch.joined(separator: ",")))
                query.append(URLQueryItem(name: "fields[\(type)]", value: "name"))
            }
            let entries = await albumShelfEntries(path: "", query: query, storefront: "cn", token: token)
            for entry in entries {
                guard let id = entry["id"] as? String,
                      let attributes = entry["attributes"] as? [String: Any],
                      let name = attributes["name"] as? String,
                      !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                names[id] = name
            }
        }
        return names
    }

    private func albumShelfCards(_ entries: [[String: Any]], excludingAlbum: String) -> [MusicSearchResult] {
        var seen = Set<String>()
        return entries.compactMap { entry in
            guard let type = entry["type"] as? String, type == "albums" || type == "playlists",
                  let id = entry["id"] as? String,
                  let attributes = entry["attributes"] as? [String: Any],
                  let name = attributes["name"] as? String,
                  let url = attributes["url"] as? String else { return nil }
            let isPlaylist = type == "playlists"
            guard isPlaylist ? id.hasPrefix("pl.") : (id != excludingAlbum && Int(id) != nil),
                  seen.insert(id).inserted else { return nil }
            let year = (attributes["releaseDate"] as? String).map { String($0.prefix(4)) }
            return MusicSearchResult(
                trackId: nil, collectionId: isPlaylist ? nil : Int(id), trackName: nil,
                collectionName: name, artistName: attributes[isPlaylist ? "curatorName" : "artistName"] as? String,
                artworkUrl100: artworkTemplate(attributes["artwork"], size: 360),
                trackViewUrl: nil, collectionViewUrl: url, kind: isPlaylist ? "playlist" : "album",
                primaryGenreName: nil, audioTraits: attributes["audioTraits"] as? [String] ?? [],
                isExplicit: attributes["contentRating"] as? String == "explicit", releaseYear: year)
        }
    }

    /// 其他版本独立请求：Apple 侧对 views=other-versions 计算很慢（实测约 4 秒），
    /// 单独拉取避免拖慢专辑页首屏。
    private func fetchOtherVersions(collectionID: String, storefront: String, token: String) async -> [MusicAlbumDetail.OtherVersion]? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/albums/\(collectionID)")!
        components.queryItems = [
            URLQueryItem(name: "views", value: "other-versions"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let album = entries.first,
              let views = album["views"] as? [String: Any],
              let other = views["other-versions"] as? [String: Any],
              let versionList = other["data"] as? [[String: Any]] else { return nil }

        var versions: [MusicAlbumDetail.OtherVersion] = []
        for entry in versionList {
            let va = entry["attributes"] as? [String: Any]
            guard let vid = entry["id"] as? String,
                  let vname = va?["name"] as? String else { continue }
            versions.append(MusicAlbumDetail.OtherVersion(
                id: vid,
                name: vname,
                artistName: va?["artistName"] as? String,
                isExplicit: (va?["contentRating"] as? String)?.lowercased() == "explicit",
                artworkURL: artworkTemplate(va?["artwork"], size: 1200).flatMap { URL(string: $0) },
                url: va?["url"] as? String ?? "",
                trackCount: va?["trackCount"] as? Int ?? 0
            ))
        }
        return versions
    }

    /// 回退路径：iTunes lookup 没有 audioTraits 与动态封面，但足以列出曲目。
    private func fetchAlbumViaLookup(collectionID: String, storefront: String, name: String,
                                     artist: String?, artworkURL: URL?) async -> MusicAlbumDetail? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [
            URLQueryItem(name: "id", value: collectionID),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "200"),
            URLQueryItem(name: "country", value: storefront),
        ]
        guard let url = components.url,
              let (data, _) = try? await MusicCatalogRequests.shared.data(for: URLRequest(url: url)),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [[String: Any]] else { return nil }

        var items: [MusicAlbumDetail.Track] = []
        for entry in results {
            guard (entry["wrapperType"] as? String) == "track",
                  let id = entry["trackId"] as? Int,
                  let title = entry["trackName"] as? String else { continue }
            items.append(MusicAlbumDetail.Track(
                id: String(id),
                number: entry["trackNumber"] as? Int ?? items.count + 1,
                disc: entry["discNumber"] as? Int ?? 1,
                title: title,
                durationMilliseconds: entry["trackTimeMillis"] as? Int ?? 0,
                audioTraits: [],
                url: entry["trackViewUrl"] as? String ?? "",
                artist: entry["artistName"] as? String ?? (artist ?? ""),
                isExplicit: (entry["contentRating"] as? String)?.lowercased() == "explicit",
                isVideo: ((entry["playParams"] as? [String: Any])?["kind"] as? String) == "musicVideo",
                artistCredits: (entry["artistId"] as? Int).flatMap { id in
                    (entry["artistName"] as? String).map { [MusicArtistCredit(id: String(id), name: $0)] }
                } ?? [],
                isPlayable: !(entry["trackViewUrl"] as? String ?? "").isEmpty
            ))
        }
        guard !items.isEmpty else { return nil }

        let albumEntry = results.first { ($0["wrapperType"] as? String) == "collection" }
        // 回退时用 1200px 大图，避免模糊。
        var big = artworkURL
        if let template = albumEntry?["artworkUrl100"] as? String {
            let resized = template.replacingOccurrences(of: "100x100", with: "1200x1200")
            if let url = URL(string: resized) { big = url }
        }
        return MusicAlbumDetail(
            id: collectionID,
            name: albumEntry?["collectionName"] as? String ?? name,
            artist: albumEntry?["artistName"] as? String ?? (artist ?? ""),
            artworkURL: big,
            animatedVideoURL: nil,
            genre: albumEntry?["primaryGenreName"] as? String,
            releaseDate: albumEntry?["releaseDate"] as? String,
            copyright: albumEntry?["copyright"] as? String,
            isExplicit: (albumEntry?["contentRating"] as? String)?.lowercased() == "explicit",
            audioTraits: [],
            tracks: items
        )
    }

    private func artworkURL(from artwork: [String: Any]?) -> URL? {
        guard let template = artwork?["url"] as? String else { return nil }
        let sized = template
            .replacingOccurrences(of: "{w}", with: "100")
            .replacingOccurrences(of: "{h}", with: "100")
            .replacingOccurrences(of: "{f}", with: "jpg")
        return URL(string: sized)
    }

    private func enrichAudioTraits(_ results: inout [MusicSearchResult], term: String) async {
        guard let token = catalogToken() else { return }
        let storefront = await catalogStorefront()
        let entity = searchMode == "album" ? "albums" : "songs"
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/search")!
        components.queryItems = [URLQueryItem(name: "term", value: term), URLQueryItem(name: "types", value: entity), URLQueryItem(name: "limit", value: "40")]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request) else { return }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            if (response as? HTTPURLResponse)?.statusCode == 401 { output = "Apple Music authorization-token 已失效，请重新登录。" }
            return
        }
        guard
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let resultsObject = root["results"] as? [String: Any],
              let entries = resultsObject[entity] as? [String: Any],
              let items = entries["data"] as? [[String: Any]] else { return }
        var traitsByName: [String: Set<String>] = [:]
        for item in items {
            guard let attributes = item["attributes"] as? [String: Any], let name = attributes["name"] as? String else { continue }
            let artist = attributes["artistName"] as? String ?? ""
            let traits = Set((attributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() })
            traitsByName[searchKey(name, artist)] = traits
            traitsByName[searchKey(name, "")] = traits
        }
        for index in results.indices {
            results[index].audioTraits = Array(traitsByName[searchKey(results[index].title, results[index].artistName ?? "")] ?? traitsByName[searchKey(results[index].title, "")] ?? [])
        }
    }

    private func searchKey(_ title: String, _ artist: String) -> String {
        let value = "\(title) \(artist)".folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        return value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(String.init).joined()
    }

    func configValue(_ key: String) -> String? {
        guard let text = try? String(contentsOf: configURL, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\(key):") else { continue }
            return trimmed.dropFirst(key.count + 1).split(separator: "#", maxSplits: 1).first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\\\"'")) }
        }
        return nil
    }

    var configuredStorefront: String {
        Self.validStorefront(configValue("storefront")) ?? "us"
    }

    private static func validStorefront(_ value: String?) -> String? {
        guard let code = value?.lowercased(), code.utf8.count == 2,
              code.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        return code
    }

    private var accountStorefrontRequest: (userToken: String, date: Date, task: Task<String?, Never>)?

    func catalogStorefront() async -> String {
        let wrapper = wrapperTokens()
        let wrapperStorefront = Self.validStorefront(wrapper?["storefront_id"] as? String)
        guard let userToken = configValue("media-user-token"),
              !userToken.isEmpty, userToken != "your-media-user-token" else {
            return wrapperStorefront ?? configuredStorefront
        }
        if userToken == wrapper?["music_token"] as? String, let wrapperStorefront {
            return wrapperStorefront
        }
        guard let developerToken = catalogToken() else { return configuredStorefront }
        if let cached = accountStorefrontRequest, cached.userToken == userToken,
           Date().timeIntervalSince(cached.date) < 60 {
            return await cached.task.value ?? configuredStorefront
        }
        let task = Task { await Self.fetchAccountStorefront(userToken: userToken, developerToken: developerToken) }
        accountStorefrontRequest = (userToken, Date(), task)
        return await task.value ?? configuredStorefront
    }

    private static func fetchAccountStorefront(userToken: String, developerToken: String) async -> String? {
        var request = URLRequest(url: URL(string: "https://api.music.apple.com/v1/me/storefront")!, timeoutInterval: 5)
        request.setValue("Bearer \(developerToken)", forHTTPHeaderField: "Authorization")
        request.setValue(userToken, forHTTPHeaderField: "Music-User-Token")

        struct StorefrontResponse: Decodable {
            struct Storefront: Decodable { let id: String }
            let data: [Storefront]
        }

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let result = try? JSONDecoder().decode(StorefrontResponse.self, from: data) else { return nil }
        return validStorefront(result.data.first?.id)
    }

    private func authorizationToken() -> String? { configValue("authorization-token") }

    enum EditorialResource: String {
        case artist, album, playlist

        var schemaType: String {
            switch self {
            case .artist: "MusicGroup"
            case .album: "MusicAlbum"
            case .playlist: "MusicPlaylist"
            }
        }
    }

    func editorialNotes(id: String, resource: EditorialResource, fallback: String? = nil) async -> String? {
        let token = catalogToken()
        for storefront in ["cn", "us"] {
            guard !Task.isCancelled else { return nil }
            if let token, let notes = await catalogNotes(id: id, resource: resource, storefront: storefront, token: token) {
                return notes
            }
            if resource != .album, let notes = await webNotes(id: id, resource: resource, storefront: storefront) {
                return notes
            }
        }
        if resource == .playlist, let fallback, isPlaylistPageSummary(fallback) { return nil }
        return fallback
    }

    private func isPlaylistPageSummary(_ text: String) -> Bool {
        let summary = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return summary.hasPrefix("在 Apple Music 上收听歌单")
            || summary.range(of: #"(?is)^listen to .+ on apple music[.!]"#, options: .regularExpression) != nil
    }

    private func webNotes(id: String, resource: EditorialResource, storefront: String) async -> String? {
        guard !Task.isCancelled else { return nil }
        let url = URL(string: "https://music.apple.com/\(storefront)")!
            .appendingPathComponent(resource.rawValue).appendingPathComponent(id)
        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: URLRequest(url: url, timeoutInterval: 8)),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { return nil }
        let scripts = try! NSRegularExpression(pattern: #"<script\b[^>]*type="application/ld\+json"[^>]*>([\s\S]*?)</script>"#)
        let source = html as NSString
        for script in scripts.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let json = Data(source.substring(with: script.range(at: 1)).utf8)
            guard let item = try? JSONSerialization.jsonObject(with: json) as? [String: Any],
                  (item["@type"] as? String) == resource.schemaType,
                  let description = item["description"] as? String,
                  isLocalizedNote(description, storefront: storefront),
                  resource != .playlist || !isPlaylistPageSummary(description) else { continue }
            return description
        }
        return nil
    }

    private func catalogNotes(id: String, resource: EditorialResource, storefront: String, token: String) async -> String? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)")!
        components.path += "/\(resource.rawValue)s/\(id)"
        components.queryItems = [URLQueryItem(name: "l", value: storefront == "cn" ? "zh-Hans-CN" : "en-US")]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entry = (root["data"] as? [[String: Any]])?.first,
              let attributes = entry["attributes"] as? [String: Any],
              let notes = attributes[resource == .playlist ? "description" : "editorialNotes"] as? [String: String] else { return nil }
        return [notes["standard"], notes["short"]].compactMap { note in
            note?.trimmingCharacters(in: .whitespacesAndNewlines)
        }.first {
            isLocalizedNote($0, storefront: storefront)
                && (resource != .playlist || !isPlaylistPageSummary($0))
        }
    }

    private func isLocalizedNote(_ text: String, storefront: String) -> Bool {
        let pattern = storefront == "cn" ? #"\p{Han}"# : #"[A-Za-z]"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    func catalogAuthorizationExpired(at date: Date) -> Bool {
        guard let token = catalogToken() else { return false }
        let segments = token.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3 else { return false }
        var payload = segments[1].replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let expiration = claims["exp"] as? TimeInterval else { return false }
        return expiration <= date.timeIntervalSince1970
    }

    private func catalogToken() -> String? {
        if let configured = authorizationToken()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty, configured != "your-authorization-token" {
            return configured.replacingOccurrences(of: "Bearer ", with: "")
        }
        if let token = wrapperTokens()?["dev_token"] as? String, !token.isEmpty {
            return token
        }
        let devTokenURL = wrapperData.appendingPathComponent("DEV_TOKEN")
        if let token = try? String(contentsOf: devTokenURL, encoding: .utf8) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private func wrapperTokens() -> [String: Any]? {
        guard let data = try? Data(contentsOf: wrapperData.appendingPathComponent("token_cache.json")) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    /// 拉取一首歌的音频档位：先拿 enhancedHls m3u8，再解析主播放列表变体。
    /// 拉取制作人员（出演艺人 / 作曲作词 / 制作混音）。
    /// 通过 amp-api 的 include=credits 直接获取，无需抓网页版 HTML。
    func fetchCredits(trackID: String) async -> [TrackCreditsSection]? {
        guard let token = catalogToken() else { return nil }
        let storefront = await catalogStorefront()

        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/songs/\(trackID)")!
        components.queryItems = [URLQueryItem(name: "include", value: "credits")]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let song = entries.first,
              let relationships = song["relationships"] as? [String: Any],
              let creditsRel = relationships["credits"] as? [String: Any],
              let categories = creditsRel["data"] as? [[String: Any]] else { return nil }

        var sections: [TrackCreditsSection] = []
        for category in categories {
            let attrs = category["attributes"] as? [String: Any]
            let kind = attrs?["kind"] as? String ?? ""
            let rawTitle = attrs?["title"] as? String ?? "制作人员"
            let title = TrackCreditsSection.localizedTitle(forKind: kind, rawTitle: rawTitle)
            let categoryID = category["id"] as? String ?? title

            let artistsRel = category["relationships"] as? [String: Any]
            let artists = (artistsRel?["credit-artists"] as? [String: Any])?["data"] as? [[String: Any]] ?? []

            var people: [TrackCreditsSection.TrackCreditPerson] = []
            for artist in artists {
                let a = artist["attributes"] as? [String: Any]
                guard let name = a?["name"] as? String else { continue }
                let roles = (a?["roleNames"] as? [String] ?? []).map { TrackCreditsSection.localizedRole($0) }
                let personID = artist["id"] as? String ?? name
                people.append(TrackCreditsSection.TrackCreditPerson(id: personID, name: name, roles: roles))
            }
            if !people.isEmpty {
                sections.append(TrackCreditsSection(id: categoryID, title: title, items: people))
            }
        }
        return sections.isEmpty ? nil : sections
    }

    /// 抓网页版专辑页 HTML，解析每首歌的 showPopularityIndicator（热门标记）。
    /// 该字段只存在于网页版内嵌序列化 JSON，amp-api 不提供。
    func fetchPopularity(collectionID: String, storefront: String) async -> [String: Bool]? {
        guard let url = URL(string: "https://music.apple.com/\(storefront)/album/\(collectionID)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              response.url?.pathComponents.dropFirst().first == storefront,
              let html = String(data: data, encoding: .utf8) else { return nil }

        // 解析 "id":"track-lockup - <album> - <trackID>" 与对应 showPopularityIndicator。
        var result: [String: Bool] = [:]
        let lockupPattern = #""id":"track-lockup - \d+ - (\d+)""#
        guard let lockupRegex = try? NSRegularExpression(pattern: lockupPattern) else { return nil }
        let popPattern = #""showPopularityIndicator":(true|false)"#
        guard let popRegex = try? NSRegularExpression(pattern: popPattern) else { return nil }

        let ns = html as NSString
        var lockupRanges: [(trackID: String, range: NSRange)] = []
        for match in lockupRegex.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 2 else { continue }
            lockupRanges.append((ns.substring(with: match.range(at: 1)), match.range))
        }
        for (trackID, lockupRange) in lockupRanges {
            // 在 lockup 之后 2500 字符内找 popularity。
            let searchStart = lockupRange.location
            let searchLen = min(2500, ns.length - searchStart)
            let searchRange = NSRange(location: searchStart, length: searchLen)
            if let pop = popRegex.firstMatch(in: html, range: searchRange), pop.numberOfRanges >= 2 {
                let value = ns.substring(with: pop.range(at: 1))
                result[trackID] = value == "true"
            }
        }
        return result.isEmpty ? nil : result
    }

    func fetchAudioProfile(trackID: String) async -> TrackAudioProfile? {
        let storefront = await catalogStorefront()
        let cacheKey = "\(storefront)/\(trackID)"
        if let cached = audioProfileCache[cacheKey] { return cached }

        var attrs: [String: Any] = [:]
        if let token = catalogToken() {
            var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/songs/\(trackID)")!
            components.queryItems = [URLQueryItem(name: "extend", value: "extendedAssetUrls")]
            var request = URLRequest(url: components.url!, timeoutInterval: 15)
            request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
            request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
            request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            if let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let entries = root["data"] as? [[String: Any]] {
                attrs = entries.first?["attributes"] as? [String: Any] ?? [:]
            }
        }

        func variants(at url: URL) async -> [AudioVariant] {
            guard let (data, response) = try? await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12)),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let manifest = String(data: data, encoding: .utf8) else { return [] }
            return AudioVariantParser.parse(masterPlaylist: manifest)
        }

        let assets = attrs["extendedAssetUrls"] as? [String: Any]
        var available: [AudioVariant] = []
        if let enhanced = assets?["enhancedHls"] as? String, let url = URL(string: enhanced) {
            available = await variants(at: url)
        }
        if !available.contains(where: { $0.kind == .alac }) {
            let server = configValue("lite-server")
            var seen = Set(available.map(\.groupID))
            for enhanced in [false, true] {
                guard !Task.isCancelled,
                      let url = try? await MusicPlaybackBridge.webPlaybackManifest(id: trackID, server: server, enhanced: enhanced)
                else { continue }
                for variant in await variants(at: url) where seen.insert(variant.groupID).inserted {
                    available.append(variant)
                }
            }
        }
        guard !Task.isCancelled, !available.isEmpty else { return nil }
        var profile = TrackAudioProfile(trackID: trackID, variants: available)
        // 保留完整 catalog attributes，供「查询原数据」面板展示所有字段。
        profile.metadata = attrs
        if audioProfileCache.count >= 512 { audioProfileCache.removeAll(keepingCapacity: true) }
        audioProfileCache[cacheKey] = profile
        return profile
    }

    /// 按品质过滤出支持该品质的曲目，逐个入队（只下载支持的曲目）。
    func enqueueAlbum(album: MusicAlbumDetail, kind: MusicDownloadJob.Kind) {
        let supported: [MusicAlbumDetail.Track]
        switch kind {
        case .atmos:
            supported = album.tracks.filter { track in
                track.audioTraits.contains { $0.lowercased().contains("atmos") || $0.lowercased().contains("spatial") }
            }
        case .alac:
            supported = album.tracks.filter { track in
                track.audioTraits.contains { t in
                    let l = t.lowercased()
                    return l.contains("lossless") || l.contains("hi-res") || l.contains("hires")
                }
            }
        default:
            supported = album.tracks
        }

        let playable = supported.filter { $0.isPlayable && !$0.isVideo }
        guard !playable.isEmpty else {
            append("该专辑没有支持此品质的曲目")
            return
        }
        for track in playable {
            enqueue(title: track.title, artist: track.artist,
                    artworkURL: album.artworkURL, url: track.url,
                    kind: kind, includeLyrics: kind != .lyricsPlain && kind != .lyricsLine && kind != .lyricsWord)
        }
    }

    /// 切换「检测最高品质」：隐藏音质 logo，改显示每首歌的最高质量。
    func toggleDetectBestQuality() {
        detectBestQuality.toggle()
        qualityProbeTask?.cancel()
        guard detectBestQuality else { return }
        let generation = detailGeneration
        let ids = Array(NSOrderedSet(array: currentTrackIDs())).compactMap { $0 as? String }
        bestQualityLabels = [:]
        qualityProbeTask = Task {
            await withTaskGroup(of: (String, String?).self) { group in
                var pending = ids.makeIterator()
                for _ in 0..<6 {
                    guard let id = pending.next() else { break }
                    group.addTask { [self] in (id, await fetchAudioProfile(trackID: id)?.bestQualityDescription) }
                }
                for await (id, description) in group {
                    guard !Task.isCancelled, generation == detailGeneration, detectBestQuality else {
                        group.cancelAll()
                        return
                    }
                    bestQualityLabels[id] = description ?? "暂未查到音质"
                    if let next = pending.next() {
                        group.addTask { [self] in (next, await fetchAudioProfile(trackID: next)?.bestQualityDescription) }
                    }
                }
            }
        }
    }

    /// 当前专辑或播放列表里所有可探测的曲目 id。
    private func currentTrackIDs() -> [String] {
        if let album = openedAlbum {
            return album.tracks.filter { $0.isPlayable && !$0.isVideo }.map(\.id).filter { !$0.isEmpty }
        }
        if let playlist = openedPlaylist ?? variantPlaylist {
            return playlist.tracks.filter { $0.isPlayable && $0.kind != "musicVideo" }.compactMap { $0.trackId.map(String.init) }
        }
        return []
    }

    /// 打开播放列表的「下载其他品质」面板：聚合整个列表的档位。
    func openPlaylistVariants(_ playlist: PlaylistDetail) {
        variantPlaylist = playlist
        variantAlbum = nil
        variantTrack = nil
        isAlbumVariantsMode = true
        isLoadingAudioProfile = true
        albumCategories = []
        downloadVariantsPresented = true

        Task {
            defer { isLoadingAudioProfile = false }
            var profiles: [TrackAudioProfile] = []
            for track in playlist.tracks {
                guard let trackID = track.trackId.map(String.init) else { continue }
                if Task.isCancelled { return }
                if let profile = await fetchAudioProfile(trackID: trackID) {
                    profiles.append(profile)
                }
            }
            albumCategories = TrackAudioProfile.categories(from: profiles)
        }
    }

    /// 播放列表批量下载：按品质筛选后逐首入队。
    func enqueuePlaylist(_ playlist: PlaylistDetail, kind: MusicDownloadJob.Kind) {
        let supported: [MusicSearchResult]
        switch kind {
        case .atmos:
            supported = playlist.tracks.filter { track in
                track.audioTraits.contains { $0.contains("atmos") || $0.contains("spatial") }
            }
        case .alac:
            supported = playlist.tracks.filter { track in
                track.audioTraits.contains { $0.contains("lossless") || $0.contains("hi-res") }
            }
        default:
            supported = playlist.tracks
        }
        let playable = supported.filter(\.isPlayable)
        guard !playable.isEmpty else {
            append("该播放列表没有支持此品质的曲目")
            return
        }
        for track in playable {
            enqueue(title: track.title, artist: track.artistName,
                    artworkURL: track.artworkURL, url: track.url,
                    kind: kind,
                    includeLyrics: kind != .lyricsPlain && kind != .lyricsLine && kind != .lyricsWord)
        }
    }

    /// 播放列表里单首歌曲的下载：弹档位面板。
    func openPlaylistTrackVariants(_ track: MusicSearchResult, playlist: PlaylistDetail) {
        variantTrack = MusicAlbumDetail.Track(
            id: track.trackId.map(String.init) ?? "",
            number: 0, disc: 1,
            title: track.title,
            durationMilliseconds: 0,
            audioTraits: track.audioTraits,
            url: track.url,
            artist: track.artistName ?? "",
            isExplicit: track.isExplicit,
            isVideo: false
        )
        variantAlbum = nil
        variantPlaylist = playlist
        isAlbumVariantsMode = false
        loadAudioProfileIfNeeded(trackID: track.trackId.map(String.init) ?? "")
        downloadVariantsPresented = true
    }

    /// 统一的入队入口：搜索页、专辑页都走这里，任务列表在下载页呈现。
    func enqueueArtistSongs(_ artist: ArtistProfile) {
        var seen = Set<String>()
        for album in artist.albums + artist.singlesAndEPs + artist.liveAlbums + artist.compilations
            where !album.url.isEmpty && seen.insert(album.url).inserted {
            enqueue(title: album.title, artist: artist.name, artworkURL: album.artworkURL,
                    url: album.url, kind: .alac, includeLyrics: true)
        }
    }

    func enqueue(title: String, artist: String?, artworkURL: URL?, url: String,
                 kind: MusicDownloadJob.Kind, includeLyrics: Bool = false,
                 variant: AudioVariant? = nil, videoHeight: Int? = nil, videoAudio: String? = nil,
                 lyricsTrackID: String? = nil) {
        let isLyrics = kind == .lyricsPlain || kind == .lyricsLine || kind == .lyricsWord
        guard !url.isEmpty || (isLyrics && lyricsTrackID != nil) else {
            append("该条目没有可用的 Apple Music 链接")
            return
        }
        let binary = coreURL
        guard isLyrics || kind == .animated || binary != nil else {
            append("没有找到 amdl 核心，请将下载器放入 ~/Downloads/amdl")
            return
        }

        var job = MusicDownloadJob(title: title, artist: artist, artworkURL: artworkURL, kind: kind)
        if let variant {
            job.qualityDetail = variant.displayTitle
        }
        jobs.insert(job, at: 0)

        // 动态插图不经过 amdl：直接拉 Apple 的 HLS 动态封面。
        if kind == .animated {
            pendingAnimated.append((job.id, title, url))
            updateQueuedCount()
            append("已加入动态插图队列：\(title)")
            runNextAnimated()
            return
        }

        // 歌词不经过 amdl：直接调 wrapper-lite /lyrics 拉 TTML 并落盘。
        if isLyrics {
            guard let adamID = lyricsTrackID ?? Self.trackAdamID(from: url) else {
                markJob(job.id, .failed("缺少 Apple Music 曲目 ID"))
                return
            }
            pendingLyrics.append((job.id, adamID, title, kind))
            updateQueuedCount()
            append("已加入歌词队列：\(title)")
            runNextLyrics()
            return
        }

        guard let binary else { return }
        var args = ["--config", configURL.path, "--json"]
        switch kind {
        case .atmos:
            args.append("--atmos")
            // 指定 Atmos 码率档位（低码率 2448 / 高码率 2768 等）。
            if let variant, variant.kind == .atmos {
                args.append(contentsOf: ["--atmos-max", String(variant.bitrateOrSampleRate)])
            }
        case .aac:
            args += ["--aac", "--aac-type", variant?.aacType ?? "aac-lc"]
        case .alac:
            // 指定 ALAC 采样率上限。
            if let variant, variant.kind == .alac {
                args.append(contentsOf: ["--alac-max", String(variant.bitrateOrSampleRate)])
            }
        case .musicVideo:
            if let videoHeight { args += ["--mv-max", String(videoHeight)] }
            if let videoAudio { args += ["--mv-audio-type", videoAudio] }
        case .lyricsPlain, .lyricsLine, .lyricsWord, .animated: break
        }
        args.append(url)

        pendingCommands.append((binary, args, false, job.id))

        if includeLyrics, let trackID = Self.trackAdamID(from: url) {
            enqueue(title: title, artist: artist, artworkURL: artworkURL, url: url,
                    kind: .lyricsLine, lyricsTrackID: trackID)
        }

        updateQueuedCount()
        if isRunning {
            append("已加入队列（第 \(queuedCount) 位）：\(title)")
        } else {
            append("开始下载：\(title)")
            runNext()
        }
    }

    private func markJob(_ id: UUID, _ state: MusicDownloadJob.State) {
        guard let index = jobs.firstIndex(where: { $0.id == id }) else { return }
        jobs[index].state = state
    }

    private func updateQueuedCount() {
        queuedCount = pendingCommands.count + pendingLyrics.count + pendingAnimated.count
    }

    private func translatedLyricsConfig(for kind: MusicDownloadJob.Kind?, jobID: UUID) throws -> URL? {
        guard kind == .atmos || kind == .alac || kind == .aac else { return nil }
        let source = try String(contentsOf: configURL, encoding: .utf8)
        var values = AMDLConfigCodec.decodeValues(from: source)
        guard values.lyricsEmbed else { return nil }

        // amdl uses the download language for its lyric request. TTML keeps the
        // original text, timing and translation metadata together.
        values.language = "zh-Hans"
        values.lyricsFormat = "ttml"
        let directory = support.appendingPathComponent("Download-\(jobID.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        let runtimeConfig = directory.appendingPathComponent("config.yaml")
        do {
            try AMDLConfigCodec.encode(values, into: source)
                .write(to: runtimeConfig, atomically: true, encoding: .utf8)
            return runtimeConfig
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private func runNext() {
        guard !isRunning, !pendingCommands.isEmpty else { return }
        let (binary, arguments, interactive, jobID) = pendingCommands.removeFirst()
        updateQueuedCount()
        markJob(jobID, .running(percent: nil))
        let task = Process()
        task.executableURL = binary
        task.currentDirectoryURL = downloadRoot
        var env = ProcessInfo.processInfo.environment
        let bundledBin = bundledResources?.path ?? ""
        env["PATH"] = "\(bundledBin):/opt/homebrew/bin:/usr/local/bin:\(env["PATH"] ?? "/usr/bin:/bin")"
        task.environment = env
        let pipe = Pipe()
        let stdin = Pipe()
        task.standardOutput = pipe
        task.standardError = pipe
        task.standardInput = stdin
        pipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let line = String(data: data, encoding: .utf8) else { return }
            let percent = Self.parsePercent(line)
            Task { @MainActor in
                if let percent, self?.jobs.first(where: { $0.id == jobID })?.isActive == true {
                    self?.markJob(jobID, .running(percent: percent))
                }
                self?.append(line.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }
        let runtimeConfig: URL?
        do {
            runtimeConfig = try translatedLyricsConfig(for: jobs.first(where: { $0.id == jobID })?.kind,
                                                       jobID: jobID)
        } catch {
            runtimeConfig = nil
            append("无法启用本次下载的歌词翻译：\(error.localizedDescription)")
        }
        var launchArguments = arguments
        if let runtimeConfig { launchArguments[1] = runtimeConfig.path }
        task.arguments = launchArguments
        task.terminationHandler = { [weak self] finished in
            if let runtimeConfig {
                try? FileManager.default.removeItem(at: runtimeConfig.deletingLastPathComponent())
            }
            pipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                if let self, self.jobs.first(where: { $0.id == jobID })?.isActive == true {
                    if finished.terminationStatus != 0 {
                        self.pendingCommands.removeAll { $0.3 == jobID }
                        self.updateQueuedCount()
                        self.markJob(jobID, .failed("失败"))
                    } else if !self.pendingCommands.contains(where: { $0.3 == jobID }) {
                        self.markJob(jobID, .finished)
                    }
                }
                self?.process = nil
                self?.isRunning = false
                self?.awaitingSelection = false
                self?.inputPipe = nil
                self?.runNext()
            }
        }
        do {
            try FileManager.default.createDirectory(at: downloadRoot, withIntermediateDirectories: true)
            try task.run()
            process = task
            inputPipe = stdin
            isRunning = true
            awaitingSelection = interactive
            append("$ amdl \(arguments.dropFirst(2).joined(separator: " "))")
        } catch {
            if let runtimeConfig {
                try? FileManager.default.removeItem(at: runtimeConfig.deletingLastPathComponent())
            }
            pipe.fileHandleForReading.readabilityHandler = nil
            pendingCommands.removeAll { $0.3 == jobID }
            updateQueuedCount()
            markJob(jobID, .failed(error.localizedDescription))
            append("启动失败：\(error.localizedDescription)")
            Task { @MainActor in runNext() }
        }
    }

    private var pendingAnimated: [(id: UUID, title: String, url: String)] = []
    private var animatedRunning = false

    private var pendingLyrics: [(id: UUID, adamID: String, title: String, kind: MusicDownloadJob.Kind)] = []
    private var lyricsRunning = false

    /// 从歌曲 URL 里提取 adamId（i= 参数）。
    private static func trackAdamID(from url: String) -> String? {
        guard let components = URLComponents(string: url) else { return nil }
        if let trackID = components.queryItems?.first(where: { $0.name == "i" })?.value,
           !trackID.isEmpty { return trackID }
        let path = components.path.split(separator: "/")
        guard path.contains("song"), let id = path.last, id.allSatisfy(\.isNumber) else { return nil }
        return String(id)
    }

    /// 歌词独立执行：直接调 wrapper-lite /lyrics 拉 TTML 落盘。
    private func runNextLyrics() {
        guard !lyricsRunning, !pendingLyrics.isEmpty else { return }
        let (jobID, adamID, title, kind) = pendingLyrics.removeFirst()
        updateQueuedCount()
        lyricsRunning = true
        markJob(jobID, .running(percent: nil))

        Task {
            defer {
                Task { @MainActor in
                    self.lyricsRunning = false
                    self.runNextLyrics()
                }
            }
            let syllable = kind == .lyricsWord
            let server = configValue("lite-server")
            var selected: (text: String, document: PlaybackLyricsDocument)?
            var foundLyrics = false
            for language in syllable ? ["", "zh-Hans"] : [""] {
                guard let text = try? await MusicPlaybackBridge.requestLyrics(
                    adamID: adamID, syllable: syllable, language: language, server: server
                ) else { continue }
                let document = PlaybackLyricsDocument(text)
                guard !document.cues.isEmpty || !document.plainLines.isEmpty else { continue }
                foundLyrics = true
                guard !syllable || document.cues.contains(where: { !$0.words.isEmpty }) else { continue }
                selected = (text, document)
                break
            }
            guard let (ttml, lyrics) = selected else {
                let reason = foundLyrics ? "该曲目未提供逐字时间轴" : "没有获取到可用歌词"
                self.markJob(jobID, .failed(reason))
                self.append("歌词下载失败：\(title) · \(reason)")
                return
            }

            // 落盘到 AM-Lyrics 目录。
            let dir = self.downloadRoot.appendingPathComponent("AM-Lyrics", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = title.replacingOccurrences(of: "/", with: "_")
            let ext = kind == .lyricsPlain ? "lrc" : "ttml"
            let suffix = kind == .lyricsWord ? ".word" : ""
            let output = dir.appendingPathComponent("\(safe)\(suffix).\(ext)")

            let content: String
            if kind == .lyricsPlain {
                content = lyrics.cues.isEmpty ? lyrics.plainLines.joined(separator: "\n")
                    : lyrics.cues.map { "\(Self.lrcTimeTag(for: $0.time)) \($0.text)" }.joined(separator: "\n")
            } else {
                content = ttml
            }

            do {
                try content.write(to: output, atomically: true, encoding: .utf8)
                await MainActor.run {
                    self.markJob(jobID, .finished)
                    self.append("歌词已保存：\(output.lastPathComponent)")
                }
            } catch {
                await MainActor.run {
                    self.markJob(jobID, .failed("写入失败"))
                    self.append("歌词写入失败：\(title)")
                }
            }
        }
    }

    private static func lrcTimeTag(for time: TimeInterval) -> String {
        let centiseconds = Int(exactly: (max(0, time) * 100).rounded()) ?? 0
        return String(format: "[%02d:%02d.%02d]", centiseconds / 6000, centiseconds / 100 % 60, centiseconds % 100)
    }

    private func runNextAnimated() {
        guard !animatedRunning, !pendingAnimated.isEmpty else { return }
        let (jobID, title, albumURL) = pendingAnimated.removeFirst()
        updateQueuedCount()
        animatedRunning = true
        markJob(jobID, .running(percent: nil))

        Task {
            defer {
                Task { @MainActor in
                    self.animatedRunning = false
                    self.runNextAnimated()
                }
            }
            guard let collectionID = Self.collectionID(from: albumURL) else {
                await MainActor.run {
                    self.markJob(jobID, .failed("链接里没有专辑 ID"))
                    self.append("动态插图失败：无法解析专辑 ID")
                }
                return
            }
            guard let urls = await self.fetchMotionArtworkURLs(collectionID: collectionID) else {
                await MainActor.run {
                    self.markJob(jobID, .failed("该专辑没有动态封面"))
                    self.append("动态插图失败：该专辑没有动态封面")
                }
                return
            }
            let target = self.downloadRoot.appendingPathComponent("AM-Artwork", isDirectory: true)
            try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
            let safe = title.replacingOccurrences(of: "/", with: "_")

            // 两种尺寸都下载：1:1 方形与 3:4 竖版。
            var saved: [String] = []
            var failed = false
            if let square = urls.square {
                let output = target.appendingPathComponent("\(safe)-animated-1x1.mp4")
                if await self.runFFmpeg(videoURL: square, output: output, jobID: jobID) {
                    saved.append(output.lastPathComponent)
                } else { failed = true }
            }
            if let tall = urls.tall {
                let output = target.appendingPathComponent("\(safe)-animated-3x4.mp4")
                if await self.runFFmpeg(videoURL: tall, output: output, jobID: jobID) {
                    saved.append(output.lastPathComponent)
                } else { failed = true }
            }

            await MainActor.run {
                if saved.isEmpty {
                    self.markJob(jobID, .failed("下载失败"))
                    self.append("动态插图失败：\(title)")
                } else {
                    self.markJob(jobID, failed ? .failed("部分尺寸失败") : .finished)
                    self.append("动态插图已保存：\(saved.joined(separator: "、"))")
                }
            }
        }
    }

    /// 从 Apple Music 专辑链接里取 collectionId。
    nonisolated static func collectionID(from url: String) -> String? {
        guard let components = URLComponents(string: url) else { return nil }
        let parts = components.path.split(separator: "/")
        guard let index = parts.firstIndex(of: "album"), index + 1 < parts.count else { return nil }
        let candidate = parts[index + 1]
        // 形如 /us/album/name/123456 或 /us/album/123456
        if candidate.allSatisfy(\.isNumber) { return String(candidate) }
        if index + 2 < parts.count {
            let id = parts[index + 2]
            return id.allSatisfy(\.isNumber) ? String(id) : nil
        }
        return nil
    }

    /// 查专辑的 editorialVideo，取 1:1 与 3:4 两种动态封面。
    /// 返回 (square, tall)，任一可能为 nil。
    private func fetchMotionArtworkURLs(collectionID: String) async -> (square: URL?, tall: URL?)? {
        guard let token = catalogToken() else { return nil }
        let storefront = await catalogStorefront()
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/albums/\(collectionID)")!
        components.queryItems = [URLQueryItem(name: "extend", value: "editorialVideo")]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let attributes = entries.first?["attributes"] as? [String: Any],
              let editorial = attributes["editorialVideo"] as? [String: Any] else { return nil }

        let squareVideo = (editorial["motionDetailSquare"] as? [String: Any])?["video"] as? String
        let tallVideo = (editorial["motionDetailTall"] as? [String: Any])?["video"] as? String
        guard squareVideo != nil || tallVideo != nil else { return nil }
        return (square: squareVideo.flatMap { URL(string: $0) },
                tall: tallVideo.flatMap { URL(string: $0) })
    }

    /// 用 ffmpeg 把 HLS 拉成本地 mp4，并回报进度。
    private func runFFmpeg(videoURL: URL, output: URL, jobID: UUID) async -> Bool {
        let ffmpeg = bundledFFmpeg ?? URL(fileURLWithPath: "/opt/homebrew/bin/ffmpeg")
        guard FileManager.default.isExecutableFile(atPath: ffmpeg.path) else { return false }

        let process = Process()
        process.executableURL = ffmpeg
        process.arguments = ["-loglevel", "error", "-y", "-i", videoURL.absoluteString,
                             "-c", "copy", output.path]
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardError = pipe
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty, let text = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in self.append(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }

        return await withCheckedContinuation { continuation in
            process.terminationHandler = { finished in
                pipe.fileHandleForReading.readabilityHandler = nil
                continuation.resume(returning: finished.terminationStatus == 0)
            }
            do { try process.run() } catch { continuation.resume(returning: false) }
        }
    }

    /// 从 amdl 的 `Decrypting... 45%` 进度行里取百分比。
    nonisolated private static func parsePercent(_ text: String) -> Int? {
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,3})%"#) else { return nil }
        var found: Int?
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range(at: 1), in: text),
                  let value = Int(text[range]), value <= 100 else { continue }
            found = value
        }
        return found
    }

    func clearFinishedJobs() {
        jobs.removeAll { !$0.isActive }
    }

    func stop() {
        pendingCommands.removeAll()
        updateQueuedCount()
        for index in jobs.indices where jobs[index].isActive {
            switch jobs[index].kind {
            case .atmos, .alac, .aac, .musicVideo: jobs[index].state = .failed("已停止")
            case .animated, .lyricsPlain, .lyricsLine, .lyricsWord: break
            }
        }
        process?.terminate()
    }
    func sendSelection() {
        guard let inputPipe, !selectionInput.isEmpty else { return }
        inputPipe.fileHandleForWriting.write(Data((selectionInput + "\n").utf8))
        selectionInput = ""
    }
    func clearOutput() { output = "" }
    private func append(_ line: String) {
        guard !line.isEmpty else { return }
        output += (output.isEmpty ? "" : "\n") + line
        if output.count > 80_000 { output = String(output.suffix(60_000)) }
    }

    func openDocker(fromLogin: Bool = false) {
        let message: String
        if let app = dockerDesktopURL, NSWorkspace.shared.open(app) {
            message = "已打开 Docker Desktop。引擎就绪后请重试。"
        } else {
            message = "无法打开 Docker Desktop，请检查是否已安装。"
        }
        if fromLogin { loginStep = message } else { statusMessage = message }
    }

    func startWrapper() {
        guard !wrapperStarting, !loginInProgress else { return }
        guard loginCached else { loginPresented = true; return }
        guard let dockerURL else { statusMessage = "找不到 Docker 命令，请打开 Docker Desktop。"; return }
        wrapperStarting = true
        statusMessage = "正在检查 Docker…"
        Task {
            defer { wrapperStarting = false }
            if let error = await Self.dockerReadinessError(dockerURL) {
                statusMessage = error
                return
            }
            _ = await Self.runDocker(dockerURL, ["rm", "-f", "wrapper-lite"])
            let result = await Self.runDocker(dockerURL, wrapperArguments())
            guard result.status == 0 else {
                statusMessage = "wrapper-lite 启动失败：" + result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            statusMessage = "正在连接 wrapper-lite…"
            for _ in 0..<10 {
                let request = URLRequest(url: wrapperAddress, timeoutInterval: 2)
                if let (_, response) = try? await URLSession.shared.data(for: request),
                   let http = response as? HTTPURLResponse, http.statusCode < 500 {
                    wrapperRunning = true
                    statusMessage = "wrapper-lite 已连接"
                    return
                }
                try? await Task.sleep(for: .seconds(1))
            }
            statusMessage = "wrapper-lite 连接超时，请检查 Docker 容器日志。"
        }
    }

    func login() {
        guard !loginInProgress, !wrapperStarting else { return }
        guard !username.isEmpty, !password.isEmpty else { loginStep = "请输入 Apple Music 账号和密码"; return }
        guard let dockerURL else { loginStep = "未找到 Docker。请安装并启动 Docker Desktop 后重试"; return }
        let loginValue = "\(username):\(password)"
        let codeFile = wrapperData.appendingPathComponent("2fa.txt")
        do {
            try FileManager.default.createDirectory(at: wrapperData, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: codeFile.path) {
                try FileManager.default.removeItem(at: codeFile)
            }
        } catch {
            loginStep = "无法准备登录目录"
            return
        }
        twoFactorCode = ""
        needsTwoFactor = false
        loginInProgress = true
        loginDetail = ""
        loginStep = "正在启动登录服务…"
        let arguments = wrapperArguments(login: loginValue)
        let serverArguments = wrapperArguments()
        loginMonitor?.cancel()
        loginMonitor = Task {
            defer {
                loginInProgress = false
                needsTwoFactor = false
                twoFactorCode = ""
                if !loginPresented { password = "" }
                try? FileManager.default.removeItem(at: codeFile)
                statusMessage = loginStep
            }
            if let error = await Self.dockerReadinessError(dockerURL) {
                loginStep = error
                return
            }
            guard !Task.isCancelled else { return }
            _ = await Self.runDocker(dockerURL, ["rm", "-f", "wrapper-lite"])
            let started = await Self.runDocker(dockerURL, arguments)
            guard started.status == 0 else { loginStep = "无法启动登录服务，请检查 Docker"; return }
            for _ in 0..<120 {
                guard !Task.isCancelled else { return }
                let logs = await Self.runDocker(dockerURL, ["logs", "wrapper-lite"]).output
                let lines = logs.lowercased().split(whereSeparator: \.isNewline)
                if lines.contains(where: { $0.contains("login complete") }) {
                    needsTwoFactor = false
                    loginCached = true
                    password = ""
                    loginStep = "登录完成，正在启动播放与下载服务…"
                    _ = await Self.runDocker(dockerURL, ["rm", "-f", "wrapper-lite"])
                    let server = await Self.runDocker(dockerURL, serverArguments)
                    guard server.status == 0 else {
                        loginStep = "登录已保存，服务启动失败，可在设置中重试"
                        return
                    }
                    for _ in 0..<10 {
                        let request = URLRequest(url: wrapperAddress, timeoutInterval: 2)
                        if let (_, response) = try? await URLSession.shared.data(for: request),
                           let http = response as? HTTPURLResponse, http.statusCode < 500 {
                            wrapperRunning = true
                            loginStep = "登录完成，服务已连接"
                            loginPresented = false
                            return
                        }
                        try? await Task.sleep(for: .seconds(1))
                    }
                    loginStep = "登录已保存，服务连接超时"
                    return
                }
                let state = lines.last { line in
                    ["enter your 2fa code", "code file detected", "login successful", "login failed",
                     "auth error:", "server message:", "logging in..."].contains { line.contains($0) }
                }
                if let state {
                    if state.contains("login failed") || state.contains("auth error:") || state.contains("server message:") {
                        loginStep = "登录失败"
                        loginDetail = loginFailureDetail(from: logs)
                        return
                    }
                    if state.contains("login successful") {
                        needsTwoFactor = false
                        loginStep = "验证成功，正在保存登录缓存…"
                    } else if state.contains("code file detected") {
                        needsTwoFactor = false
                        loginStep = "验证码已接收，正在验证…"
                    } else if state.contains("enter your 2fa code"), !FileManager.default.fileExists(atPath: codeFile.path) {
                        needsTwoFactor = true
                        loginStep = "请输入 Apple 设备上显示的六位验证码"
                    } else if state.contains("logging in..."), !needsTwoFactor {
                        loginStep = "正在验证 Apple Music 账号…"
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
            loginStep = "登录超时，请重试"
        }
    }

    private func wrapperArguments(login: String? = nil) -> [String] {
        var args = ["run", "-d", "--name", "wrapper-lite", "--privileged", "-p", "127.0.0.1:12340:12340",
                    "-v", "\(wrapperData.path):/app/rootfs/data", "--pull=never", "--entrypoint", "/app/wrapper-lite-rootless", Self.wrapperImage]
        if let login { args += ["--login", login, "--code-from-file"] }
        return args + ["--base-dir", "/data", "--host", "0.0.0.0", "--port", "12340"]
    }

    private nonisolated static func runDocker(_ executable: URL, _ arguments: [String]) async -> (status: Int32, output: String) {
        await Task.detached {
            let process = Process()
            process.executableURL = executable
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            do {
                try process.run()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return (process.terminationStatus, String(decoding: data, as: UTF8.self))
            } catch {
                return (-1, error.localizedDescription)
            }
        }.value
    }

    private func loginFailureDetail(from logs: String) -> String {
        let lines = logs.split(whereSeparator: \.isNewline).map(String.init)
        if let server = lines.last(where: { $0.localizedCaseInsensitiveContains("server message:") }) {
            let message = server.replacingOccurrences(of: "server message:", with: "", options: .caseInsensitive)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty { return message }
        }
        if let auth = lines.last(where: { $0.localizedCaseInsensitiveContains("auth error:") }) {
            let detail = auth.trimmingCharacters(in: .whitespacesAndNewlines)
            let code = detail.components(separatedBy: "code=").dropFirst().first?
                .components(separatedBy: ",").first?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.components(separatedBy: "message=").dropFirst().last?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if message?.isEmpty == true, let code, !code.isEmpty {
                let requestedTwoFactor = lines.contains { line in
                    let normalized = line.localizedLowercase
                    return normalized.contains("credentialhandler:") && normalized.contains("2fa: true")
                }
                let twoFactorContext = requestedTwoFactor ? "" : "这次没有请求双重认证验证码。"
                return "Apple Music 没有提供失败原因（错误码 \(code)）。\(twoFactorContext)请核对账号和密码后重试。"
            }
            return detail
        }
        return "请检查 Apple Music 账号、密码，或确认账号所在地区与网络可用。"
    }

    func submitCode() {
        let code = twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard loginInProgress, needsTwoFactor, code.utf8.count == 6,
              code.utf8.allSatisfy({ (48...57).contains($0) }) else {
            loginStep = "请输入六位数字验证码"
            return
        }
        do {
            try (code + "\n").write(to: wrapperData.appendingPathComponent("2fa.txt"), atomically: true, encoding: .utf8)
            twoFactorCode = ""
            needsTwoFactor = false
            loginStep = "验证码已提交，等待 Apple Music 完成验证…"
        } catch {
            loginStep = "无法写入验证码，请重试"
        }
    }

    private nonisolated static let wrapperImage = "wrapper-lite-app:latest"

    private var dockerDesktopURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.docker.docker")
    }

    private var dockerURL: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let desktop = dockerDesktopURL?.appendingPathComponent("Contents/Resources/bin/docker")
        let candidates = [desktop, home.appendingPathComponent(".docker/bin/docker"),
                          URL(fileURLWithPath: "/opt/homebrew/bin/docker"),
                          URL(fileURLWithPath: "/usr/local/bin/docker")]
        return candidates.compactMap { $0 }.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private nonisolated static func dockerReadinessError(_ executable: URL) async -> String? {
        let engine = await runDocker(executable, ["info", "--format", "{{.ServerVersion}}"])
        guard engine.status == 0 else {
            let detail = engine.output.trimmingCharacters(in: .whitespacesAndNewlines)
            return "Docker 引擎未就绪，请打开 Docker Desktop 后重试。\n" + detail
        }
        let image = await runDocker(executable, ["image", "inspect", "--format", "{{.Id}}", wrapperImage])
        guard image.status == 0 else {
            return "缺少 \(wrapperImage) 镜像，请导入或构建后重试。"
        }
        return nil
    }

}

@MainActor
private final class BrowseScrollOffsets {
    private var positions: [String: CGPoint] = [:]

    subscript(key: String) -> CGPoint? {
        get { positions[key] }
        set {
            if positions.count >= 100, positions[key] == nil, let existingKey = positions.keys.first {
                positions.removeValue(forKey: existingKey)
            }
            positions[key] = newValue
        }
    }
}

private struct BrowseScrollRestoration: NSViewRepresentable {
    let offsets: BrowseScrollOffsets
    let key: String

    func makeNSView(context: Context) -> Marker {
        Marker(offsets: offsets, key: key)
    }

    func updateNSView(_ nsView: Marker, context: Context) {}

    final class Marker: NSView {
        private let offsets: BrowseScrollOffsets
        private let key: String
        private weak var scrollView: NSScrollView?

        init(offsets: BrowseScrollOffsets, key: String) {
            self.offsets = offsets
            self.key = key
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            scrollView = nil
            guard window != nil else { return }

            // Wait for SwiftUI to lay out the document and its clip view.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window != nil, self.scrollView == nil,
                      let scroll = self.enclosingScrollView else { return }
                scroll.layoutSubtreeIfNeeded()
                let clip = scroll.contentView
                if let offset = self.offsets[self.key] {
                    var bounds = clip.bounds
                    bounds.origin = offset
                    clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
                    scroll.reflectScrolledClipView(clip)
                }
                self.scrollView = scroll
                clip.postsBoundsChangedNotifications = true
                NotificationCenter.default.addObserver(
                    self, selector: #selector(self.boundsChanged),
                    name: NSView.boundsDidChangeNotification, object: clip
                )
            }
        }

        @objc private func boundsChanged(_ notification: Notification) {
            guard let scrollView else { return }
            offsets[key] = scrollView.contentView.bounds.origin
        }
    }
}

struct LightAlbumSurfaceKey: PreferenceKey {
    static var defaultValue: Color? { nil }
    static func reduce(value: inout Color?, nextValue: () -> Color?) {
        value = nextValue() ?? value
    }
}

struct AppleMusicDownloadView: View {
    @Environment(\.locale) private var locale
    @State private var musicVideo: MusicVideoRequest?

    private func openMusicVideo(id: String?, title: String, url: String, artist: String? = nil, artwork: URL? = nil) {
        let videoID = id.flatMap { !$0.isEmpty && $0.allSatisfy(\.isNumber) ? $0 : nil }
        let sourceURL = url.contains("/music-video/") ? url : videoID.map {
            let storefront = model.configValue("storefront") ?? "us"
            return "https://music.apple.com/\(storefront)/music-video/\($0)"
        } ?? url
        musicVideo = MusicVideoRequest(catalogID: videoID, title: title, url: sourceURL, artist: artist, artwork: artwork)
    }

    @State private var editorialModal: MusicEditorialModal?
    @ObservedObject var model: AppleMusicDownloadModel
    let browserSize: CGSize
    let combinesToolbarActions: Bool
    private var compactBrowser: Bool { browserSize.width < 668 }
    private var prefersPortrait: Bool {
        // Keep room for actions and the floating transport below the 3:4 image.
        browserSize.width < 560 && browserSize.width * 4 / 3 + 64 + transportBottomInset <= browserSize.height
    }
    var toolbarInset: CGFloat = 0
    var headerOverhang: CGFloat = 0
    var transportBottomInset: CGFloat = 0
    var titlebarClearance: CGFloat = 0
    private let headerControlHeight = WorkspaceToolbar.height
    var shelfInsets = EdgeInsets()
    @ObservedObject private var bridge = MusicPlaybackBridge.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppThemeAccent.storageKey) private var appAccent = AppThemeAccent.system
    @State private var artworkTheme: (url: URL, palette: PlaybackArtworkPalette)?
    @State private var artistVideoTheme: (artistID: String, video: URL, palette: PlaybackArtworkPalette)?
    @State private var savingArtistAsset = false
    @State private var artistInfo: ArtistProfile?
    @State private var assetSaveError: String?

    private struct DetailPage {
        var playlist: PlaylistDetail? = nil
        var album: MusicAlbumDetail? = nil
        var artist: ArtistProfile? = nil
        var category: BrowseCategory? = nil

        var identity: String {
            if let playlist { return "playlist-\(playlist.id)" }
            if let album { return "album-\(album.id)" }
            if let artist { return "artist-\(artist.id)" }
            if let category { return "category-\(category.id)" }
            return "list"
        }

        var artwork: URL? {
            if let playlist { return playlist.artworkURL }
            if let album { return album.artworkURL }
            return artist?.headerMedia?.banner ?? artist?.headerMedia?.portrait ?? artist?.artworkURL
        }
    }

    @State private var presentedPage = DetailPage()
    @State private var browseScrollOffsets = BrowseScrollOffsets()
    @State private var isHoveringBrowseHeader = false
    private let headerEdgeInset = WorkspaceToolbar.top
    private var headerHeight: CGFloat { headerEdgeInset + headerControlHeight }
    private var immersiveAlbum: Bool {
        guard prefersPortrait, showsAlbumPage,
              let item = visiblePage.album ?? visiblePage.playlist?.asAlbumContext else { return false }
        return item.tallPosterURL != nil || (!reduceMotion && item.animatedTallURL != nil)
    }

    // Artist headers already reserve room for controls inside the banner.
    private var artistHeaderUnderToolbar: Bool {
        guard showsArtistPage, let artist = visiblePage.artist else { return false }
        return artistSelection?.artistID != artist.id
    }

    // Category details have a fixed heading below the toolbar.
    private var scrollsBehindToolbar: Bool {
        model.section == .search && visiblePage.category == nil && !immersiveAlbum && !artistHeaderUnderToolbar
    }

    private var categoryScrollsBehindToolbar: Bool {
        usesScrollingCategoryTitle && !model.categorySections.isEmpty
    }

    private var browseScrollTopPadding: CGFloat {
        if categoryScrollsBehindToolbar { return headerHeight + 8 }
        return scrollsBehindToolbar ? headerHeight + 16 : 0
    }

    private var headerInsetSpacing: CGFloat {
        if immersiveAlbum || artistHeaderUnderToolbar || scrollsBehindToolbar || categoryScrollsBehindToolbar {
            return -headerHeight
        }
        return usesScrollingCategoryTitle ? 8 : 16
    }

    private var missingPoster: String? {
        guard showsAlbumPage, let item = visiblePage.album ?? visiblePage.playlist?.asAlbumContext else { return nil }
        if prefersPortrait {
            return item.tallPosterURL == nil ? "tall/\(visiblePage.identity)" : nil
        }
        return visiblePage.album != nil && item.squarePosterURL == nil ? "square/\(item.id)" : nil
    }

    private func browseScrollView<Content: View>(key explicitKey: String? = nil,
                                                 @ViewBuilder content: () -> Content) -> some View {
        let page = visiblePage.identity
        let key = explicitKey ?? (page == "list" ? "list-\(model.lastSearchedTerm)" : page)
        return ScrollView {
            content()
                .padding(.top, browseScrollTopPadding)
                .background(alignment: .topLeading) {
                    BrowseScrollRestoration(offsets: browseScrollOffsets, key: key)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
        }
        .id(key)
    }

    private func browseHorizontalScrollView<Content: View>(key: String,
                                                           showsIndicators: Bool = false,
                                                           @ViewBuilder content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators: showsIndicators) {
            content()
                .background(alignment: .topLeading) {
                    BrowseScrollRestoration(offsets: browseScrollOffsets, key: key)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
        }
    }

    private var requestedPage: DetailPage {
        if let playlist = model.openedPlaylist { return DetailPage(playlist: playlist) }
        if let album = model.openedAlbum { return DetailPage(album: album) }
        if let artist = model.openedArtist { return DetailPage(artist: artist) }
        return DetailPage(category: model.openedCategory)
    }

    private var visiblePage: DetailPage {
        let requested = requestedPage
        return requested.identity == presentedPage.identity ? requested : presentedPage
    }

    private var pendingPageIdentity: String? {
        guard model.section == .search, !model.isLoadingAlbum || model.openedAlbum != nil else { return nil }
        return requestedPage.identity
    }

    private var showsArtistPage: Bool { model.section == .search && visiblePage.artist != nil }

    private var showsAlbumPage: Bool { model.section == .search && (visiblePage.album != nil || visiblePage.playlist != nil) }
    private var showsCategoryPage: Bool { model.section == .search && visiblePage.category != nil }

    @State private var categoryTitleScroll: (id: String, progress: CGFloat)?

    private var categoryTitleProgress: CGFloat {
        guard usesScrollingCategoryTitle, categoryTitleScroll?.id == visiblePage.category?.id else { return 0 }
        return categoryTitleScroll?.progress ?? 0
    }

    private var usesScrollingCategoryTitle: Bool {
        showsCategoryPage && visiblePage.category?.usesScrollingTitle == true
    }
    private var detailAppearance: ColorScheme {
        if immersiveAlbum {
            let surface = (detailPalette ?? .fallback).albumSurfaceColor()
            return PlaybackArtworkPalette.luminance(surface) > 0.45 ? .light : .dark
        }
        return showsArtistPage ? .dark : colorScheme
    }

    private var albumSurface: Color {
        Color(nsColor: (detailPalette ?? .fallback).albumSurfaceColor(for: immersiveAlbum ? nil : colorScheme))
    }

    private func squareArtistArtwork(_ artist: ArtistProfile) -> URL? {
        artist.headerMedia?.portrait ?? artist.artworkURL ?? artist.headerMedia?.banner
    }

    private var detailArtwork: URL? {
        guard model.section == .search else { return nil }
        if let item = visiblePage.album ?? visiblePage.playlist?.asAlbumContext {
            if immersiveAlbum { return item.tallPosterURL }
            return item.poster(tall: false) ?? item.stillArtworkURL
        }
        if showsArtistPage, compactBrowser, let artist = visiblePage.artist {
            return squareArtistArtwork(artist)
        }
        if showsArtistPage, let media = visiblePage.artist?.headerMedia {
            if let banner = media.banner { return banner }
            if media.backgroundHex.flatMap(PlaybackArtworkPalette.init(backgroundHex:)) != nil
                || (media.video != nil && !reduceMotion) { return nil }
        }
        return visiblePage.artwork
    }

    private var blurredArtistPortrait: URL? {
        guard showsArtistPage, let artist = visiblePage.artist,
              artist.headerMedia?.banner == nil, artist.headerMedia?.video == nil else { return nil }
        return artist.headerMedia?.portrait ?? artist.artworkURL
    }

    private var detailPalette: PlaybackArtworkPalette? {
        if showsAlbumPage, let url = detailArtwork, let artworkTheme, artworkTheme.url == url {
            return artworkTheme.palette
        }
        if let url = detailArtwork, let palette = AlbumArtworkCache.cachedPalette(for: url) { return palette }
        if let artworkTheme, artworkTheme.url == detailArtwork { return artworkTheme.palette }
        guard showsArtistPage, let artist = visiblePage.artist else { return nil }
        if !compactBrowser, let artistVideoTheme, artistVideoTheme.artistID == artist.id,
           artistVideoTheme.video == artist.headerMedia?.video {
            return artistVideoTheme.palette
        }
        return artist.headerMedia?.backgroundHex.flatMap { PlaybackArtworkPalette(backgroundHex: $0) }
    }

    private var detailPaletteNeedsVideo: Bool {
        guard let url = detailArtwork else { return true }
        return AlbumArtworkCache.cachedPalette(for: url) == nil && artworkTheme?.url != url
    }

    private var controlTint: Color {
        if showsAlbumPage && detailAppearance == .light { return .black }
        if showsArtistPage, let hex = visiblePage.artist?.headerMedia?.keyColorHex,
           let palette = PlaybackArtworkPalette(backgroundHex: hex) {
            return Color(nsColor: palette.dynamicBackgroundColor)
        }
        guard let color = detailPalette?.dynamicBackgroundColor.usingColorSpace(.sRGB) else {
            return appAccent.color ?? Color(nsColor: .controlAccentColor)
        }
        return Color(hue: color.hueComponent, saturation: max(0.18, color.saturationComponent),
                     brightness: detailAppearance == .dark ? 0.93 : 0.45)
    }

    var body: some View {
        Group {
            switch model.section {
            case .download: downloadSection.padding(.bottom, transportBottomInset)
            case .search: searchSection
            case .settings: settingsSection
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .mask {
            VStack(spacing: 0) {
                if scrollsBehindToolbar {
                    LinearGradient(colors: [.clear, .black.opacity(0.14), .black],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: headerHeight + 16)
                }
                Color.black
                if compactBrowser && model.section == .search && transportBottomInset > 0 {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: PlaybackTransportView.height)
                    Color.clear.frame(height: PlaybackTransportView.bottomMargin)
                }
            }
            .padding(.horizontal, -max(shelfInsets.leading, shelfInsets.trailing))
        }
        .transition(AppMotion.pageTransition(reduceMotion: reduceMotion))
        .id(model.section)
        .animation(detailAnimation, value: model.section)
        .safeAreaInset(edge: .top, spacing: headerInsetSpacing) { browseHeader }
        .frame(width: max(0, browserSize.width - 48), height: browserSize.height, alignment: .topLeading)
        .background(alignment: .top) {
            if showsArtistPage, let portrait = blurredArtistPortrait {
                GeometryReader { geometry in
                    AsyncImage(url: portrait) { image in
                        image.resizable()
                            .scaledToFill()
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .blur(radius: 68, opaque: true)
                            .opacity(0.60)
                    } placeholder: {
                        Color.clear
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .clipped()
                }
                .background {
                    Color(white: 0.19)
                        .overlay {
                            if let palette = detailPalette {
                                Color(nsColor: palette.dynamicBackgroundColor).opacity(0.52)
                            }
                        }
                }
                .padding(.leading, -shelfInsets.leading)
                    .padding(.trailing, -shelfInsets.trailing)
                .ignoresSafeArea(.container, edges: [.top, .bottom])
                .allowsHitTesting(false)
            } else if showsArtistPage {
                let palette = detailPalette ?? .fallback
                let color = Color(nsColor: palette.monitorBackground(for: .dark))
                LinearGradient(colors: [Color(nsColor: palette.dynamicBackgroundColor).opacity(0.62),
                                        .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                    .background(color)
                    .padding(.leading, -shelfInsets.leading)
                    .padding(.trailing, -shelfInsets.trailing)
                    .ignoresSafeArea(.container, edges: [.top, .bottom])
                    .allowsHitTesting(false)
            } else if showsAlbumPage {
                albumSurface
                    .padding(.leading, -shelfInsets.leading)
                    .padding(.trailing, -shelfInsets.trailing)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
            } else if let palette = detailPalette {
                let artworkColor = Color(nsColor: palette.dynamicBackgroundColor)
                LinearGradient(colors: [
                    artworkColor.opacity(colorScheme == .light ? 0.42 : 0.50),
                    artworkColor.opacity(colorScheme == .light ? 0.25 : 0.34),
                    artworkColor.opacity(colorScheme == .light ? 0.10 : 0.18)
                ], startPoint: .top, endPoint: .bottom)
                    .padding(.leading, -shelfInsets.leading)
                    .padding(.trailing, -shelfInsets.trailing)
                    .ignoresSafeArea(.container, edges: .top)
                    .allowsHitTesting(false)
            }
        }
        .animation(detailPageChangeAnimation, value: albumSurface)
        .disabled(editorialModal != nil || artistInfo != nil)
        .accessibilityHidden(editorialModal != nil || artistInfo != nil)
        .overlay(alignment: .center) {
            if editorialModal != nil || artistInfo != nil {
                GeometryReader { geometry in
                    ZStack {
                        Color.black.opacity(0.48)
                            .padding(.leading, -shelfInsets.leading)
                            .padding(.trailing, -shelfInsets.trailing)
                            .ignoresSafeArea()
                            .onTapGesture {
                                editorialModal = nil
                                artistInfo = nil
                            }
                            .accessibilityHidden(true)
                        if let artistInfo {
                            artistInfoPanel(artistInfo, height: geometry.size.height)
                                .frame(width: min(680, max(1, geometry.size.width - 48)),
                                       height: min(740, max(1, geometry.size.height - 48)))
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                                .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
                        } else if let editorialModal {
                            editorialModal.content { self.editorialModal = nil }
                                .frame(width: min(620, max(1, geometry.size.width - 48)),
                                       height: min(500, max(1, geometry.size.height - 48)))
                                .background(.background, in: RoundedRectangle(cornerRadius: 16))
                                .shadow(color: .black.opacity(0.35), radius: 20, y: 8)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: editorialModal != nil || artistInfo != nil)
        .preference(key: LightAlbumSurfaceKey.self, value: showsAlbumPage && detailAppearance == .light ? albumSurface : nil)
        .environment(\.colorScheme, detailAppearance)
        .tint(controlTint)
        .accentColor(controlTint)
        .environment(\.musicCardModel, model)
        .environment(\.saveMusicCardAsset, saveCatalogAsset)
        .sheet(item: $musicVideo) { request in
            MusicVideoDetailView(request: request, model: model)
        }
        .onChange(of: pendingPageIdentity, initial: true) { _, identity in
            guard let identity, identity != presentedPage.identity else { return }
            withAnimation(detailAnimation) {
                presentedPage = requestedPage
            }
        }
        .onChange(of: visiblePage.identity) { oldIdentity, newIdentity in
            guard oldIdentity != newIdentity else { return }
            categoryTitleScroll = nil
            searchFocused = false
        }
        .onChange(of: model.section) { _, section in
            guard section != .search else { return }
            searchFocused = false
        }
        .onChange(of: detailArtwork) {
            if visiblePage.identity == presentedPage.identity { presentedPage = visiblePage }
        }
        .task(id: missingPoster) {
            if missingPoster != nil, let item = visiblePage.album ?? visiblePage.playlist?.asAlbumContext {
                await model.loadCollectionPoster(for: item.id, playlist: visiblePage.playlist != nil, tall: prefersPortrait)
            }
        }
        .task(id: detailArtwork) {
            guard let url = detailArtwork else {
                withAnimation(detailAnimation) { artworkTheme = nil }
                return
            }

            let palette = await AlbumArtworkCache.palette(for: url)
            guard !Task.isCancelled, detailArtwork == url else { return }
            withAnimation(detailAnimation) { artworkTheme = palette.map { (url, $0) } }
        }
        .alert("无法保存素材", isPresented: Binding(
            get: { assetSaveError != nil },
            set: { if !$0 { assetSaveError = nil } }
        )) {
            Button("好", role: .cancel) { assetSaveError = nil }
        } message: {
            Text(assetSaveError ?? "")
        }
        .modifier(WorkspaceScrollEdgeVisibility(edges: .top))
        .onAppear {
            model.refresh(checkWrapper: false)
            model.loadLibrary()
            if let category = model.openedCategory { model.reloadCategory(category) }
        }
        .sheet(isPresented: $model.loginPresented) { loginSheet.frame(width: 380).padding(24) }
    }

    private var categoryHeaderAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.15)
    }

    @ViewBuilder
    private var browseHeader: some View {
        if showsCategoryPage {
            browseHeaderContent
                .padding(.horizontal, 24)
                .padding(.bottom, headerEdgeInset)
                .background {
                    Rectangle()
                        .fill(.ultraThinMaterial)
                        .opacity(reduceTransparency ? 1 : 0.8)
                        .overlay {
                            if colorScheme == .light {
                                Color(white: 0.97).opacity(reduceTransparency ? 1 : 0.56)
                            }
                        }
                        .opacity(isHoveringBrowseHeader ? 1 : 0)
                        .animation(categoryHeaderAnimation, value: isHoveringBrowseHeader)
                        .allowsHitTesting(false)
                }
                .contentShape(Rectangle())
                .onHover { isHoveringBrowseHeader = $0 }
                .onDisappear { isHoveringBrowseHeader = false }
                .padding(.horizontal, -24)
                .padding(.bottom, -headerEdgeInset)
        } else {
            browseHeaderContent.background {
                if immersiveAlbum {
                    LinearGradient(colors: detailAppearance == .light ? [.white.opacity(0.22), .clear] : [.black.opacity(0.42), .black.opacity(0.16), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .padding(.horizontal, -24).padding(.bottom, -18)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var browseHeaderContent: some View {
        TimelineView(.periodic(from: .now, by: 2)) { context in
            let catalogExpired = model.catalogAuthorizationExpired(at: context.date)
            VStack(alignment: .leading, spacing: 8) {
                headerBar(catalogExpired: catalogExpired)
                    .padding(.leading, toolbarInset)
                if catalogExpired {
                    Label("Apple Music 目录授权已过期。音质徽标、排行榜和部分搜索结果可能缺失。请查看右上角的「登录与插件状态」。",
                          systemImage: "exclamationmark.triangle")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                }
            }
            .onChange(of: context.date) { _, _ in model.refreshLoginStatus() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.refreshLoginStatus()
            }
        }
        .padding(.top, headerEdgeInset)
    }

    /// 顶部栏：返回（仅详情页显示）+ 居中搜索框 + 右侧下载/设置。
    private func headerBar(catalogExpired: Bool) -> some View {
        GeometryReader { bounds in
            // Measure after reserving the traffic lights and sidebar toggle.
            let iconsOnly = bounds.size.width < 390
            let searchFits = bounds.size.width >= 650
            HStack(spacing: iconsOnly ? 6 : WorkspaceToolbar.spacing) {
                browseNavigationButton
                if showsCategoryPage, let category = visiblePage.category {
                    Text(category.name)
                        .font(.system(size: 16, weight: .semibold))
                        .lineLimit(1)
                        .opacity(isHoveringBrowseHeader ? 1 : 0)
                        .animation(categoryHeaderAnimation, value: isHoveringBrowseHeader)
                        .layoutPriority(1)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityHidden(!isHoveringBrowseHeader)
                }
                Spacer(minLength: 0)
                if searchExpanded || searchFits {
                    searchField
                        .frame(minWidth: 0, maxWidth: 320)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    searchButton().transition(.opacity)
                }
                if combinesToolbarActions {
                    combinedToolbarControl(catalogExpired: catalogExpired)
                } else {
                    sectionToggle()
                    statusControl(catalogExpired: catalogExpired)
                }
            }
            .frame(width: bounds.size.width, height: headerControlHeight)
            .onChange(of: searchFits, initial: true) { _, fits in
                searchCanExpand = fits
                if !fits && !searchFocused { searchExpanded = false }
            }
        }
        .frame(height: headerControlHeight)
        .padding(.leading, -headerOverhang)
        .padding(.trailing, -12)
    }

    /// 有详情层级时顶部左侧才出现返回按钮。
    /// 播放列表、专辑、艺人、分类任一层级打开都要显示，漏一个就点不回上一级。
    private var showsBackButton: Bool {
        model.section != .search
            || model.openedPlaylist != nil
            || model.openedAlbum != nil
            || model.openedArtist != nil
            || model.openedCategory != nil
    }

    private var browseNavigationButton: some View {
        WorkspaceToolbarButton(label: showsBackButton ? "返回上一级" : "下载器主页",
                               symbol: showsBackButton ? "chevron.left" : "house",
                               shortcut: showsBackButton ? "\u{1b}" : "") {
            if model.section != .search {
                withAnimation(detailAnimation) { model.section = .search }
            } else if model.openedAlbum == nil, model.openedPlaylist == nil,
               let artist = model.openedArtist, artistSelection?.artistID == artist.id {
                artistSelection = nil
            } else if showsBackButton {
                model.goBackFromDetail()
            } else {
                model.clearDetailStack()
                model.searchText = ""
                model.resetSearchState()
                model.section = .search
                browseReloadID += 1
            }
        }
        .help(Text(LocalizedStringKey(showsBackButton ? "返回上一级" : "下载器主页")))
    }

    /// 右侧「下载 / 设置」分段按钮。
    /// 搜索页没有单独的切换按钮：点左侧返回或直接输入关键词即可回到搜索。
    private func sectionToggle() -> some View {
        HStack(spacing: 6) {
            ForEach([MusicSection.download, .settings]) { section in
                WorkspaceToolbarButton(label: section.rawValue,
                                       symbol: section == .download ? "arrow.down.circle" : "gearshape",
                                       selected: model.section == section) {
                    model.section = section
                }
                .help(Text(LocalizedStringKey(section.rawValue)))
            }
        }
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.section)
    }

    @State private var searchExpanded = false
    @State private var searchCanExpand = false
    @FocusState private var searchFocused: Bool

    private func searchButton() -> some View {
        WorkspaceToolbarButton(label: "打开搜索", symbol: "magnifyingglass") {
            withAnimation(detailAnimation) {
                searchExpanded = true
                searchFocused = true
            }
        }
    }

    /// 居中搜索框：回车或点放大镜发起搜索。
    private var searchField: some View {
        HStack(spacing: 7) {
            // 放大镜做成按钮：回车在某些输入法/焦点状态下不可靠，
            // 给一个确定的点击入口。
            Button(action: submitSearch) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("搜索")
            .accessibilityLabel("搜索 Apple Music")

            TextField("搜索 Apple Music", text: $model.searchText, prompt: Text("Apple Music"))
                .textFieldStyle(.plain)
                .frame(minWidth: 0, maxWidth: .infinity)
                .focused($searchFocused)
                .onSubmit { submitSearch() }
                .onChange(of: model.searchText) { _, newValue in
                    // 关键词清空时复位上一次搜索状态，避免残留错误挡住浏览分类。
                    if newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        model.resetSearchState()
                    }
                }

            if !model.searchText.isEmpty {
                Button {
                    model.searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("清除")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: headerControlHeight)
        .modifier(WorkspaceGlassCapsule())
    }

    /// 从顶部搜索框发起搜索，并确保停留在搜索页。
    private func submitSearch() {
        searchFocused = false
        withAnimation(detailAnimation) { searchExpanded = searchCanExpand }
        model.section = .search
        model.searchCatalog()
    }

    private func statusControl(catalogExpired: Bool) -> some View {
        let ready = model.loginCached && !catalogExpired
        return WorkspaceToolbarButton(label: "登录与插件状态",
                                      symbol: ready ? "checkmark" : "exclamationmark") {
            model.statusExpanded.toggle()
            if model.statusExpanded { model.refresh() }
        }
        .help("登录与插件状态")
        .accessibilityLabel("登录与插件状态")
        .accessibilityValue(catalogExpired ? "目录授权已过期" : ready ? "目录已配置" : "目录未配置")
        .popover(isPresented: $model.statusExpanded, arrowEdge: .top) {
            statusDetails(catalogExpired: catalogExpired)
        }
    }

    @State private var toolbarActionsExpanded = false

    private func combinedToolbarControl(catalogExpired: Bool) -> some View {
        let ready = model.loginCached && !catalogExpired
        return WorkspaceToolbarButton(label: "下载、设置、登录与插件状态",
                                      symbol: ready ? "checkmark" : "exclamationmark") {
            toolbarActionsExpanded.toggle()
        }
        .help("下载、设置、登录与插件状态")
        .accessibilityLabel("下载、设置、登录与插件状态")
        .accessibilityValue(catalogExpired ? "目录授权已过期" : ready ? "目录已配置" : "目录未配置")
        .popover(isPresented: $toolbarActionsExpanded, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Button("下载", systemImage: "arrow.down.circle") {
                        toolbarActionsExpanded = false
                        model.section = .download
                    }
                    Button("设置", systemImage: "gearshape") {
                        toolbarActionsExpanded = false
                        model.section = .settings
                    }
                }
                Divider()
                statusActions(compact: true)
                Divider()
                statusRows(catalogExpired: catalogExpired, compact: true)
            }
            .padding(14)
            .frame(width: 164, alignment: .leading)
            .onAppear { model.refresh() }
        }
    }

    private func statusDetails(catalogExpired: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            statusRows(catalogExpired: catalogExpired)
            Divider()
            statusActions()
        }
        .padding(14)
        .frame(width: 252, alignment: .leading)
    }

    @ViewBuilder
    private func statusRows(catalogExpired: Bool, compact: Bool = false) -> some View {
        statusRow("Apple Music", value: model.loginCached ? "已登录" : "未登录", good: model.loginCached)
        if catalogExpired {
            statusRow("Apple Music 目录授权", value: "已过期", good: false)
        }
        statusRow(compact ? "wrapper" : "wrapper-lite", value: model.wrapperRunning ? "已连接" : "未运行", good: model.wrapperRunning)
        statusRow("amdl 核心", value: model.coreURL == nil ? "未找到" : "就绪", good: model.coreURL != nil)
        statusRow("ffmpeg", value: model.ffmpegAvailable ? "已安装" : "未安装", good: model.ffmpegAvailable)
    }

    @ViewBuilder
    private func statusActions(compact: Bool = false) -> some View {
        if model.loginCached {
            Button(compact ? "启动 wrapper" : "启动 wrapper-lite", systemImage: "play.fill") { model.startWrapper() }
                .disabled(model.wrapperRunning || model.wrapperStarting || model.loginInProgress)
        }
        Button("打开 Docker", systemImage: "arrow.up.forward.app") { model.openDocker() }
        Button(model.loginCached ? "切换 AM 账号" : "登录 Apple Music…", systemImage: "person.crop.circle") {
            model.loginPresented = true
        }
        if !compact, !model.statusMessage.isEmpty {
            Text(model.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func statusRow(_ name: String, value: String, good: Bool) -> some View { HStack { Circle().fill(good ? .green : .orange).frame(width: 7, height: 7); Text(name); Spacer(); Text(value).foregroundStyle(.secondary) }.font(.caption) }

    private var downloadSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // 链接下载
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("链接下载").font(.headline)
                    Spacer()
                    Picker("音质", selection: $model.quality) {
                        Text("杜比全景声").tag("atmos")
                        Text("ALAC 无损").tag("alac")
                        Text("高品质").tag("aac")
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
                TextEditor(text: $model.urlText)
                    .font(.system(.body, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    .frame(height: 76)
                    .overlay(alignment: .topLeading) {
                        if model.urlText.isEmpty {
                            Text("https://music.apple.com/…")
                                .foregroundStyle(.tertiary)
                                .padding(.leading, 13).padding(.top, 14)
                                .allowsHitTesting(false)
                        }
                    }
                HStack(spacing: 8) {
                    Button { model.startDownload() } label: {
                        Label(model.isRunning ? "加入队列" : "开始下载", systemImage: "arrow.down")
                    }
                    .workspaceButton(prominent: true)
                    .controlSize(.small)
                    .disabled(model.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if model.isRunning {
                        Button(role: .destructive) { model.stop() } label: {
                            Label("停止音频下载", systemImage: "stop.fill")
                        }
                        .workspaceButton()
                        .controlSize(.small)
                    }
                    Spacer()
                    Text("\(model.queuedCount) 个待处理")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .modifier(WorkspaceGlass(shape: RoundedRectangle(cornerRadius: 10)))

            // 任务列表
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("下载任务").font(.headline)
                    Spacer()
                    Button("清理已完成", systemImage: "trash") { model.clearFinishedJobs() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .disabled(!model.jobs.contains { !$0.isActive })
                }
                if model.jobs.isEmpty {
                    Text("暂无下载任务").font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 10)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(Array(model.jobs.enumerated()), id: \.element.id) { index, job in
                                if index > 0 { Divider().padding(.leading, 52) }
                                downloadJobRow(job)
                            }
                        }
                    }
                    .frame(maxHeight: 220)
                }
            }
            .padding(12)
            .modifier(WorkspaceGlass(shape: RoundedRectangle(cornerRadius: 10)))

            // 日志固定在底部
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("日志").font(.headline)
                    Spacer()
                    Button("清空", systemImage: "trash") { model.clearOutput() }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                }
                logView
            }
            .padding(12)
            .modifier(WorkspaceGlass(shape: RoundedRectangle(cornerRadius: 10)))
        }
        .padding(.vertical, 8)
    }

    private func downloadJobRow(_ job: MusicDownloadJob) -> some View {
        HStack(spacing: 10) {
            AsyncImage(url: job.artworkURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    ZStack { Rectangle().fill(.quaternary); Image(systemName: "music.note").foregroundStyle(.secondary) }
                }
            }
            .frame(width: 32, height: 32)
            .clipShape(RoundedRectangle(cornerRadius: 5))

            VStack(alignment: .leading, spacing: 2) {
                Text(job.title).font(.callout).lineLimit(1)
                Text([job.artist, job.kind.rawValue].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                if case let .running(percent) = job.state, let percent {
                    ProgressView(value: Double(percent), total: 100)
                        .frame(width: 60)
                } else if job.isActive {
                    ProgressView().controlSize(.mini)
                }
                Text(job.stateText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(job.isActive ? .secondary : .tertiary)
                    .frame(minWidth: 46, alignment: .trailing)
            }
        }
        .padding(.vertical, 6)
    }

    private var searchSection: some View {
        ZStack(alignment: .topLeading) {
            Group {
                if let playlist = visiblePage.playlist {
                    GeometryReader { viewport in
                        playlistDetailView(playlist, viewport: viewport.size)
                    }
                } else if let album = visiblePage.album {
                    GeometryReader { viewport in
                        albumDetailView(album, viewport: viewport.size)
                    }
                } else if let artist = visiblePage.artist {
                    artistDetailView(artist)
                } else if let category = visiblePage.category {
                    categoryDetailView(category)
                } else {
                    searchResultsList
                }
            }
            .allowsHitTesting(pendingPageIdentity == visiblePage.identity)
            .id(visiblePage.identity)
            .transition(detailPageTransition)
        }
        .animation(detailPageChangeAnimation, value: visiblePage.identity)
    }

    private var artistPageAnimation: Animation? { detailAnimation }

    private var detailAnimation: Animation? {
        AppMotion.page(reduceMotion: reduceMotion)
    }

    private var detailPageChangeAnimation: Animation? {
        guard !reduceMotion else { return nil }
        return showsAlbumPage ? .easeInOut(duration: 0.42) : detailAnimation
    }

    private var detailPageTransition: AnyTransition {
        guard showsAlbumPage else { return AppMotion.pageTransition(reduceMotion: reduceMotion) }
        return reduceMotion ? .identity : .opacity
    }

    /// 顶部搜索栏：综合搜索，一次返回专辑 / 单曲 / 艺人。
    @ViewBuilder private var searchResultsList: some View {
        if model.searchResults.isEmpty {
            if !model.isSearching {
                // 搜索框为空时永远先给浏览分类：错误和空结果都只属于某次具体搜索，
                // 清空关键词后不该继续挡住分类入口。
                if model.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    browseCategoriesGrid
                } else if let error = model.searchError {
                    ContentUnavailableView("搜索失败", systemImage: "exclamationmark.magnifyingglass",
                                           description: Text(error))
                } else if model.lastSearchedTerm.isEmpty {
                    browseCategoriesGrid
                } else {
                    ContentUnavailableView("没有搜索结果", systemImage: "music.note.list",
                                           description: Text("换个关键词试试"))
                }
            }
        } else {
            // 每个分区占一整行，行内横向滑动；空分区不渲染。
            browseScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if !model.topResults.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("最佳结果").font(.title3.weight(.semibold))
                            browseHorizontalScrollView(key: "\(visiblePage.identity)-top-results", showsIndicators: true) {
                                LazyHGrid(rows: Array(repeating: GridItem(.fixed(72), spacing: 12),
                                                     count: min(2, model.topResults.count)), spacing: 12) {
                                    ForEach(model.topResults) { hit in
                                        let result = hit.result
                                        let isArtist = hit.section == .artists
                                        let isPlayable = hit.section == .songs || hit.section == .musicVideos
                                        let subtitle = isArtist ? "艺人" :
                                            [hit.section.itemLabel, result.artistName].compactMap { $0 }.joined(separator: " · ")
                                        MusicResultTile(result: result, subtitle: subtitle, artworkSize: 42,
                                                        isArtist: isArtist, showsMenu: isPlayable,
                                                        badges: qualityBadges(for: result.audioTraits)) {
                                            openSearchHit(hit)
                                        }
                                        .padding(10)
                                        .frame(width: 250, height: 72)
                                        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 10)
                                                .strokeBorder(.primary.opacity(0.08))
                                                .allowsHitTesting(false)
                                        }
                                    }
                                }
                            }
                            .modifier(MusicShelfUnderlay(insets: shelfInsets))
                        }
                    }

                    ForEach([MusicSearchHit.Section.artists, .albums, .songs, .playlists, .musicVideos]) { section in
                        let hits = model.searchResults.filter { $0.section == section }
                        if section == .songs {
                            songShelf(section.rawValue, songs: hits.map(\.result), play: playArtistSong)
                        } else if !hits.isEmpty {
                            SearchSectionRow(
                                title: section.rawValue,
                                hits: hits,
                                shelfInsets: shelfInsets,
                                scrollOffsets: browseScrollOffsets,
                                scrollKey: "\(visiblePage.identity)-section-\(section.rawValue)",
                                badges: { qualityBadges(for: $0.audioTraits) },
                                play: { playSearchHit($0) },
                                open: { openSearchHit($0) }
                            )
                        }
                    }
                }
                .padding(.vertical, 6)
                .padding(.bottom, transportBottomInset)
            }
            .modifier(MusicShelfUnderlay(insets: shelfInsets))
        }
    }

    @ViewBuilder
    private func songShelf(_ title: String, songs: [MusicSearchResult], showAlbum: Bool = false,
                           onViewAll: (() -> Void)? = nil,
                           play: @escaping (MusicSearchResult) -> Void) -> some View {
        if !songs.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                artistSectionHeading(title, onViewAll: onViewAll)
                browseHorizontalScrollView(key: "\(visiblePage.identity)-songs-\(title)", showsIndicators: true) {
                    songShelfGrid(songs, showAlbum: showAlbum, rowHeight: 54, rowSpacing: 3, play: play)
                }
                .modifier(MusicShelfUnderlay(insets: shelfInsets))
            }
        }
    }

    private func songShelfGrid(_ songs: [MusicSearchResult], showAlbum: Bool,
                               rowHeight: CGFloat, rowSpacing: CGFloat,
                               play: @escaping (MusicSearchResult) -> Void) -> some View {
    LazyHGrid(rows: Array(repeating: GridItem(.fixed(rowHeight), spacing: rowSpacing),
                         count: min(3, songs.count)), spacing: 18) {
        ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
            let subtitle = showAlbum
                ? [song.collectionName, song.releaseYear].compactMap { $0 }.joined(separator: " · ")
                : song.artistName ?? ""
            MusicResultTile(result: song, subtitle: subtitle, artworkSize: 44,
                            isArtist: false, showsMenu: true,
                            badges: qualityBadges(for: song.audioTraits)) {
                play(song)
            }
            .frame(width: 300, height: rowHeight)
            .overlay(alignment: .bottom) {
                if index % 3 != 2 && index + 1 < songs.count {
                    Divider().padding(.leading, 54)
                }
            }
        }
    }
    }

    /// 「浏览分类」卡片墙：复刻 Apple Music 网页版搜索页未输入时的分类入口。
    /// 按可用宽度排列最小宽度为 170pt 的卡片。
    @State private var browseCategories: [BrowseCategory]?
    @State private var browseLoadFailed = false
    @State private var browseReloadID = 0
    @State private var lastBrowseLoad: (storefront: String, language: String, reload: Int, date: Date)?

    private var browseCategoriesGrid: some View {
        browseScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("浏览分类")
                    .font(.title3.weight(.semibold))
                    .padding(.leading, 2)

                if browseLoadFailed {
                    ContentUnavailableView {
                        Label("无法加载浏览分类", systemImage: "wifi.exclamationmark")
                    } actions: {
                        Button("重试") { browseReloadID += 1 }
                    }
                } else if browseCategories == nil {
                    ProgressView("正在加载浏览分类…")
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 170), spacing: 12)],
                    spacing: 12
                ) {
                    ForEach(browseCategories ?? []) { category in
                        BrowseCategoryCard(category: category) {
                            browseScrollOffsets["category-\(category.id)"] = nil
                            categoryTitleScroll = nil
                            model.openCategory(category)
                        }
                    }
                }
            }
            .padding(.bottom, transportBottomInset)
        }
        .task(id: "\(locale.identifier)-\(browseReloadID)") {
            let storefront = await model.catalogStorefront()
            guard !Task.isCancelled else { return }
            let reload = browseReloadID
            if let lastBrowseLoad, lastBrowseLoad.storefront == storefront,
               lastBrowseLoad.language == locale.identifier, lastBrowseLoad.reload == reload, browseCategories != nil,
               Date().timeIntervalSince(lastBrowseLoad.date) < 300 { return }
            if lastBrowseLoad?.storefront != storefront || lastBrowseLoad?.language != locale.identifier { browseCategories = nil }
            browseLoadFailed = false
            let categories = await CuratorScraper.fetchBrowseCategories(storefront: storefront)
            guard !Task.isCancelled else { return }
            if let categories {
                browseCategories = categories
                lastBrowseLoad = (storefront, locale.identifier, reload, Date())
            }
            browseLoadFailed = browseCategories == nil
        }
    }

    /// 专辑页返回按钮的文字：说明会退到哪一层。
    private var albumBackTitle: String {
        if model.openedArtist != nil { return "艺人" }
        if model.openedCategory != nil { return "分类" }
        return "搜索结果"
    }

    // MARK: - 分类页

    /// 分类页：顶部返回 + 分类标题，下面是该分类的专辑网格。
    private func categoryDetailView(_ category: BrowseCategory) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 抓到了编辑推荐分区就渲染分区页；加载中显示进度；否则回退 genre 网格。
            if category.isCharts {
                curatorDetailView(category, sections: model.categorySections)
            } else if !model.categorySections.isEmpty {
                curatorDetailView(category, sections: model.categorySections)
            } else if model.isLoadingCategory {
                categoryLoadingView(category)
            } else {
                categoryGenreView(category)
            }
        }
    }

    /// 分类页加载态：保留标题，内容区显示进度。
    private func categoryLoadingView(_ category: BrowseCategory) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if category.usesScrollingTitle {
                categoryPageTitle(category)
            } else {
                categoryHeader(category)
            }
            ProgressView("正在载入分类内容…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 12)
        }
    }

    /// 分类页统一头部：分类色块缩略图 + 名称。
    private func categoryHeader(_ category: BrowseCategory) -> some View {
        HStack(spacing: 12) {
            AsyncImage(url: category.artworkURL(width: 88)) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    category.backgroundColor
                }
            }
            .frame(width: 88, height: 50)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            Text(category.name)
                .font(.title.weight(.bold))
            Spacer()
            if category.isCharts {
                Picker("音乐流派", selection: Binding(
                    get: { model.chartGenre },
                    set: { model.selectChartGenre($0) }
                )) {
                    ForEach(BrowseCategory.chartGenres, id: \.id) { genre in
                        Text(genre.name).tag(genre.id)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        }
        .padding(.bottom, 14)
    }

    /// 编辑推荐页：标题 + 多个横向滑动分区，和 music.apple.com 的 curator 页一致。
    private func curatorDetailView(_ category: BrowseCategory, sections: [CuratorSection]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if category.isCharts {
                categoryHeader(category)
            } else if !category.usesScrollingTitle {
                Text(category.name)
                    .font(.system(size: 30, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, 12)
                    .padding(.bottom, 20)
            }

            if category.isCharts && model.isLoadingCategory {
                ProgressView("正在加载排行榜…")
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else if category.isCharts, let error = model.categoryError {
                ContentUnavailableView {
                    Label(error, systemImage: "chart.bar")
                } actions: {
                    Button("重试") { model.reloadCategory(category) }
                }
            } else {
            browseScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if category.usesScrollingTitle {
                        scrollingCategoryTitle(category)
                            .padding(.top, 12)
                    }
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            if section.items.first?.isHero != true {
                                artistSectionHeading(section.title, onViewAll: category.isCharts
                                    ? section.seeAllURL.map { url in { NSWorkspace.shared.open(url) } }
                                    : nil)
                            }
                            browseHorizontalScrollView(key: "\(visiblePage.identity)-curator-\(section.id)-\(model.chartGenre)") {
                                Group {
                                    if category.isCharts && section.items.first?.kind == .song {
                                        chartSongGrid(section.items)
                                    } else {
                                        LazyHStack(alignment: .top, spacing: section.items.first?.isHero == true ? 20 : 14) {
                                            ForEach(section.items) { item in
                                                CuratorItemCard(
                                                    item: item,
                                                    showsHeroDescriptionOverlay: !category.isFeatured
                                                ) { openCuratorItem(item) }
                                            }
                                        }
                                    }
                                }
                                .padding(.horizontal, 2)
                                .padding(.vertical, 2)
                            }
                            .modifier(MusicShelfUnderlay(insets: shelfInsets))
                        }
                    }
                }
                .padding(.bottom, transportBottomInset)
            }
            .coordinateSpace(name: category.id)
            .modifier(MusicShelfUnderlay(insets: shelfInsets))
            }
        }
    }

    private func categoryPageTitle(_ category: BrowseCategory) -> some View {
        Text(category.name)
            .font(.system(size: 30, weight: .bold))
            .accessibilityAddTraits(.isHeader)
    }

    private func scrollingCategoryTitle(_ category: BrowseCategory) -> some View {
        categoryPageTitle(category)
            .opacity(1 - categoryTitleProgress)
            .accessibilityHidden(categoryTitleProgress >= 0.5)
            .onGeometryChange(for: CGFloat.self) { geometry in
                let title = geometry.frame(in: .named(category.id))
                return min(1, max(0, (headerHeight - title.maxY) / max(1, title.height)))
            } action: { progress in
                guard visiblePage.category?.id == category.id else { return }
                categoryTitleScroll = (category.id, progress)
            }
    }

    private func chartSongGrid(_ items: [CuratorItem]) -> some View {
        let rowsPerColumn = 3
        let rowHeight: CGFloat = 58
        let rankWidth: CGFloat = 32
        let artworkSize: CGFloat = 44
        let spacing: CGFloat = 10
        return LazyHGrid(rows: Array(repeating: GridItem(.fixed(rowHeight), spacing: 0),
                                     count: min(rowsPerColumn, items.count)), spacing: 20) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let song = MusicSearchResult(trackId: Int(item.itemID), collectionId: nil,
                                             trackName: item.title, collectionName: nil, artistName: item.subtitle,
                                                     artworkUrl100: item.artworkURL(side: artworkSize)?.absoluteString,
                                             trackViewUrl: item.url, collectionViewUrl: nil,
                                             kind: "song", primaryGenreName: nil, audioTraits: item.audioTraits)
                HStack(spacing: spacing) {
                    Text("\(index + 1)")
                        .font(.callout.weight(.semibold).monospacedDigit())
                        .frame(width: rankWidth)
                        .accessibilityLabel("第 \(index + 1) 名")
                    MusicResultTile(result: song, subtitle: item.subtitle, artworkSize: artworkSize,
                                    isArtist: false, showsMenu: true,
                                    badges: qualityBadges(for: song.audioTraits), menuTint: .red) {
                        playArtistSong(song)
                    }
                }
                .frame(width: 310, height: rowHeight)
                .overlay(alignment: .bottom) {
                    if index % rowsPerColumn < rowsPerColumn - 1 && index + 1 < items.count {
                        Divider()
                            .padding(.leading, rankWidth + artworkSize + spacing * 2)
                            .allowsHitTesting(false)
                    }
                }
            }
        }
    }

    /// 点击编辑推荐卡片：专辑进详情、艺人进艺人页、播放列表进列表页、MV 直接播。
    private func openCuratorItem(_ item: CuratorItem) {
        switch item.kind {
        case .album:
            guard !item.itemID.isEmpty, let cid = Int(item.itemID) else { return }
            model.openAlbum(collectionID: String(cid),
                            fallbackName: item.title,
                            fallbackArtist: item.subtitle,
                            artworkURL: item.artworkURL(side: 300))
        case .artist:
            guard !item.itemID.isEmpty else { return }
            model.openArtist(artistID: item.itemID,
                             fallbackName: item.title,
                             artworkURL: item.artworkURL(side: 300))
        case .playlist:
            guard item.itemID.hasPrefix("pl.") else { return }
            model.openPlaylist(id: item.itemID,
                               fallbackName: item.title,
                               curator: item.subtitle,
                               artworkURL: item.artworkURL(side: 300))
        case .radioStation:
            // 电台暂不支持直接播放，按名称搜索给出反馈。
            model.searchText = item.title
            model.section = .search
            model.searchCatalog()
        case .musicVideo:
            openMusicVideo(id: item.itemID, title: item.title, url: item.url, artist: item.subtitle, artwork: item.artworkURL(side: 450))
        case .song:
            model.searchText = item.title
            model.section = .search
            model.searchCatalog()
        }
    }

    /// 没有编辑推荐数据时的兜底：按 genre 排行榜展示专辑网格。
    private func categoryGenreView(_ category: BrowseCategory) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if category.usesScrollingTitle {
                categoryPageTitle(category)
            } else {
                categoryHeader(category)
            }

            if model.isLoadingCategory {
                ProgressView("正在载入分类内容…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else if let error = model.categoryError {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 12)
            } else if model.categoryAlbums.isEmpty {
                ContentUnavailableView("该分类暂无内容", systemImage: "square.grid.2x2",
                                       description: Text("换一个分类试试"))
            } else {
                browseScrollView {
                    LazyVGrid(
                        columns: [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: 16)],
                        spacing: 18
                    ) {
                        ForEach(model.categoryAlbums) { album in
                            CategoryAlbumTile(album: album) {
                                openAlbumIfAvailable(album)
                            }
                        }
                    }
                    .padding(.bottom, transportBottomInset)
                }
            }
        }
    }

    // MARK: - 艺人页

    /// 艺人页：返回按钮 + 艺人头部 + 热门歌曲 + 专辑网格。
    // MARK: - 播放列表页

    /// 播放列表详情：封面 + 标题 + 策展人，下面是曲目列表。
    private func playlistDetailView(_ playlist: PlaylistDetail, viewport: CGSize) -> some View {
        browseScrollView {
            LazyVStack(spacing: 0) {
                collectionHeader(playlist.asAlbumContext, viewport: viewport, playlist: playlist)
                if model.isLoadingPlaylist {
                    ProgressView("正在载入曲目…").padding()
                } else if model.playlistError == nil && playlist.tracks.isEmpty {
                    ContentUnavailableView("播放列表为空", systemImage: "music.note.list",
                                           description: Text("该列表没有可播放的曲目"))
                } else if model.playlistError == nil {
                    if viewport.width >= 720 { PlaylistTrackRow.columnHeaders }
                    ForEach(Array(playlist.tracks.enumerated()), id: \.offset) { index, track in
                        PlaylistTrackRow(
                            track: track,
                            narrow: viewport.width < 720,
                            showsBestQuality: model.detectBestQuality,
                            realQuality: model.bestQualityLabels[track.trackId.map(String.init) ?? ""],
                            badges: qualityBadges(for: track.audioTraits),
                            play: { playPlaylistTrack(track, playlist: playlist) },
                            openArtist: { artist in
                                model.openArtist(artistID: artist.id, fallbackName: artist.name, artworkURL: nil)
                            },
                            openAlbum: { openTrackAlbum(track) },
                            download: { model.openPlaylistTrackVariants(track, playlist: playlist) }
                        )
                        .overlay(alignment: .top) {
                            if index > 0 {
                                Divider().padding(.leading, 50).allowsHitTesting(false)
                            }
                        }
                    }
                    playlistTrackSummary(playlist)

                    if !playlist.featuredArtists.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            artistSectionHeading("精选艺人", onViewAll: nil)
                            browseHorizontalScrollView(key: "playlist-\(playlist.id)-featured-artists") {
                                LazyHStack(alignment: .top, spacing: 14) {
                                    ForEach(playlist.featuredArtists) { artist in
                                        CuratorItemCard(item: artist) {
                                            openCuratorItem(artist)
                                        }
                                    }
                                }
                                .padding(.horizontal, 2)
                                .padding(.vertical, 2)
                            }
                            .modifier(MusicShelfUnderlay(insets: shelfInsets))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 20)
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, transportBottomInset)
        }
        .modifier(MusicShelfUnderlay(insets: EdgeInsets(
            top: 0, leading: max(0, shelfInsets.leading - 24),
            bottom: 0, trailing: max(0, shelfInsets.trailing - 24)
        )))
        .padding(.horizontal, -24)
        .sheet(isPresented: $model.downloadVariantsPresented) {
            // 播放列表复用专辑的档位面板：用一个临时上下文承接曲目信息。
            downloadVariantsSheet(album: playlist.asAlbumContext)
        }
    }

    /// 播放列表头部的批量操作按钮：与专辑页同构。
    private func playlistTrackSummary(_ playlist: PlaylistDetail) -> some View {
        let count = playlist.tracks.count
        let duration = playlist.tracks.reduce(0) { $0 + max(0, $1.durationMilliseconds ?? 0) }
        let minutes = duration / 60_000
        let durationText = minutes >= 60 ? "\(minutes / 60) 小时 \(minutes % 60) 分钟" : "\(minutes) 分钟"
        let countText = playlist.hasMoreTracks ? "已加载 \(count) 首歌曲" : "\(count) 首歌曲"
        return Text(minutes > 0 ? "\(countText)，\(durationText)" : countText)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 16)
    }

    private func playlistActionButtons(_ playlist: PlaylistDetail) -> some View {
        collectionButtons {
            Button {
                if let first = playlist.tracks.first(where: \.isPlayable) { playPlaylistTrack(first, playlist: playlist) }
            } label: {
                collectionActionLabel("播放", icon: "play.fill", prominent: true)
            }
            .disabled(!playlist.tracks.contains(where: \.isPlayable))
        } download: {
            Menu {
                if playlist.supportsAtmos {
                    Button("下载杜比全景声") { model.enqueuePlaylist(playlist, kind: .atmos) }
                }
                if playlist.supportsLossless {
                    Button("下载无损") { model.enqueuePlaylist(playlist, kind: .alac) }
                }
                Button("下载高品质") { model.enqueuePlaylist(playlist, kind: .aac) }
                Button("其他音质…") { model.openPlaylistVariants(playlist) }
                if let motion = CatalogArtworkMotion(square: playlist.animatedArtwork, tall: playlist.tallMotion) {
                    Button("下载动态插图…") {
                        saveCatalogAsset(.motion(motion), playlist.name + " - 动态插图")
                    }
                }
            } label: {
                collectionActionLabel("下载")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .disabled(playlist.tracks.isEmpty && playlist.animatedArtwork == nil && playlist.tallMotion == nil)
        } quality: {
            Button {
                model.toggleDetectBestQuality()
            } label: {
                collectionActionLabel(model.detectBestQuality ? "全部" : "检测")
            }
            .help(model.detectBestQuality ? "显示全部音质" : "检测最高品质")
            .accessibilityLabel(model.detectBestQuality ? "显示全部音质" : "检测最高品质")
            .disabled(playlist.tracks.isEmpty)
        }
    }

    /// 点击曲目里的专辑名：跳转专辑页。
    private func openArtistTrackAlbum(_ track: MusicSearchResult) {
        if track.albumID != nil {
            openTrackAlbum(track)
            return
        }
        Task {
            let artistID = model.openedArtist?.id
            guard let resolved = await model.resolveTrackAlbum(track),
                  let artistID, model.openedArtist?.id == artistID,
                  model.openedAlbum == nil, artistSelection?.artistID == artistID,
                  artistSelection?.collection == .songs else { return }
            openTrackAlbum(resolved)
        }
    }

    private func openTrackAlbum(_ track: MusicSearchResult) {
        guard let albumID = track.albumID, !albumID.isEmpty else { return }
        model.openAlbum(collectionID: albumID,
                        fallbackName: track.collectionName ?? track.title,
                        fallbackArtist: track.artistName,
                        artworkURL: track.artworkURL)
    }

    private func playPlaylistTrack(_ track: MusicSearchResult, playlist: PlaylistDetail? = nil) {
        guard track.isPlayable else { return }
        let playlistArtwork = track.albumID == nil && track.animatedArtworkURL == nil ? playlist : nil
        if track.kind?.hasSuffix("Video") == true {
            openMusicVideo(id: track.trackId.map(String.init), title: track.title, url: track.url, artist: track.artistName, artwork: track.artworkURL)
            return
        }
        bridge.play(id: track.id,
                    url: track.url,
                    title: track.title,
                    artist: track.artistName,
                    album: track.collectionName,
                    artworkURL: playlistArtwork?.artworkURL ?? track.playbackArtworkURL ?? track.artworkURL,
                    trackID: track.trackId.map(String.init),
                    collectionID: track.albumID,
                    audioTraits: track.audioTraits,
                    animatedArtworkURL: track.animatedArtworkURL ?? playlistArtwork?.animatedArtwork,
                    queue: playlist?.tracks.filter { $0.isPlayable && $0.kind?.hasSuffix("Video") != true }.map {
                        MusicPlaybackBridge.QueueTrack(id: $0.trackId.map(String.init) ?? $0.id, url: $0.url,
                                                       title: $0.title, artist: $0.artistName, collectionID: $0.albumID,
                                                       artworkURL: $0.playbackArtworkURL ?? $0.artworkURL,
                                                       animatedArtworkURL: $0.animatedArtworkURL,
                                                       audioTraits: $0.audioTraits,
                                                       portrait: .init(poster: $0.portraitPoster, video: $0.portraitVideo))
                    })
    }

    // MARK: - 艺人页

    private enum ArtistCollection: String {
        case songs = "热门歌曲"
        case albums = "专辑"
        case singles = "EP 与单曲"
        case videos = "音乐视频"
    }

    @State private var artistSelection: (artistID: String, collection: ArtistCollection)?

    @State private var artistShelfWidth: CGFloat = 0
    @State private var artistSongShelfMinX: CGFloat?

    @ViewBuilder
    private func artistSectionHeading(_ title: String, onViewAll: (() -> Void)?) -> some View {
        if let onViewAll {
            Button(action: onViewAll) {
                HStack(spacing: 6) {
                    Text(title).font(.title3.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看全部\(title)")
        } else {
            Text(title).font(.title3.weight(.semibold))
        }
    }

    private func artistShelfOverflows(columns: Int, itemWidth: CGFloat, spacing: CGFloat, padding: CGFloat = 0) -> Bool {
        guard columns > 0, artistShelfWidth > 0 else { return false }
        return CGFloat(columns) * itemWidth + CGFloat(columns - 1) * spacing + padding > artistShelfWidth
    }

    @ViewBuilder private func artistCollectionView(_ collection: ArtistCollection, artist: ArtistProfile) -> some View {
        browseScrollView(key: "artist-\(artist.id)-collection-\(collection.rawValue)") {
            VStack(alignment: .leading, spacing: 14) {
                if collection == .songs {
                    Text("热门歌曲").font(.largeTitle.bold())
                    LazyVStack(spacing: 0) {
                        ForEach(artist.topSongs) { song in
                            let subtitle = [song.collectionName, song.releaseYear]
                                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                            MusicResultTile(result: song, subtitle: subtitle, artworkSize: 38,
                                            isArtist: false, showsMenu: true, badges: qualityBadges(for: song.audioTraits),
                                            usesSongListStyle: true,
                                            openAlbum: song.collectionName == nil ? nil : { openArtistTrackAlbum(song) }) {
                                playArtistSong(song)
                            }
                            .padding(.vertical, 3)
                            if song.id != artist.topSongs.last?.id {
                                Divider().padding(.leading, 48)
                            }
                        }
                    }
                } else if collection == .videos {
                    Text("全部音乐视频").font(.largeTitle.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 16)], spacing: 18) {
                        ForEach(artist.musicVideos) { video in
                            CategoryAlbumTile(album: video, artistPage: true) { playSearchHit(.musicVideo(video)) }
                        }
                    }
                } else {
                    Text(artist.name).font(.callout).foregroundStyle(.secondary)
                    Text("全部\(collection.rawValue)").font(.title.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 16)], spacing: 18) {
                        ForEach(collection == .albums ? artist.albums : artist.singlesAndEPs) { album in
                            CategoryAlbumTile(album: album, artistPage: true) { openAlbumIfAvailable(album) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topTrailing) {
                if !artist.catalogLoadComplete && model.artistError == nil {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.bottom, transportBottomInset)
        }
        .id(collection)
    }

    private func artistDetailView(_ artist: ArtistProfile) -> some View {
        let collection = artistSelection?.artistID == artist.id ? artistSelection?.collection : nil

        return ZStack(alignment: .topLeading) {
            if let collection {
                artistCollectionView(collection, artist: artist)
                    .transition(.opacity)
            } else {
                artistOverview(artist)
                    .transition(.opacity)
            }
        }
        .safeAreaInset(edge: .top) {
            if let error = model.artistError {
                HStack {
                    Text(error)
                    Button("重试") { model.loadArtistCatalog(artistID: artist.id) }
                }.padding(8)
            }
        }
        .animation(artistPageAnimation, value: collection)
    }

    private func artistOverview(_ artist: ArtistProfile) -> some View {
        browseScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if artist.headerMedia != nil || !model.isLoadingArtist {
                    artistHeader(artist)
                        .transition(.opacity)
                } else {
                    Color.clear.frame(height: titlebarClearance + 68)
                }

                if model.isLoadingArtist {
                    ProgressView("正在载入艺人资料…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                artistReleaseAndSongs(artist)

                // 三个专辑类分区，各自一整行横向滑动；空的自动隐藏。
                // 分区顺序与 Apple Music 网页版一致；空的自动隐藏。
                artistAlbumSection("代表作", artist.featuredAlbums, featured: true)
                artistAlbumSection("专辑", artist.albums,
                                   onViewAll: artistShelfOverflows(columns: artist.albums.count,
                                                                  itemWidth: 140, spacing: 14, padding: 4)
                                       ? { artistSelection = (artist.id, .albums) } : nil)
                artistAlbumSection("EP 与单曲", artist.singlesAndEPs,
                                   onViewAll: artistShelfOverflows(columns: artist.singlesAndEPs.count,
                                                                  itemWidth: 140, spacing: 14, padding: 4)
                                       ? { artistSelection = (artist.id, .singles) } : nil)
                artistRelatedShelf("音乐视频", items: artist.musicVideos,
                                   onViewAll: { artistSelection = (artist.id, .videos) }) { video in
                    playSearchHit(.musicVideo(video))
                }
                artistPlaylistSection(artist.playlists)
                artistAlbumSection("现场专辑", artist.liveAlbums)
                artistAlbumSection("合集", artist.compilations)
                artistAlbumSection("参演作品", artist.appearsOn)
                artistRelatedShelf("More To See", items: artist.moreToSee) { item in
                    if let url = URL(string: item.url) { NSWorkspace.shared.open(url) }
                }
                artistRelatedShelf("类似艺人", items: artist.similarArtists) { item in
                    guard let id = item.artistID else { return }
                    model.openArtist(artistID: id, fallbackName: item.title, artworkURL: item.artworkURL)
                }

                if !model.isLoadingArtist && artist.topSongs.isEmpty && artist.releaseCount == 0
                    && model.artistError == nil {
                    ContentUnavailableView("暂无内容", systemImage: "person.crop.circle",
                                           description: Text("该艺人没有可浏览的作品"))
                }
            }
            .padding(.bottom, transportBottomInset)
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { artistShelfWidth = $0 }
        .modifier(MusicShelfUnderlay(insets: shelfInsets))
        .ignoresSafeArea(.container, edges: .top)
    }

    /// 播放列表分区：点击打开播放列表详情。
    @ViewBuilder
    private func artistPlaylistSection(_ playlists: [MusicSearchResult]) -> some View {
        if !playlists.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("播放列表").font(.title3.weight(.semibold))
                browseHorizontalScrollView(key: "artist-\(visiblePage.artist?.id ?? "unknown")-playlists") {
                    LazyHStack(spacing: 14) {
                        ForEach(playlists) { playlist in
                            CategoryAlbumTile(album: playlist) {
                                openPlaylist(playlist)
                            }
                            .frame(width: 140)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
                .modifier(MusicShelfUnderlay(insets: shelfInsets))
            }
        }
    }

    /// 打开播放列表：从 url 取 pl.xxx id 后拉取曲目。
    private func openPlaylist(_ playlist: MusicSearchResult) {
        guard let id = playlist.url.split(separator: "/").last.map(String.init),
              id.hasPrefix("pl.") else { return }
        model.openPlaylist(id: id,
                           fallbackName: playlist.title,
                           curator: playlist.artistName,
                           artworkURL: playlist.artworkURL)
    }
    @ViewBuilder
    private func artistRelatedShelf(_ title: String, items: [MusicSearchResult],
                                    onViewAll: (() -> Void)? = nil,
                                    open: @escaping (MusicSearchResult) -> Void) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                artistSectionHeading(title, onViewAll: onViewAll)
                browseHorizontalScrollView(key: "artist-\(visiblePage.artist?.id ?? "unknown")-related-\(title)") {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            CategoryAlbumTile(album: item, artistPage: true) { open(item) }
                                .frame(width: item.kind?.hasSuffix("Video") == true ? (120 * 16 / 9).rounded() : 124)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
                .modifier(MusicShelfUnderlay(insets: shelfInsets))
            }
        }
    }

    @ViewBuilder
    private func artistAlbumSection(_ title: String, _ albums: [MusicSearchResult], featured: Bool = false,
                                    onViewAll: (() -> Void)? = nil) -> some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                artistSectionHeading(title, onViewAll: onViewAll)
                browseHorizontalScrollView(key: "artist-\(visiblePage.artist?.id ?? "unknown")-albums-\(title)") {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums) { album in
                            CategoryAlbumTile(album: album, artistPage: true, featured: featured) {
                                openAlbumIfAvailable(album)
                            }
                            .frame(width: featured ? 174 : 140)
                        }
                    }
                    .padding(.horizontal, 2)
                    .padding(.vertical, 2)
                }
                .modifier(MusicShelfUnderlay(insets: shelfInsets))
            }
        }
    }

    @ViewBuilder
    private func artistHeader(_ artist: ArtistProfile) -> some View {
        let media = artist.headerMedia
        let portrait = media?.portrait ?? artist.artworkURL
        let hasBanner = !compactBrowser && (media?.banner != nil || media?.video != nil)
        let squareSize = max(1, browserSize.width)
        let bannerHeight = min(650, max(340, browserSize.width * 0.48 + 100))
        let headingScale = min(1.5, max(0.8, browserSize.width / 740))
        VStack(alignment: .center, spacing: 0) {
            if hasBanner {
                Spacer(minLength: 0)
                artistHeading(artist, scale: headingScale)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 32 * headingScale)
            } else if compactBrowser {
                VStack(spacing: 0) {
                    AsyncImage(url: squareArtistArtwork(artist)) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                                .frame(width: squareSize, height: squareSize)
                                .overlay {
                                    image.resizable().scaledToFill()
                                        .frame(width: squareSize, height: squareSize)
                                        .clipped()
                                        .blur(radius: 22)
                                        .mask {
                                            LinearGradient(stops: [
                                                .init(color: .clear, location: 0.69),
                                                .init(color: .black, location: 0.93)
                                            ], startPoint: .top, endPoint: .bottom)
                                        }
                                }
                        } else {
                            Rectangle().fill(.quaternary).overlay {
                                Image(systemName: "person.fill").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: squareSize, height: squareSize)
                    .clipped()
                    .mask {
                        LinearGradient(stops: [
                            .init(color: .black, location: 0.74),
                            .init(color: .clear, location: 1)
                        ], startPoint: .top, endPoint: .bottom)
                    }
                    .padding(.horizontal, -24)
                    .accessibilityHidden(true)

                    artistHeading(artist, scale: 1.3)
                        .padding(.top, -squareSize * 0.22)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 20)
            } else {
                VStack(spacing: 20) {
                    AsyncImage(url: portrait) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            Circle().fill(.quaternary).overlay {
                                Image(systemName: "person.fill").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: 180, height: 180)
                    .clipShape(Circle())
                    .accessibilityHidden(true)

                    artistHeading(artist)
                }
                .frame(maxWidth: .infinity)
                .padding(.bottom, 36)
            }
        }
        .padding(.top, compactBrowser ? 0 : titlebarClearance + 68)
        .frame(maxWidth: .infinity)
        .frame(minHeight: hasBanner ? bannerHeight : 0, alignment: .bottom)
        .background {
            Group {
                if hasBanner {
                    ArtistBanner(poster: media?.banner, fallbackPoster: portrait, video: media?.video,
                                 mirrorSides: true,
                                 leadingExtension: max(0, shelfInsets.leading - 24),
                                 trailingExtension: max(0, shelfInsets.trailing - 24)) { video, palette in
                        guard showsArtistPage, !compactBrowser, visiblePage.artist?.id == artist.id,
                              visiblePage.artist?.headerMedia?.video == video, detailPaletteNeedsVideo else { return }
                        withAnimation(detailAnimation) {
                            artistVideoTheme = (artist.id, video, palette)
                        }
                    }
                        .overlay {
                            LinearGradient(stops: [
                                .init(color: .black.opacity(0.22), location: 0),
                                .init(color: .clear, location: 0.38),
                                .init(color: .black.opacity(0.30), location: 0.76),
                                .init(color: .black.opacity(0.30), location: 1)
                            ], startPoint: .top, endPoint: .bottom)
                        }
                        .padding(.leading, -max(0, shelfInsets.leading - 24))
                        .padding(.trailing, -max(0, shelfInsets.trailing - 24))

                }
            }
            .mask {
                LinearGradient(stops: [
                    .init(color: .black, location: 0),
                    .init(color: .black, location: 0.46),
                    .init(color: .black.opacity(0.90), location: 0.58),
                    .init(color: .black.opacity(0.55), location: 0.72),
                    .init(color: .black.opacity(0.16), location: 0.87),
                    .init(color: .black.opacity(0.035), location: 0.96),
                    .init(color: .clear, location: 1)
                ], startPoint: .top, endPoint: .bottom)
                .padding(.leading, -max(0, shelfInsets.leading - 24))
                .padding(.trailing, -max(0, shelfInsets.trailing - 24))
            }
            .padding(.leading, -24)
            .padding(.trailing, -24)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func artistSaveMenu(_ artist: ArtistProfile, scale: CGFloat) -> some View {
        let media = artist.headerMedia
        let background = media?.banner ?? (media?.video == nil ? media?.portrait ?? artist.artworkURL : nil)
        if media?.logo != nil || background != nil || media?.video != nil || !artist.albums.isEmpty || !artist.musicVideos.isEmpty {
            Menu {
                if let logo = media?.logo {
                    Button("保存艺人标志", systemImage: "signature") {
                        saveArtistAsset(media?.downloadLogo ?? logo, name: artist.name + " - Logo", type: .png, fallback: media?.alternateLogo ?? logo)
                    }
                }
                if let background {
                    Button("保存背景图片", systemImage: "photo") {
                        saveArtistAsset(media?.downloadBackground ?? background, name: artist.name + " - 背景", type: .jpeg)
                    }
                }
                if let video = media?.video {
                    Button("保存动态背景", systemImage: "film") {
                        saveArtistAsset(video, name: artist.name + " - 动态背景", type: .mpeg4Movie)
                    }
                }
                if !artist.albums.isEmpty || !artist.singlesAndEPs.isEmpty {
                    Button("下载全部歌曲", systemImage: "music.note.list") {
                        model.enqueueArtistSongs(artist)
                    }
                    .disabled(!artist.catalogLoadComplete)
                }
                if !artist.musicVideos.isEmpty {
                    Button("下载全部音乐视频", systemImage: "play.rectangle") {
                        for video in artist.musicVideos {
                            model.enqueue(title: video.title, artist: artist.name, artworkURL: video.artworkURL,
                                          url: video.url, kind: .musicVideo)
                        }
                    }
                    .disabled(!artist.catalogLoadComplete)
                }
            } label: {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 15 * scale, weight: .semibold))
                    .foregroundStyle(controlTint)
                    .frame(width: 36 * scale, height: 36 * scale)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .frame(width: 36 * scale, height: 36 * scale)
            .background(controlTint.opacity(0.18), in: Circle())
            .disabled(savingArtistAsset)
            .accessibilityLabel("下载艺人素材")
            .help("下载艺人素材、歌曲和音乐视频")
        }
    }

    private func saveArtistAsset(_ source: URL, name: String, type: UTType, fallback: URL? = nil) {
        guard let destination = assetSaveDestination(name: name, type: type) else { return }

        savingArtistAsset = true
        Task {
            defer { savingArtistAsset = false }
            do {
                if type == .mpeg4Movie {
                    try await saveArtistVideo(source, to: destination)
                } else if type == .png {
                    guard let image = await ArtistLogoTitle.loadLogo(source, fallback: fallback),
                          let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                          let data = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:])
                    else { throw URLError(.cannotDecodeContentData) }
                    try data.write(to: destination, options: .atomic)
                } else {
                    let (data, response) = try await URLSession.shared.data(from: source)
                    guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                          NSImage(data: data) != nil else { throw URLError(.cannotDecodeContentData) }
                    try data.write(to: destination, options: .atomic)
                }
            } catch {
                assetSaveError = error.localizedDescription
            }
        }
    }

    private func assetSaveDestination(name: String, type: UTType) -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-")
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func saveCatalogAsset(_ asset: MusicCardAsset, _ name: String) {
        Task {
            do {
                switch asset {
                case .image(let image):
                    let type = UTType(filenameExtension: image.url.pathExtension) ?? .jpeg
                    guard let destination = assetSaveDestination(name: name, type: type) else { return }
                    let (data, response) = try await URLSession.shared.data(from: image.url)
                    guard (response as? HTTPURLResponse)?.statusCode == 200,
                          let source = CGImageSourceCreateWithData(data as CFData, nil),
                          let identifier = CGImageSourceGetType(source),
                          UTType(identifier as String)?.conforms(to: type) == true,
                          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                          image.width == nil || properties[kCGImagePropertyPixelWidth] as? Int == image.width,
                          image.height == nil || properties[kCGImagePropertyPixelHeight] as? Int == image.height else {
                        throw URLError(.cannotDecodeContentData)
                    }
                    try data.write(to: destination, options: .atomic)
                case .motion(let motion):
                    await saveCatalogMotion(motion, name: name)
                case .editorialMotion(let page):
                    guard let motion = try await CuratorScraper.fetchEditorialMotion(page) else {
                        assetSaveError = "此条目没有可下载的动态插图。"
                        return
                    }
                    await saveCatalogMotion(motion, name: name)
                case .playlist(let page):
                    guard let destination = assetSaveDestination(name: name, type: .commaSeparatedText) else { return }
                    let listing = try await CuratorScraper.fetchPlaylistListing(page)
                    guard listing.isComplete else {
                        assetSaveError = "Apple Music 只返回了部分曲目，暂时无法导出完整播放列表。"
                        return
                    }
                    var rows = ["序号,曲名,艺人,专辑,Apple Music 链接"]
                    for (index, track) in listing.tracks.enumerated() {
                        let columns = [track.title, track.artist, track.album, track.link].map { field in
                            let first = field.trimmingCharacters(in: .whitespacesAndNewlines).first
                            let prefix = first.map { "=+-@".contains($0) } == true ? "'" : ""
                            return "\"" + prefix + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                        }
                        rows.append(([String(index + 1)] + columns).joined(separator: ","))
                    }
                    let csv = "\u{FEFF}" + rows.joined(separator: "\r\n") + "\r\n"
                    try Data(csv.utf8).write(to: destination, options: .atomic)
                }
            } catch {
                assetSaveError = error.localizedDescription
            }
        }
    }

    private func saveCatalogMotion(_ motion: CatalogArtworkMotion, name: String) async {
        let variants = [("1x1", motion.square), ("3x4", motion.tall)].compactMap { suffix, url in
            url.map { (suffix: suffix, url: $0) }
        }
        let destinations: [URL]
        let multiple = variants.count > 1
        if multiple {
            let panel = NSOpenPanel()
            panel.title = "保存动态插图"
            panel.prompt = "保存到此文件夹"
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            let filename = name.replacingOccurrences(of: "/", with: "-")
            destinations = variants.map {
                folder.appendingPathComponent("\(filename) - \($0.suffix)").appendingPathExtension("mp4")
            }
        } else {
            guard let variant = variants.first,
                  let destination = assetSaveDestination(name: "\(name) - \(variant.suffix)", type: .mpeg4Movie) else { return }
            destinations = [destination]
        }

        var failures: [String] = []
        for (variant, destination) in zip(variants, destinations) {
            do {
                try await saveEditorialVideo(variant.url, to: destination, keepExisting: multiple)
            } catch {
                failures.append("\(variant.suffix) 动态插图未保存。\(error.localizedDescription)")
            }
        }
        if !failures.isEmpty {
            assetSaveError = failures.joined(separator: "\n")
        }
    }

    private func saveEditorialVideo(_ source: URL, to destination: URL, keepExisting: Bool) async throws {
        let variants = try await ArtworkVideoSource.silentEditorialVariants(for: source)
        var lastError = ArtworkVideoSource.SaveError.mediaPlaylist
        for variant in variants.prefix(3) {
            try Task.checkCancellation()
            let stream: URL
            do {
                stream = try await ArtworkVideoSource.validatedEditorialStream(variant)
            } catch {
                lastError = .mediaPlaylist
                continue
            }
            do {
                try await saveArtistVideo(stream, to: destination, resolved: true, keepExisting: keepExisting)
                return
            } catch ArtworkVideoSource.SaveError.remux {
                lastError = .remux
            }
        }
        throw lastError
    }

    private func saveArtistVideo(_ source: URL, to destination: URL, resolved: Bool = false, keepExisting: Bool = false) async throws {
        guard let ffmpeg = model.bundledFFmpeg else {
            throw CocoaError(.executableNotLoadable)
        }
        let fileManager = FileManager.default
        let stagingDirectory = keepExisting ? destination.deletingLastPathComponent() : fileManager.temporaryDirectory
        let temporaryFile = stagingDirectory.appendingPathComponent("." + UUID().uuidString).appendingPathExtension("mp4")
        defer { try? fileManager.removeItem(at: temporaryFile) }

        let input = resolved ? source : try await ArtworkVideoSource.best(for: source)

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = ffmpeg
            process.arguments = ["-nostdin", "-loglevel", "error", "-xerror", "-rw_timeout", "15000000",
                                 "-i", input.absoluteString, "-map", "0:v:0", "-c:v", "copy",
                                 "-movflags", "+faststart", temporaryFile.path]
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                if process.terminationReason != .exit {
                    continuation.resume(throwing: ArtworkVideoSource.SaveError.ffmpegUnavailable)
                } else if process.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: ArtworkVideoSource.SaveError.remux)
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: ArtworkVideoSource.SaveError.ffmpegUnavailable)
            }
        }

        if keepExisting {
            let stem = destination.deletingPathExtension().lastPathComponent
            var candidate = destination
            var copyNumber = 2
            while true {
                do {
                    try fileManager.moveItem(at: temporaryFile, to: candidate)
                    break
                } catch let error as CocoaError where error.code == .fileWriteFileExists {
                    candidate = stagingDirectory.appendingPathComponent("\(stem) (\(copyNumber))").appendingPathExtension("mp4")
                    copyNumber += 1
                }
            }
        } else {
            let data = try Data(contentsOf: temporaryFile, options: .mappedIfSafe)
            try data.write(to: destination, options: .atomic)
        }
    }

    private let artistReleaseArtworkSize: CGFloat = 154

    @ViewBuilder
    private func artistReleaseAndSongs(_ artist: ArtistProfile) -> some View {
        let rowSpacing: CGFloat = 5
        let rowHeight = (artistReleaseArtworkSize - 2 * rowSpacing) / 3

        if compactBrowser {
            VStack(alignment: .leading, spacing: 22) {
                artistLatestRelease(artist.latestRelease)
                if !artist.topSongs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        artistSectionHeading("热门歌曲") {
                            artistSelection = (artist.id, .songs)
                        }
                        ForEach(Array(artist.topSongs.prefix(5).enumerated()), id: \.element.id) { index, song in
                            if index > 0 { Divider().padding(.leading, 54) }
                            let subtitle = [song.collectionName, song.releaseYear]
                                .compactMap { $0 }.joined(separator: " · ")
                            MusicResultTile(result: song, subtitle: subtitle, artworkSize: 44,
                                            isArtist: false, showsMenu: true,
                                            badges: qualityBadges(for: song.audioTraits)) {
                                playArtistSong(song)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
            }
        } else if artist.latestRelease != nil || !artist.topSongs.isEmpty {
            browseHorizontalScrollView(key: "artist-\(artist.id)-release-and-songs") {
                HStack(alignment: .top, spacing: 24) {
                    artistLatestRelease(artist.latestRelease)
                    if !artist.topSongs.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            artistSectionHeading("热门歌曲") {
                                artistSelection = (artist.id, .songs)
                            }
                            .frame(height: 22, alignment: .leading)
                            .offset(x: max(0, shelfInsets.leading - (artistSongShelfMinX ?? shelfInsets.leading)))
                            songShelfGrid(artist.topSongs, showAlbum: true, rowHeight: rowHeight,
                                          rowSpacing: rowSpacing, play: playArtistSong)
                            .onGeometryChange(for: CGFloat.self) { geometry in
                                geometry.frame(in: .named("artistReleaseAndSongs")).minX
                            } action: { minX in
                                artistSongShelfMinX = minX
                            }
                        }
                    }
                }
            }
            .coordinateSpace(name: "artistReleaseAndSongs")
            .modifier(MusicShelfUnderlay(insets: shelfInsets))
            .id(artist.id)
        }
    }

    private func localizedArtistReleaseDate(_ caption: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        for format in ["yyyy-MM-dd", "d MMM yyyy", "d MMMM yyyy", "MMM d, yyyy", "MMMM d, yyyy"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: caption) {
                formatter.locale = Locale(identifier: "zh_CN")
                formatter.dateFormat = "yyyy年M月d日"
                return formatter.string(from: date)
            }
        }
        return caption
    }

    @ViewBuilder
    private func artistLatestRelease(_ release: MusicSearchResult?) -> some View {
        if let release {
            let artworkSize = compactBrowser ? 100 : artistReleaseArtworkSize
            VStack(alignment: .leading, spacing: 10) {
                if !compactBrowser {
                    artistSectionHeading(release.shelfHeading ?? "最新发行", onViewAll: nil)
                        .frame(height: 22, alignment: .leading)
                }
                Button { openAlbumIfAvailable(release) } label: {
                    HStack(spacing: 14) {
                        AsyncImage(url: release.artworkURL) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Rectangle().fill(.quaternary)
                        }
                        .frame(width: artworkSize, height: artworkSize)
                        .clipShape(RoundedRectangle(cornerRadius: compactBrowser ? 10 : 8))

                        VStack(alignment: .leading, spacing: 5) {
                            if let date = release.releaseCaption ?? release.releaseYear {
                                Text(localizedArtistReleaseDate(date))
                                    .font(compactBrowser ? .callout : .caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            Text(release.title).font(.callout.weight(.semibold)).lineLimit(2)
                            if let count = release.trackCountCaption {
                                Text(count.replacingOccurrences(of: #"^([0-9][0-9,]*)\s+(?:songs?|tracks?)$"#,
                                                                with: "$1 首歌曲",
                                                                options: [.regularExpression, .caseInsensitive]))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                            if !compactBrowser {
                                Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .frame(width: 26, height: 26)
                                .background(.quaternary, in: Circle())
                                    .padding(.top, 4)
                            }
                        }
                        .frame(width: compactBrowser ? nil : 118, alignment: .leading)
                        .frame(maxWidth: compactBrowser ? .infinity : nil, alignment: .leading)

                        if compactBrowser {
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .frame(width: 32, height: 32)
                                .background(.quaternary, in: Circle())
                        }
                    }
                    .padding(compactBrowser ? 12 : 0)
                    .background {
                        if compactBrowser {
                            RoundedRectangle(cornerRadius: 20)
                                .fill(.quaternary)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 20)
                                        .strokeBorder(.primary.opacity(0.12), lineWidth: 1)
                                }
                        }
                    }
                }
                .buttonStyle(.plain)
                .contextMenu {
                    MusicCardActions(label: "打开专辑", icon: "arrow.right",
                                     action: { openAlbumIfAvailable(release) }, result: release)
                }
                .help("\(release.shelfHeading ?? "最新发行") · 打开\(release.title)")
            }
        }
    }

    private func artistInfoPanel(_ artist: ArtistProfile, height: CGFloat) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let portrait = artist.headerMedia?.portrait ?? artist.artworkURL {
                    GeometryReader { geometry in
                        AsyncImage(url: portrait) { image in
                            image.resizable().scaledToFill()
                        } placeholder: {
                            Color.clear
                        }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                        .overlay(alignment: .bottom) {
                            LinearGradient(colors: [.clear, .black.opacity(0.8)],
                                           startPoint: .center, endPoint: .bottom)
                        }
                    }
                    .frame(height: min(320, height * 0.42))
                    .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text(artist.name).font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    HStack(alignment: .top, spacing: 24) {
                        artistInfoField("来自", value: artist.origin)
                        artistInfoField("出生日期", value: artist.birthDate)
                        artistInfoField("流派", value: artist.genre)
                    }
                    MusicEditorialNotesView(title: "艺人简介") {
                        await model.editorialNotes(id: artist.id, resource: .artist)
                    }
                    .id(artist.id)
                }
                .padding([.horizontal, .bottom], 24)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay(alignment: .topLeading) {
            Button { artistInfo = nil } label: {
                Image(systemName: "xmark")
                    .frame(width: 32, height: 32)
                    .modifier(WorkspaceGlass(shape: Circle()))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("关闭")
            .padding(12)
        }
        .onExitCommand { artistInfo = nil }
    }

    @ViewBuilder
    private func artistInfoField(_ label: String, value: String?) -> some View {
        if let value, !value.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.callout.weight(.semibold))
            }
        }
    }

    private func artistHeading(_ artist: ArtistProfile, scale: CGFloat = 1) -> some View {
        VStack(alignment: .center, spacing: (artist.headerMedia?.logo == nil ? 6 : 14) * scale) {
            ArtistLogoTitle(name: artist.name, url: artist.headerMedia?.logo,
                            alternateURL: artist.headerMedia?.alternateLogo, scale: scale)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 16 * scale) {
                Button { artistInfo = artist } label: {
                    Image(systemName: "info")
                        .font(.system(size: 15 * scale, weight: .semibold))
                        .foregroundStyle(controlTint)
                        .frame(width: 36 * scale, height: 36 * scale)
                        .background((compactBrowser ? Color.primary.opacity(0.10) : controlTint.opacity(0.18)), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("艺人信息")

                Button {
                    if let song = artist.topSongs.first { playArtistSong(song) }
                } label: {
                    Image(systemName: "play.fill")
                        .font(.system(size: 22 * scale, weight: .semibold))
                        .frame(width: (compactBrowser ? 54 : 48) * scale, height: (compactBrowser ? 54 : 48) * scale)
                        .foregroundStyle(.black)
                        .background(controlTint, in: Circle())
                }
                .buttonStyle(.plain)
                .disabled(artist.topSongs.isEmpty)
                .accessibilityLabel("播放热门歌曲")

                ZStack {
                    Color.clear.frame(width: 36 * scale, height: 36 * scale)
                    artistSaveMenu(artist, scale: scale)
                }
                .frame(width: 36 * scale, height: 36 * scale)
            }
        }
    }

    private func playArtistSong(_ song: MusicSearchResult) {
        bridge.play(id: song.id,
                    url: song.url,
                    title: song.title,
                    artist: song.artistName,
                    album: song.collectionName,
                    artworkURL: song.artworkURL,
                    trackID: song.trackId.map(String.init),
                    collectionID: song.albumID,
                    audioTraits: song.audioTraits)
    }

    /// 单曲直接播；专辑进入详情挑选。
    private func playSearchHit(_ hit: MusicSearchHit) {
        switch hit {
        case let .album(result):
            openAlbumIfAvailable(result)
        case let .musicVideo(result):
            openMusicVideo(id: result.trackId.map(String.init), title: result.title, url: result.url, artist: result.artistName, artwork: result.artworkURL)
        case let .song(result):
            bridge.play(id: result.id,
                        url: result.url,
                        title: result.title,
                        artist: result.artistName,
                        album: result.collectionName,
                        artworkURL: result.artworkURL,
                        trackID: result.trackId.map(String.init),
                        collectionID: result.collectionId.map(String.init),
                        audioTraits: result.audioTraits)
        case let .artist(result):
            // 艺人进入独立艺人页，而不是把名字再丢回搜索框。
            guard let artistID = result.resolvedArtistID else { return }
            model.openArtist(artistID: artistID,
                             fallbackName: result.title,
                             artworkURL: result.artworkURL)
        case let .playlist(result):
            // 打开播放列表页，而不是用列表名再搜一次。
            openPlaylistIfAvailable(result)
        }
    }

    /// 点击卡片：专辑进详情、艺人进艺人页，其余走播放。
    private func openSearchHit(_ hit: MusicSearchHit) {
        switch hit {
        case let .album(result):
            openAlbumIfAvailable(result)
        case let .playlist(result):
            openPlaylistIfAvailable(result)
        default:
            playSearchHit(hit)
        }
    }

    /// 从搜索结果或推荐卡片打开播放列表页。
    private func openPlaylistIfAvailable(_ result: MusicSearchResult) {
        // 播放列表 id 形如 pl.xxxx，在 url 末段。
        guard let id = result.url.split(separator: "/").last.map(String.init),
              id.hasPrefix("pl.") else { return }
        model.openPlaylist(id: id,
                           fallbackName: result.title,
                           curator: result.artistName,
                           artworkURL: result.artworkURL)
    }

    private func openAlbumIfAvailable(_ result: MusicSearchResult) {
        guard let collectionID = result.collectionId else { return }
        model.openAlbum(collectionID: String(collectionID),
                        fallbackName: result.collectionName ?? result.title,
                        fallbackArtist: result.artistName,
                        artworkURL: result.artworkURL)
    }

    // MARK: - 专辑详情

    @ViewBuilder
    private func collectionButtons<Play: View, Download: View, Quality: View>(
        @ViewBuilder play: () -> Play, @ViewBuilder download: () -> Download,
        @ViewBuilder quality: () -> Quality
    ) -> some View {
        if compactBrowser {
            HStack(spacing: 12) {
                download().frame(maxWidth: .infinity, alignment: .trailing)
                play()
                quality().frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
        } else {
            HStack(spacing: 12) { play(); download(); quality() }
                .buttonStyle(.plain)
        }
    }

    private func collectionActionLabel(_ title: String, icon: String? = nil, prominent: Bool = false) -> some View {
        HStack(spacing: 5) {
            if let icon { Image(systemName: icon) }
            Text(LocalizedStringKey(title))
        }
        .lineLimit(1)
        .frame(width: compactBrowser ? 68 : 70, height: compactBrowser ? 28 : 24)
        .contentShape(Capsule())
        .modifier(CollectionActionSurface(tint: prominent ? controlTint : nil))
    }

    private func albumActionButtons(_ album: MusicAlbumDetail) -> some View {
        collectionButtons {
            Button {
                if let first = album.tracks.first(where: \.isPlayable) { playAlbumTrack(first, album: album) }
            } label: {
                collectionActionLabel("播放", icon: "play.fill", prominent: true)
            }
            .disabled(!album.tracks.contains(where: \.isPlayable))
        } download: {
            Menu {
                if supportsAtmos(album) {
                    Button("下载杜比全景声") { model.enqueueAlbum(album: album, kind: .atmos) }
                }
                if supportsLossless(album) {
                    Button("下载\(losslessTitle(album))") { model.enqueueAlbum(album: album, kind: .alac) }
                }
                Button("下载高品质") {
                    model.enqueue(title: album.name, artist: album.artist,
                                  artworkURL: album.artworkURL, url: albumURL(album),
                                  kind: .aac, includeLyrics: true)
                }
                if !album.tracks.isEmpty {
                    Button("其他音质…") { model.openAlbumVariants(album: album) }
                }
                if let motion = CatalogArtworkMotion(square: album.animatedVideoURL, tall: album.animatedTallURL) {
                    Button("下载动态插图…") {
                        saveCatalogAsset(.motion(motion), album.name + " - 动态插图")
                    }
                }
            } label: {
                collectionActionLabel("下载")
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
        } quality: {
            Button {
                model.toggleDetectBestQuality()
            } label: {
                collectionActionLabel(model.detectBestQuality ? "全部" : "检测")
            }
            .help(model.detectBestQuality ? "显示全部音质" : "检测最高品质")
            .accessibilityLabel(model.detectBestQuality ? "显示全部音质" : "检测最高品质")
            .disabled(album.tracks.isEmpty)
        }
    }

    private func playAlbumTrack(_ track: MusicAlbumDetail.Track, album: MusicAlbumDetail) {
        guard track.isPlayable else { return }
        if track.isVideo {
            openMusicVideo(id: track.id, title: track.title, url: track.url, artist: track.artist, artwork: album.artworkURL)
            return
        }
        bridge.play(id: track.id, url: track.url, title: track.title, artist: track.artist,
                    album: album.name, artworkURL: album.artworkURL, trackID: track.id,
                    collectionID: album.id, audioTraits: track.audioTraits,
                    animatedArtworkURL: album.animatedVideoURL ?? album.animatedTallURL,
                    queue: MusicPlaybackBridge.albumQueue(album))
    }

    @State private var showRelatedAlbumGrid = false

    @ViewBuilder
    private func albumRecommendationShelf(_ title: String, items: [MusicSearchResult],
                                          showYear: Bool = false, onViewAll: (() -> Void)? = nil) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                artistSectionHeading(title, onViewAll: onViewAll)
                    .padding(.horizontal, 24 + albumContentLeading)
                browseHorizontalScrollView(key: "\(visiblePage.identity)-recommendations-\(title)", showsIndicators: true) {
                    LazyHStack(alignment: .top, spacing: 16) {
                        ForEach(items) { item in
                            albumRecommendationCard(item, showYear: showYear)
                                .frame(width: 164)
                        }
                    }
                    .padding(.horizontal, 24 + albumContentLeading)
                    .padding(.bottom, 4)
                }
                .contentMargins(.leading, shelfInsets.leading, for: .scrollIndicators)
                .contentMargins(.trailing, shelfInsets.trailing, for: .scrollIndicators)
                .modifier(MusicShelfUnderlay(insets: shelfInsets))
            }
            .padding(.top, 24)
        }
    }

    private func albumRecommendationCard(_ item: MusicSearchResult, showYear: Bool = false) -> some View {
        CategoryAlbumTile(album: item, artistPage: showYear) {
            if item.kind == "playlist" { openPlaylistIfAvailable(item) }
            else { openAlbumIfAvailable(item) }
        }
    }

    private func collectionInfo(_ album: MusicAlbumDetail, playlist: PlaylistDetail?, width: CGFloat, wide: Bool) -> some View {
        let anchored = !wide && compactBrowser
        // The header is bottom-aligned. Only the title grows upward when it wraps.
        return VStack(alignment: wide ? .leading : .center, spacing: anchored ? 4 : (wide ? 6 : 5)) {
            Text(album.name + (album.isExplicit ? " 🅴" : ""))
                .font(.title.bold())
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
                .frame(maxWidth: wide || anchored ? .infinity : width * 0.78, alignment: wide ? .leading : .center)
                .help(album.name)
            ArtistCreditLinks(credits: album.artistCredits, fallbackName: album.artist, prominent: true) { artist in
                model.openArtist(artistID: artist.id, fallbackName: artist.name, artworkURL: nil)
            }
            .font(anchored ? .system(size: 20, weight: .regular) : (wide ? .system(size: 20) : .title3.weight(.medium)))
            .padding(.bottom, anchored ? 2 : 0)
            if let playlist {
                let count = playlist.tracks.count
                Text(playlist.hasMoreTracks ? LocalizedStringKey("已加载 \(count) 首歌曲") : LocalizedStringKey("\(count) 首歌曲"))
                    .font(anchored ? .system(size: 14, weight: .semibold) : .callout)
                    .foregroundStyle(.secondary)
            } else {
                albumMetaRow(album)
            }
        }
        .multilineTextAlignment(wide ? .leading : .center)
        .foregroundStyle(.primary)
    }

    @ViewBuilder private func collectionActions(_ album: MusicAlbumDetail, playlist: PlaylistDetail?) -> some View {
        if let playlist { playlistActionButtons(playlist) }
        else { albumActionButtons(album) }
        MusicEditorialNotesView(title: album.name, showFullNotes: { editorialModal = $0 }) {
            await model.editorialNotes(id: album.id, resource: playlist == nil ? .album : .playlist, fallback: playlist?.description)
        }
        .id(album.id)
    }

    @ViewBuilder
    private func collectionHeader(_ album: MusicAlbumDetail, viewport: CGSize, playlist: PlaylistDetail? = nil) -> some View {
        if !compactBrowser {
            let cover = min(220, viewport.width * 0.33)
            HStack(alignment: .center, spacing: 32) {
                AlbumArtworkView(album: album)
                    .id(album.id)
                    .frame(width: cover, height: cover)
                    .shadow(color: .black.opacity(0.24), radius: 12, y: 6)
                VStack(alignment: .leading, spacing: 10) {
                    collectionInfo(album, playlist: playlist, width: viewport.width, wide: true)
                    collectionActions(album, playlist: playlist)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.bottom, 24)
        } else {
            stackedCollectionHeader(album, viewport: viewport, playlist: playlist)
        }
    }

    private func stackedCollectionHeader(_ album: MusicAlbumDetail, viewport: CGSize, playlist: PlaylistDetail?) -> some View {
        let width = browserSize.width
        let height = width * 4 / 3
        let fadeTrim = min(20, width * 0.04) + min(40, width * 0.09)
        let side = min(300, width * 0.645, max(200, viewport.height * 0.44))
        let layout = immersiveAlbum ? AnyLayout(ZStackLayout(alignment: .bottom)) : AnyLayout(VStackLayout(spacing: 20))
        return VStack(spacing: 16) {
            layout {
                if immersiveAlbum {
                    AlbumArtworkView(album: album, tall: true,
                                     reflectionWidth: max(0, shelfInsets.leading - 24),
                                     trailingReflectionWidth: max(0, shelfInsets.trailing - 24))
                        .id(album.id)
                        .frame(height: height)
                        // Keep the original 3:4 composition and trim the lower fade beneath the title.
                        .frame(height: height - fadeTrim, alignment: .top)
                        .overlay {
                            LinearGradient(stops: [
                                .init(color: albumSurface.opacity(0), location: 0.42),
                                .init(color: albumSurface.opacity(0.02), location: 0.54),
                                .init(color: albumSurface.opacity(0.08), location: 0.65),
                                .init(color: albumSurface.opacity(0.22), location: 0.76),
                                .init(color: albumSurface.opacity(0.44), location: 0.86),
                                .init(color: albumSurface.opacity(0.72), location: 0.94),
                                .init(color: albumSurface, location: 1)
                            ], startPoint: .top, endPoint: .bottom)
                            .allowsHitTesting(false)
                        }
                        .mask {
                            Rectangle()
                                .padding(.leading, -shelfInsets.leading)
                                .padding(.trailing, -shelfInsets.trailing)
                        }
                } else {
                    AlbumArtworkView(album: album)
                        .id(album.id)
                        .frame(width: side, height: side)
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.white.opacity(0.24)))
                        .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
                        .padding(.top, 10)
                }
                collectionInfo(album, playlist: playlist, width: width, wide: false)
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
                .padding(.horizontal, 24)
                .padding(.bottom, immersiveAlbum ? 0 : 2)
                .frame(maxWidth: .infinity)
            }
            .background(albumSurface)
            .padding(.horizontal, -24)

            collectionActions(album, playlist: playlist)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, playlist == nil && !album.tracks.isEmpty ? 8 : 16)
    }

    private func albumDetailView(_ album: MusicAlbumDetail, viewport: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.isLoadingAlbum || model.albumError != nil {
                browseScrollView {
                    collectionHeader(album, viewport: viewport)
                    if model.isLoadingAlbum { ProgressView("正在载入曲目…") }
                }
            } else {
                browseScrollView {
                    LazyVStack(spacing: 0) {
                        collectionHeader(album, viewport: viewport)
                        if !album.tracks.isEmpty { Divider() }
                        ForEach(discGroups(album), id: \.disc) { group in
                            // 多光盘专辑才显示「光盘 N」标题，单碟不显示。
                            if group.discs > 1 {
                                Text("光盘 \(group.disc)")
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 6)
                                    .padding(.top, group.disc == 1 ? 2 : 14)
                                    .padding(.bottom, 4)
                            }
                            ForEach(Array(group.tracks.enumerated()), id: \.element.id) { index, track in
                                if index > 0 { Divider().padding(.leading, compactBrowser ? 42 : 40) }
                                albumTrackRow(track, album: album)
                            }
                        }
                        // 分隔线紧贴最后一首歌的行框，不留空隙。
                        Divider()
                            .padding(.leading, albumContentLeading)
                        albumFooter(album)

                        // 其他版本（如 Clean/Explicit、不同演绎版本）。
                        if !album.otherVersions.isEmpty {
                            otherVersionsSection(album)
                                .padding(.horizontal, -24)
                                .padding(.top, 8)
                        }
                        Group {
                            let artist = album.artistCredits.first
                            albumRecommendationShelf(artist.map { "更多 \($0.name) 的作品" } ?? "艺人更多作品",
                                                     items: album.moreByArtist, showYear: true,
                                                     onViewAll: artist.map { credit in
                                { model.openArtist(artistID: credit.id, fallbackName: credit.name, artworkURL: nil) }
                            })
                            albumRecommendationShelf("收录于播放列表", items: album.featuredOn)
                            albumRecommendationShelf("你可能也喜欢", items: album.relatedAlbums) {
                                showRelatedAlbumGrid = true
                            }
                        }
                        .padding(.horizontal, -24)

                    }
                    .padding(.horizontal, 24)
                    .padding(.top, immersiveAlbum ? 0 : 4)
                    .padding(.bottom, 2)
                    .padding(.bottom, transportBottomInset)
                }
                .contentMargins(.leading, shelfInsets.leading, for: .scrollContent)
                .contentMargins(.trailing, shelfInsets.trailing, for: .scrollContent)
                .mask(alignment: .top) {
                    VStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                            .frame(height: immersiveAlbum ? 0 : 4)
                        Color.black
                    }
                }
                .padding(.leading, -shelfInsets.leading)
                .padding(.trailing, -shelfInsets.trailing)
                .padding(.horizontal, -24)
            }
        }
        .sheet(isPresented: $showRelatedAlbumGrid) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("你可能也喜欢").font(.title2.bold())
                    Spacer()
                    Button("关闭") { showRelatedAlbumGrid = false }
                        .keyboardShortcut(.cancelAction)
                }
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), spacing: 16)], spacing: 18) {
                        ForEach(album.relatedAlbums) { item in
                            CategoryAlbumTile(album: item) {
                                showRelatedAlbumGrid = false
                                openAlbumIfAvailable(item)
                            }
                        }
                    }
                }
            }
            .padding(24)
            .frame(minWidth: 530, minHeight: 370)
        }
        .sheet(isPresented: $model.downloadVariantsPresented) {
            downloadVariantsSheet(album: album)
        }
    }

    /// 档位面板标题：聚合模式固定文案，单曲模式用歌名。
    private func sheetTitle(album: MusicAlbumDetail) -> String {
        if model.isAlbumVariantsMode { return "下载其他品质" }
        if let track = model.variantTrack, !track.title.isEmpty { return track.title }
        return album.name
    }

    /// 「下载其他品质」面板：列出全部档位，点击即下载。
    private func downloadVariantsSheet(album: MusicAlbumDetail) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                // 单曲模式标题用歌名，方便确认在下载哪一首。
                Text(sheetTitle(album: album)).font(.title3.weight(.semibold))
                Spacer()
                Button("关闭") { model.downloadVariantsPresented = false }
                    .keyboardShortcut(.cancelAction)
            }

            if model.isLoadingAudioProfile {
                ProgressView("正在解析…").controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                let categories = model.isAlbumVariantsMode ? model.albumCategories
                    : (model.audioProfile.map { TrackAudioProfile.categories(from: [$0]) } ?? [])
                if categories.isEmpty {
                    Text("未获取到音频档位信息").font(.callout).foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 14) {
                            // 音频下载归在「下载」分组下。
                            Text("下载").font(.headline)
                            // 音乐品质：按类别分行，行内横向排列各码率按钮。
                            ForEach(categories) { category in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 8) {
                                        Text(category.title)
                                            .font(.callout.weight(.medium))
                                            .foregroundStyle(.secondary)
                                        ForEach(category.variants) { variant in
                                            Button {
                                                if model.isAlbumVariantsMode {
                                                    model.enqueueAlbumVariant(album: album, variant: variant)
                                                } else {
                                                    let track = model.variantTrack
                                                    model.enqueue(title: track?.title ?? album.name,
                                                                  artist: track?.artist ?? album.artist,
                                                                  artworkURL: album.artworkURL,
                                                                  url: track?.url ?? albumURL(album),
                                                                  kind: kind(for: variant),
                                                                  includeLyrics: false,
                                                                  variant: variant)
                                                }
                                                model.downloadVariantsPresented = false
                                            } label: {
                                                Text(variant.shortTitle)
                                                    .font(.caption.monospacedDigit())
                                                    .lineLimit(1)
                                                    .fixedSize()
                                                    .padding(.horizontal, 10)
                                                    .padding(.vertical, 4)
                                                    .background(.quaternary.opacity(0.5),
                                                                in: RoundedRectangle(cornerRadius: 4))
                                            }
                                            .buttonStyle(.plain)
                                            .fixedSize()
                                            .help(variant.displayTitle)
                                        }
                                    }
                                }
                            }

                            // 歌曲级才显示歌词三种 + 元数据。
                            if !model.isAlbumVariantsMode {
                                Divider()
                                // 歌词单独成组：标题与三个格式按钮同一行。
                                HStack(spacing: 8) {
                                    Text("歌词").font(.headline)
                                    ForEach([MusicDownloadJob.Kind.lyricsPlain,
                                             .lyricsLine,
                                             .lyricsWord], id: \.self) { lyricKind in
                                        Button {
                                            let track = model.variantTrack
                                            model.enqueue(title: track?.title ?? album.name,
                                                          artist: track?.artist ?? album.artist,
                                                          artworkURL: album.artworkURL,
                                                          url: track?.url ?? albumURL(album),
                                                          kind: lyricKind,
                                                          lyricsTrackID: track?.id ?? album.tracks.first?.id)
                                            model.downloadVariantsPresented = false
                                        } label: {
                                            Text(lyricKind.rawValue)
                                                .font(.caption)
                                                .lineLimit(1)
                                                .fixedSize()
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 4)
                                                .background(.quaternary.opacity(0.5),
                                                            in: RoundedRectangle(cornerRadius: 4))
                                        }
                                        .buttonStyle(.plain)
                                        .fixedSize()
                                    }
                                }

                                // 元数据：完整 catalog 字段。
                                if let profile = model.audioProfile {
                                    Divider()
                                    Text("元数据").font(.headline)
                                    ForEach(Array(profile.allMetadataLines.enumerated()), id: \.offset) { index, item in
                                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                                            Text(item.label)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .frame(width: 100, alignment: .leading)
                                            Text(item.value)
                                                .font(.caption)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .padding(.vertical, 1)
                                    }
                                }

                                // 制作人员。
                                if !model.credits.isEmpty {
                                    Divider()
                                    Text("制作人员").font(.headline)
                                    ForEach(model.credits) { section in
                                        Text(section.title)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.top, 4)
                                        ForEach(section.items) { person in
                                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                                Text(person.name)
                                                    .font(.caption)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                Text(person.roles.joined(separator: "、"))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 180, alignment: .trailing)
                                            }
                                            .padding(.vertical, 1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .frame(maxHeight: 420)
                }
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    /// 按光盘号分组，保持原有曲序。
    private func discGroups(_ album: MusicAlbumDetail) -> [DiscGroup] {
        let totalDiscs = Set(album.tracks.map(\.disc)).count
        let grouped = Dictionary(grouping: album.tracks, by: \.disc)
        return grouped.keys.sorted().map { disc in
            DiscGroup(disc: disc, discs: totalDiscs, tracks: grouped[disc] ?? [])
        }
    }

    struct DiscGroup: Identifiable {
        let disc: Int
        let discs: Int
        let tracks: [MusicAlbumDetail.Track]
        var id: Int { disc }
    }

    /// 歌曲列表底部的专辑信息：发行日期、曲目数与总时长、版权。
    /// 专辑页内容的统一前导偏移：封面与底部信息共用，保证左缘严格对齐。
    private var albumContentLeading: CGFloat { 6 }

    /// 其他版本列表：横向一行排列，点击切换专辑。
    /// 平铺的版本区域；封面、两行标题与曲目数对齐展示。
    private func otherVersionsSection(_ album: MusicAlbumDetail) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("其他版本")
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 24 + albumContentLeading)

            browseHorizontalScrollView(key: "\(visiblePage.identity)-other-versions") {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(album.otherVersions) { version in
                        let open: () -> Void = {
                            withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
                                model.openAlbum(collectionID: version.id,
                                                fallbackName: version.name,
                                                fallbackArtist: version.artistName,
                                                artworkURL: version.artworkURL)
                            }
                        }
                        Button(action: open) {
                            VStack(alignment: .leading, spacing: 6) {
                                OtherVersionArtwork(url: version.artworkURL)

                                // 长标题最多两行，保持完整的版本名称。
                                (Text(version.name)
                                    + Text(version.isExplicit ? " 🅴" : ""))
                                    .font(.callout)
                                    .lineLimit(2)
                                    .truncationMode(.tail)
                                    .frame(width: 150, alignment: .leading)

                                // 第二行：曲目数。
                                Text(version.trackCount > 0 ? LocalizedStringKey("\(version.trackCount) 首歌曲") : " ")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 150, alignment: .leading)
                            }
                            .frame(width: 150)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            MusicCardActions(label: "打开专辑", icon: "arrow.right",
                                             action: open, url: version.url,
                                             download: version.url.isEmpty ? nil : {
                                model.enqueue(title: version.name, artist: version.artistName,
                                              artworkURL: version.artworkURL, url: version.url,
                                              kind: .aac, includeLyrics: true)
                            }, assetTitle: version.name, artwork: version.artworkURL.flatMap(CatalogArtworkImage.init(url:)))
                        }
                    }
                }
                // 首项缩进与标题对齐；横向滚动时内容可延伸到栏边缘。
                .padding(.horizontal, 24 + albumContentLeading)
            }
            // 滚动视口延伸到分栏边缘，首项仍与标题对齐。
            .defaultScrollAnchor(.leading)
            .id(album.id)
            .frame(maxWidth: .infinity)
            .modifier(MusicShelfUnderlay(insets: shelfInsets))
        }
        .padding(.vertical, 10)
        .background {
            Rectangle()
                .fill(.quaternary.opacity(0.2))

        }
    }

    /// 其他版本封面：高清手动加载，避免 AsyncImage 用低清图导致模糊。
    private struct OtherVersionArtwork: View {
        let url: URL?
        @State private var image: NSImage?

        var body: some View {
            Group {
                if let image {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    ZStack {
                        Rectangle().fill(.quaternary)
                        Image(systemName: "music.note").foregroundStyle(.secondary)
                    }
                }
            }
            .frame(width: 150, height: 150)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: url) {
                guard let url else { return }
                if let cached = AlbumArtworkCache.image(for: url) { image = cached; return }
                guard let (data, _) = try? await URLSession.shared.data(from: url),
                      let loaded = NSImage(data: data) else { return }
                AlbumArtworkCache.store(loaded, for: url)
                image = loaded
            }
        }
    }

    private func albumFooter(_ album: MusicAlbumDetail) -> some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                if let date = albumDateText(album) {
                    Text(date)
                }
                Text(albumSummaryText(album))
                if let copyright = album.copyright, !copyright.isEmpty {
                    Text(copyright)
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .textSelection(.enabled)
            Spacer(minLength: 0)
        }
        // 与专辑封面左缘共用同一个前导常量，两者必然对齐。
        .padding(.leading, albumContentLeading)
        .padding(.trailing, 6)
        // 上下留白对称，让版权块垂直居中于最后一首歌分隔线与「其他版本」区域之间。
        .padding(.vertical, 24)
    }

    /// 类别 · 年 · 音质 logo 的整行，logo 与文字同高、同基线，中间用 · 分隔。
    private func albumMetaRow(_ album: MusicAlbumDetail) -> some View {
        let ordered = qualityBadges(for: album.audioTraits)
        let words = [album.genre, album.releaseYear].compactMap { $0 }.filter { !$0.isEmpty }

        let fontSize: CGFloat = compactBrowser ? 14 : MusicEditorialNotesView.metadataFontSize
        // Center the artwork on the Latin cap height, allowing for the SVG's optical margins.
        let capHeight = NSFont.systemFont(ofSize: fontSize, weight: .semibold).capHeight
        let logoHeight = (fontSize * 0.86).rounded()
        return HStack(alignment: .firstTextBaseline, spacing: 3) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                if index > 0 { Text("·").foregroundStyle(.tertiary) }
                Text(word).foregroundStyle(.secondary)
            }
            ForEach(ordered, id: \.self) { badge in
                if !words.isEmpty || badge != ordered.first { Text("·").foregroundStyle(.tertiary) }
                qualityBadgeView(badge, height: logoHeight)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + capHeight / 2 }
            }
        }
        .font(.system(size: fontSize, weight: .semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.85)
    }

    /// 「2024年5月17日」；只有年份就只显示年份。
    private func albumDateText(_ album: MusicAlbumDetail) -> String? {
        guard let raw = album.releaseDate, !raw.isEmpty else { return nil }
        let parts = raw.prefix(10).split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else {
            return album.releaseYear.map { "\($0)年" }
        }
        return "\(parts[0])年\(month)月\(day)日"
    }

    private func supportsAtmos(_ album: MusicAlbumDetail) -> Bool {
        // 专辑级优先，其次任一曲目支持即可（部分曲目支持杜比的场景）。
        let albumHas = album.audioTraits.contains { trait in
            let t = trait.lowercased()
            return t.contains("atmos") || t.contains("spatial")
        }
        if albumHas { return true }
        return album.tracks.contains { track in
            track.audioTraits.contains { trait in
                let t = trait.lowercased()
                return t.contains("atmos") || t.contains("spatial")
            }
        }
    }

    /// 只有真正带无损（或 hi-res）才给无损下载按钮。
    private func supportsLossless(_ album: MusicAlbumDetail) -> Bool {
        let albumHas = album.audioTraits.contains { trait in
            let t = trait.lowercased()
            return t.contains("lossless") || t.contains("hi-res") || t.contains("hires")
        }
        if albumHas { return true }
        return album.tracks.contains { track in
            track.audioTraits.contains { trait in
                let t = trait.lowercased()
                return t.contains("lossless") || t.contains("hi-res") || t.contains("hires")
            }
        }
    }

    /// 专辑带 hi-res 时显示「高解析度无损」，否则显示「无损」。
    private func losslessTitle(_ album: MusicAlbumDetail) -> String {
        let lowered = album.audioTraits.map { $0.lowercased() }
        let hasHiRes = lowered.contains { trait in
            trait.contains("hi-res") || trait.contains("hires") || trait.contains("hi_res")
        }
        return hasHiRes ? "高解析度无损" : "无损"
    }

    /// 「11 首歌曲，42 分钟」
    private func albumSummaryText(_ album: MusicAlbumDetail) -> String {
        let count = album.tracks.count
        let totalSeconds = album.tracks.reduce(0) { $0 + $1.durationMilliseconds / 1000 }
        guard totalSeconds > 0 else { return "\(count) 首歌曲" }
        let minutes = max(1, Int((Double(totalSeconds) / 60).rounded()))
        return "\(count) 首歌曲，\(minutes) 分钟"
    }

    /// 「类别 · 年」；音质由 logo 负责，不再重复文字。
    /// 类别 · 年（曲目数量与时长统一放到列表底部）。
    private func albumMetaLine(_ album: MusicAlbumDetail) -> String {
        [album.genre, album.releaseYear]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    private func albumURL(_ album: MusicAlbumDetail) -> String {
        album.tracks.first?.url ?? "https://music.apple.com/album/\(album.id)"
    }

    private func albumTrackRow(_ track: MusicAlbumDetail.Track, album: MusicAlbumDetail) -> some View {
        AlbumTrackRow(
            compact: compactBrowser,
            track: track,
            albumArtist: album.artist,
            showsBestQuality: model.detectBestQuality,
            realQuality: model.bestQualityLabels[track.id],
            badges: qualityBadges(for: track.audioTraits),
            isPlaying: bridge.playingTrackID == track.id,
            play: { playAlbumTrack(track, album: album) },
            openArtist: { artist in
                model.openArtist(artistID: artist.id, fallbackName: artist.name, artworkURL: nil)
            },
            openVariants: {
                model.openDownloadVariants(track: track, album: album)
            }
        )
    }

    /// 音频档位 → 下载任务类型。
    private func kind(for variant: AudioVariant) -> MusicDownloadJob.Kind {
        switch variant.kind {
        case .atmos: return .atmos
        case .alac: return .alac
        case .ac3: return .atmos
        case .aac: return .aac
        }
    }

    private func qualityBadgeView(_ badge: QualityBadge, height: CGFloat = 15) -> some View {
        QualityBadgeIcon(badge: badge, height: height)
    }

    private var librarySection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack { VStack(alignment: .leading, spacing: 4) { Text("已下载曲库").font(.title3.weight(.semibold)); Text("\(model.library.count) 个目录 · ~/Music/amdl").font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("刷新", systemImage: "arrow.clockwise") { model.loadLibrary() }.workspaceButton() }
            ScrollView { LazyVStack(spacing: 0) { ForEach(model.library, id: \.path) { folder in Button { NSWorkspace.shared.open(folder) } label: { HStack(spacing: 12) { Image(systemName: "folder.fill").font(.title2).foregroundStyle(.secondary); VStack(alignment: .leading, spacing: 3) { Text(folder.lastPathComponent).font(.body.weight(.medium)); Text(folder.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle) }; Spacer(); Image(systemName: "arrow.up.right.square").foregroundStyle(.tertiary) }.padding(.vertical, 12).contentShape(Rectangle()) }.buttonStyle(.plain); Divider() } }.padding(.horizontal, 8) }.background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 8))
        }.padding(.vertical, 8)
    }

    private var settingsSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("下载器配置").font(.title3.weight(.semibold))
                        Text(modelConfigPath).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button("重载", systemImage: "arrow.clockwise") { model.loadConfig() }.workspaceButton()
                    saveConfigButton
                }

                AMDLConfigFormSection(
                    config: $model.config,
                    onFieldChange: { model.persistConfigChange() }
                )
            }
            .padding(.vertical, 8)
        }
        .contentMargins(.bottom, transportBottomInset, for: .scrollContent)
        .onAppear { if model.configText.isEmpty { model.loadConfig() } }
    }

    private var saveConfigButton: some View {
        Button { model.persistConfigChange() } label: {
            if saveConfigNeeded { Label("保存", systemImage: "square.and.arrow.down") }
            else { Label("已保存", systemImage: "checkmark.circle") }
        }
        .workspaceButton(prominent: true)
        .disabled(!saveConfigNeeded)
        .help("所有字段的改动都会自动写回 config.yaml")
    }

    private var saveConfigNeeded: Bool {
        AMDLConfigCodec.encode(model.config, into: model.configText) != model.configText
    }

    private var modelConfigPath: String { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/amdl/config.yaml").path }
    private var logView: some View { ScrollViewReader { proxy in ScrollView { Group {
        if model.output.isEmpty { Text("等待任务…") }
        else { Text(verbatim: model.output) }
    }.font(.system(size: 12, design: .monospaced)).foregroundStyle(model.output.isEmpty ? .tertiary : .primary).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(12).id("tail") }.background(.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 8)).onChange(of: model.output) { _, _ in proxy.scrollTo("tail", anchor: .bottom) } }.frame(minHeight: 140, maxHeight: .infinity) }

    private var loginSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Apple Music 登录").font(.title2.weight(.semibold))
            Text("登录信息交由本机 wrapper-lite 处理，并保存在 amdl 的本地登录缓存中。").font(.callout).foregroundStyle(.secondary)
            TextField("Apple Music 账号", text: $model.username).textFieldStyle(.roundedBorder).disabled(model.loginInProgress)
            SecureField("密码", text: $model.password).textFieldStyle(.roundedBorder).disabled(model.loginInProgress)
            if model.needsTwoFactor {
                VStack(alignment: .leading, spacing: 8) {
                    Label("需要 Apple Music 双重认证", systemImage: "checkmark.shield").font(.callout.weight(.medium))
                    TextField("输入 Apple 验证码", text: $model.twoFactorCode).textFieldStyle(.roundedBorder)
                        .onSubmit { model.submitCode() }
                    Button("提交验证码", systemImage: "arrow.up.circle.fill") { model.submitCode() }
                        .workspaceButton(prominent: true).disabled(model.twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if model.loginInProgress { ProgressView().controlSize(.small) }
            if !model.loginStep.isEmpty { Text(model.loginStep).font(.callout).foregroundStyle(model.needsTwoFactor ? .primary : .secondary).fixedSize(horizontal: false, vertical: true) }
            else if !model.statusMessage.isEmpty { Text(model.statusMessage).font(.caption).foregroundStyle(.secondary) }
            if !model.loginDetail.isEmpty { Text(model.loginDetail).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("打开 Docker", systemImage: "arrow.up.forward.app") { model.openDocker(fromLogin: true) }
                Spacer()
                Button("关闭") {
                    model.loginPresented = false
                    if !model.loginInProgress { model.password = "" }
                }.keyboardShortcut(.cancelAction)
                Button(loginButtonTitle) { model.login() }
                    .workspaceButton(prominent: true)
                    .disabled(model.loginInProgress || model.needsTwoFactor)
            }
        }
        .animation(AppMotion.transition(reduceMotion: reduceMotion), value: model.needsTwoFactor)
    }

    private var loginButtonTitle: String {
        if model.loginInProgress { return "正在登录…" }
        if model.loginStep == "登录失败" { return "重新登录" }
        return "登录"
    }
}

// Expand the viewport under the sidebar while keeping the initial content
// alignment and the end of the scroll range in the main column.
private struct MusicShelfUnderlay: ViewModifier {
    let insets: EdgeInsets

    func body(content: Content) -> some View {
        content
            .contentMargins(.leading, insets.leading, for: .scrollContent)
            .contentMargins(.trailing, insets.trailing, for: .scrollContent)
            .padding(.leading, -insets.leading)
            .padding(.trailing, -insets.trailing)
    }
}

/// 搜索结果的一个分区：标题 + 一整行横向滑动的卡片。
/// 每行独立滚动，空分区由调用方过滤掉，不渲染空壳。
private struct SearchSectionRow: View {
    let title: String
    let hits: [MusicSearchHit]
    let shelfInsets: EdgeInsets
    let scrollOffsets: BrowseScrollOffsets
    let scrollKey: String
    var badges: (MusicSearchResult) -> [QualityBadge]
    var play: (MusicSearchHit) -> Void
    var open: (MusicSearchHit) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(hits) { hit in
                        SearchSectionCard(
                            hit: hit,
                            badges: badges(hit.result),
                            play: { play(hit) },
                            open: { open(hit) }
                        )
                    }
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 2)
                .background(alignment: .topLeading) {
                    BrowseScrollRestoration(offsets: scrollOffsets, key: scrollKey)
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
            .modifier(MusicShelfUnderlay(insets: shelfInsets))
        }
    }
}

/// 分区内的单张卡片：艺人用圆形头像，其余用方形封面。
private struct SearchSectionCard: View {
    let hit: MusicSearchHit
    let badges: [QualityBadge]
    var play: () -> Void
    var open: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 艺人卡片略窄并做圆形裁切，和专辑/单曲区分开。
    private var isArtist: Bool {
        if case .artist = hit { return true }
        return false
    }

    /// 音乐视频是 16:9，卡片按宽高比调整；其余方形。
    private var isVideo: Bool {
        if case .musicVideo = hit { return true }
        return false
    }

    private var cardWidth: CGFloat {
        if isArtist { return 144 }
        if isVideo { return 214 }
        return 160
    }

    private var cardHeight: CGFloat {
        isVideo ? (cardWidth * 9 / 16).rounded() : cardWidth
    }

    private var result: MusicSearchResult { hit.result }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ZStack {
                AsyncImage(url: result.artworkURL) { phase in
                    if let image = phase.image {
                        // 用 fit 完整显示封面：专辑源图比例并不统一
                        // （实测有 1400×1400、也有 2228×3000），
                        // 用 fill 会裁掉画面，正是「图片有截断」的来源。
                        // 艺人仍用 fill，才能裁成圆形。
                        if isArtist {
                            image.resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .scaledToFill()
                        } else {
                            image.resizable()
                                .interpolation(.high)
                                .antialiased(true)
                                .scaledToFit()
                        }
                    } else {
                        ZStack {
                            Rectangle().fill(.quaternary)
                            Image(systemName: isArtist ? "person.fill"
                                  : (isVideo ? "play.rectangle.fill" : "music.note"))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: cardWidth, height: cardHeight)
                // 底色填满卡片：不同比例封面用 fit 显示时，留白处是统一的浅底，
                // 不会露出背景色造成「缺一块」的观感。
                .background {
                    Rectangle().fill(.quaternary.opacity(0.5))
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: isArtist ? cardWidth / 2 : 7,
                                            style: .continuous))

                // 悬停浮出播放按钮，与列表行的交互一致。
                if hovering {
                    Circle()
                        .fill(.black.opacity(0.45))
                        .frame(width: 40, height: 40)
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                }

            }
            .overlay(alignment: .bottomTrailing) {
                if !badges.isEmpty {
                    HStack(spacing: 1) {
                        ForEach(badges.sorted { $0 == .atmos && $1 != .atmos }, id: \.self) { badge in
                            Image(badge.symbolAsset)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 16, height: 16)
                                .foregroundStyle(.white)
                                .accessibilityLabel(badge.title)
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(5)
                }
            }
            .shadow(color: .black.opacity(hovering ? 0.22 : 0), radius: hovering ? 9 : 0, y: hovering ? 3 : 0)

            (Text(result.title) + Text(result.isExplicit ? " 🅴" : ""))
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .frame(width: cardWidth, alignment: isArtist ? .center : .leading)
                .padding(.top, 4)

            if let subtitle = subtitleText {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: cardWidth, alignment: isArtist ? .center : .leading)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { open() }
        .contextMenu {
            let playable = hit.section == .songs || hit.section == .musicVideos
            MusicCardActions(label: playable ? "播放" : "打开详情",
                             icon: playable ? "play.fill" : "arrow.right", action: open,
                             url: result.url, result: isArtist ? nil : result, assetTitle: result.title,
                             artwork: result.artworkURL.flatMap(CatalogArtworkImage.init(url:)))
        }
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel("\(result.title) \(result.displayArtists.joined(separator: "、"))")
    }

    /// 副标题：艺人显示“艺人”，其余优先显示艺人名，再退回专辑名。
    private var subtitleText: String? {
        switch hit {
        case .artist:
            return nil
        case .playlist:
            return result.artistName ?? "播放列表"
        default:
            // 合作曲拆开显示（IVE、Saweetie），组合实体保持完整。
            let artists = result.displayArtists
            if !artists.isEmpty { return artists.joined(separator: "、") }
            return result.collectionName
        }
    }
}

/// 分类页 / 艺人页的专辑磁贴：方形封面 + 名称 + 艺人，悬停浮起。
private struct MusicEditorialNotesView: View {
    let title: String
    var showFullNotes: ((MusicEditorialModal) -> Void)? = nil
    private var compact: Bool { showFullNotes != nil }
    let load: () async -> String?
    @State private var notes: AttributedString?
    @State private var isLoading = true
    static let metadataFontSize: CGFloat = 12
    private let previewLineHeight: CGFloat = 16
    private let previewLineLimit = 2

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !compact && notes != nil { Text(title).font(.headline) }
            if let notes {
                if compact {
                    compactPreview(notes)
                } else {
                    Text(notes)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if isLoading {
                ProgressView().controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, compact ? 2 : 8)
        .task {
            guard isLoading else { return }
            let value = await load()
            guard !Task.isCancelled else { return }
            let markup = value?
                .replacingOccurrences(of: #"(?i)<br\s*/?\s*>"#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: #"\n(?:[ \t]*\n){2,}"#, with: "\n\n", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let markup {
                let formatted = Self.formattedNotes(markup)
                notes = formatted.characters.contains { !$0.isWhitespace } ? formatted : nil
            }
            isLoading = false
        }
    }

    private static func formattedNotes(_ markup: String) -> AttributedString {
        let tags = #/(?i)\\?<(/)?(i|em|b|strong)\s*>/#
        var result = AttributedString()
        var cursor = markup.startIndex
        var italicDepth = 0
        var boldDepth = 0

        func styled(_ text: Substring) -> AttributedString {
            var part = AttributedString(String(text))
            var intent: InlinePresentationIntent = []
            if italicDepth > 0 { intent.insert(.emphasized) }
            if boldDepth > 0 { intent.insert(.stronglyEmphasized) }
            part.inlinePresentationIntent = intent
            return part
        }

        for match in markup.matches(of: tags) {
            result.append(styled(markup[cursor..<match.range.lowerBound]))
            let change = match.1 == nil ? 1 : -1
            switch match.2.lowercased() {
            case "b", "strong": boldDepth = max(0, boldDepth + change)
            default: italicDepth = max(0, italicDepth + change)
            }
            cursor = match.range.upperBound
        }

        result.append(styled(markup[cursor...]))
        return result
    }

    private func compactPreview(_ notes: AttributedString) -> some View {
        GeometryReader { geometry in
            let preview = previewLines(notes, width: geometry.size.width)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(preview.lines.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(preview.lines[index])
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        if preview.truncated && index == preview.lines.count - 1 {
                            Spacer(minLength: 0)
                            Button("更多") { showFullNotes?(MusicEditorialModal(title: title, notes: notes)) }
                                .buttonStyle(.plain)
                                .fontWeight(.semibold)
                                .foregroundStyle(.primary)
                                .fixedSize()
                                .accessibilityLabel("阅读完整简介")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: previewLineHeight, alignment: .topLeading)
                }
            }
            .font(.system(size: Self.metadataFontSize))
        }
        .frame(height: previewLineHeight * CGFloat(previewLineLimit))
    }

    private func previewLines(_ notes: AttributedString, width: CGFloat) -> (lines: [AttributedString], truncated: Bool) {
        let font = NSFont.systemFont(ofSize: Self.metadataFontSize)
        var preview = AttributedString()
        let measured = NSMutableAttributedString(string: "")
        for run in notes.runs {
            var part = AttributedString(notes[run.range])
            let text = String(part.characters).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            var traits: NSFontTraitMask = []
            if run.inlinePresentationIntent?.contains(.emphasized) == true { traits.insert(.italicFontMask) }
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true { traits.insert(.boldFontMask) }
            let runFont = traits.isEmpty ? font : NSFontManager.shared.convert(font, toHaveTrait: traits)
            part = AttributedString(text)
            part.inlinePresentationIntent = run.inlinePresentationIntent
            preview.append(part)
            measured.append(NSAttributedString(string: text, attributes: [.font: runFont]))
        }
        let text = measured.string as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(measured)
        let moreFont = NSFont.systemFont(ofSize: Self.metadataFontSize, weight: .semibold)
        let moreWidth = ceil(("更多" as NSString).size(withAttributes: [.font: moreFont]).width) + 16
        var lines: [AttributedString] = []
        var start = 0
        for index in 0..<previewLineLimit where start < text.length {
            let available = max(1, width - 2)
            var count = CTTypesetterSuggestLineBreak(typesetter, start, available)
            let truncated = index == previewLineLimit - 1 && start + count < text.length
            if truncated {
                count = CTTypesetterSuggestLineBreak(typesetter, start, max(1, available - moreWidth))
            }
            guard count > 0 else { return (lines, true) }
            let range = NSRange(location: start, length: count)
            if let stringRange = Range(range, in: measured.string),
               let attributedRange = Range(stringRange, in: preview) {
                var line = AttributedString(preview[attributedRange])
                while line.characters.last?.isWhitespace == true {
                    line.characters.removeLast()
                }
                if truncated { line.append(AttributedString("…")) }
                lines.append(line)
            }
            start += count
            if truncated { return (lines, true) }
        }
        return (lines, false)
    }

}

private struct MusicEditorialModal {
    let title: String
    let notes: AttributedString

    @MainActor func content(close: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Text(title)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                Text(notes)
                    .font(.body)
                    .lineSpacing(1)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("关闭", action: close)
                .workspaceButton(prominent: true)
                .keyboardShortcut(.cancelAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(36)
        .onExitCommand(perform: close)
    }

}

private extension EnvironmentValues {
    @Entry var musicCardModel: AppleMusicDownloadModel? = nil
    @Entry var saveMusicCardAsset: ((MusicCardAsset, String) -> Void)? = nil
}

private enum MusicCardAsset {
    case image(CatalogArtworkImage)
    case motion(CatalogArtworkMotion)
    case editorialMotion(URL)
    case playlist(URL)
}

private struct MusicCardAssetActions: View {
    let title: String
    var banner: CatalogArtworkImage? = nil
    var artwork: CatalogArtworkImage? = nil
    var motion: MusicCardAsset? = nil
    var playlist: URL? = nil
    var artworkLabel = "下载封面"

    @Environment(\.saveMusicCardAsset) private var save

    var body: some View {
        if let save, banner != nil || artwork != nil || motion != nil {
            Section("图片与插图") {
                if let banner {
                    Button("下载横幅原图…", systemImage: "photo") {
                        save(.image(banner), title + " - 横幅")
                    }
                }
                if let artwork {
                    Button(artworkLabel + "…", systemImage: "photo") {
                        save(.image(artwork), title + " - 封面")
                    }
                }
                if let motion {
                    Button("下载动态插图…", systemImage: "film") {
                        save(motion, title + " - 动态插图")
                    }
                }
            }
        }
        if let save, let playlist {
            Section("播放列表") {
                Button("导出播放列表（CSV）…", systemImage: "list.bullet") {
                    save(.playlist(playlist), title + " - 播放列表")
                }
            }
        }
    }
}

private struct MusicCardActions: View {
    let label: String
    let icon: String
    let action: () -> Void
    var url = ""
    var result: MusicSearchResult? = nil
    var openAlbum: (() -> Void)? = nil
    var download: (() -> Void)? = nil
    var assetTitle: String? = nil
    var artwork: CatalogArtworkImage? = nil
    var banner: CatalogArtworkImage? = nil
    var motion: MusicCardAsset? = nil
    var playlist: URL? = nil
    var artworkLabel = "下载封面"

    @Environment(\.musicCardModel) private var model

    var body: some View {
        Button(label, systemImage: icon, action: action)
        if let openAlbum {
            Button("打开专辑", systemImage: "square.stack", action: openAlbum)
        }
        if let download {
            Button("下载…", systemImage: "arrow.down.to.line", action: download)
        } else if let model, let result, !result.url.isEmpty,
                  result.kind != "artist", result.kind != "radioStation" {
            if result.kind?.hasSuffix("Video") == true {
                Button("选择下载规格…", systemImage: "arrow.down.to.line", action: action)
            } else {
                Menu("下载", systemImage: "arrow.down.to.line") {
                    let traits = result.audioTraits.map { $0.lowercased() }
                    if traits.contains(where: { $0.contains("atmos") || $0.contains("spatial") }) {
                        Button("杜比全景声") { enqueue(result, kind: .atmos, model: model) }
                    }
                    if traits.contains(where: { $0.contains("lossless") || $0.contains("hi-res") || $0.contains("hires") || $0.contains("hi_res") }) {
                        Button("ALAC 无损") { enqueue(result, kind: .alac, model: model) }
                    }
                    Button("高品质") { enqueue(result, kind: .aac, model: model) }
                    if result.audioTraits.isEmpty, result.collectionId != nil || result.kind == "playlist" {
                        Button("在详情页查看音质…", action: action)
                    }
                }
            }
        }
        if let title = assetTitle ?? result?.title {
            let resultMotion = CatalogArtworkMotion(square: result?.animatedArtworkURL, tall: result?.portraitVideo)
            MusicCardAssetActions(title: title, banner: banner,
                                  artwork: artwork ?? result?.artworkURL.flatMap(CatalogArtworkImage.init(url:)),
                                  motion: motion ?? resultMotion.map(MusicCardAsset.motion),
                                  playlist: playlist ?? result.flatMap {
                                      $0.kind == "playlist" ? CuratorScraper.publicCatalogPage($0.url, kind: "playlist") : nil
                                  },
                                  artworkLabel: artworkLabel)
        }
        let link = result.flatMap { $0.url.isEmpty ? nil : $0.url } ?? url
        if !link.isEmpty {
            Divider()
            Button("复制链接", systemImage: "link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(link, forType: .string)
            }
        }
    }

    private func enqueue(_ result: MusicSearchResult, kind: MusicDownloadJob.Kind, model: AppleMusicDownloadModel) {
        model.enqueue(title: result.title, artist: result.artistName, artworkURL: result.artworkURL,
                      url: result.url, kind: kind, includeLyrics: kind != .musicVideo)
    }
}

private struct CategoryAlbumTile: View {
    let album: MusicSearchResult
    var artistPage = false
    var featured = false
    var action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isArtist: Bool { album.kind == "artist" }
    private var isVideo: Bool { album.kind?.hasSuffix("Video") == true }

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) {
                GeometryReader { proxy in
                    AsyncImage(url: album.artworkURL) { phase in
                        if let image = phase.image {
                            image.resizable().scaledToFill()
                        } else {
                            ZStack {
                                Rectangle().fill(.quaternary)
                                Image(systemName: "music.note").foregroundStyle(.secondary)
                            }
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipShape(isArtist ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: 6)))
                    .shadow(color: .black.opacity(hovering ? 0.24 : 0),
                            radius: hovering ? 10 : 0, y: hovering ? 4 : 0)
                }
                .aspectRatio(isVideo ? 16.0 / 9.0 : 1, contentMode: .fit)

                (Text(album.title) + Text(album.isExplicit ? " 🅴" : ""))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity, alignment: isArtist ? .center : .leading)
                    .padding(.top, 4)
                let summary = featured ? album.editorialSummary?
                    .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                    .trimmingCharacters(in: .whitespacesAndNewlines) : nil
                let subtitle = artistPage ? ((summary?.isEmpty == false ? summary : nil) ?? album.releaseYear) : album.artistName
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(featured ? 2 : 1)
                }
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            MusicCardActions(label: isVideo ? "播放" : "打开详情",
                             icon: isVideo ? "play.fill" : "arrow.right",
                             action: action, url: album.url, result: isArtist ? nil : album,
                             assetTitle: album.title, artwork: album.artworkURL.flatMap(CatalogArtworkImage.init(url:)),
                             artworkLabel: isArtist ? "下载艺人照片" : (isVideo ? "下载视频封面" : "下载封面"))
        }
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel("\(album.title) \(album.artistName ?? "")")
    }
}

private struct ArtistCreditLinks: View {
    let credits: [MusicArtistCredit]
    let fallbackName: String
    var prominent = false
    var open: (MusicArtistCredit) -> Void

    var body: some View {
        if credits.isEmpty {
            Text(fallbackName).foregroundStyle(prominent ? Color.primary : Color.secondary).lineLimit(1)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    ForEach(credits) { artist in
                        if artist.id != credits.first?.id {
                            Text("、").foregroundStyle(.secondary)
                        }
                        Button {
                            open(artist)
                        } label: {
                            ArtistCreditLabel(name: artist.name, prominent: prominent)
                        }
                        .buttonStyle(.plain)
                        .help("查看艺人 · \(artist.name)")
                    }
                }
                .fixedSize(horizontal: true, vertical: false)

                Menu {
                    ForEach(credits) { artist in
                        Button(artist.name) { open(artist) }
                    }
                } label: {
                    ArtistCreditLabel(name: credits.map(\.name).joined(separator: "、"), prominent: prominent)
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("选择艺人")
            }
        }
    }
}

private struct ArtistCreditLabel: View {
    let name: String
    var prominent = false
    @State private var hovering = false

    var body: some View {
        Text(name)
            .foregroundStyle(prominent ? Color.primary : Color.secondary)
            .lineLimit(1)
            .underline(hovering)
            .onHover { hovering = $0 }
    }
}

private struct MusicResultTile: View {
    let result: MusicSearchResult
    let subtitle: String
    let artworkSize: CGFloat
    let isArtist: Bool
    let showsMenu: Bool
    var badges: [QualityBadge] = []
    var usesSongListStyle = false
    var menuTint: Color? = nil
    var openAlbum: (() -> Void)? = nil
    var open: () -> Void
    @State private var hoveringAlbum = false

    private var artwork: some View {
        AsyncImage(url: result.artworkURL) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: isArtist ? "person.fill" : "music.note")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: artworkSize, height: artworkSize)
        .clipShape(RoundedRectangle(cornerRadius: isArtist ? artworkSize / 2 : 5))
    }

    private var songTitle: some View {
        HStack(spacing: 4) {
            Text(result.title)
                .font(usesSongListStyle ? .callout : .callout.weight(.semibold))
                .lineLimit(1)
            if result.isExplicit {
                Image(systemName: "e.square.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("含露骨内容")
            }
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            if let openAlbum {
                Button(action: open) { artwork }
                    .buttonStyle(.plain)
                    .accessibilityLabel("播放\(result.title)")

                VStack(alignment: .leading, spacing: 3) {
                    Button(action: open) { songTitle }
                        .buttonStyle(.plain)
                    Button(action: openAlbum) {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .underline(hoveringAlbum)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveringAlbum = $0 }
                    .help("打开专辑")
                }
                .padding(.leading, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Button(action: open) {
                    HStack(spacing: 10) {
                        artwork

                        VStack(alignment: .leading, spacing: 3) {
                            songTitle
                            if !subtitle.isEmpty {
                                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        if !showsMenu {
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(result.title)

            }

            if showsMenu {
                HStack(spacing: 4) {
                    ForEach(badges, id: \.self) { badge in
                        QualityBadgeIcon(badge: badge, height: 19, symbolOnly: true)
                    }
                }
                Menu {
                    cardActions
                } label: {
                    Image(systemName: "ellipsis")
                        .foregroundStyle(menuTint ?? .primary)
                        .frame(width: 20, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("\(result.title)的更多操作")
            }
        }
        .contentShape(Rectangle())
        .contextMenu { cardActions }
    }

    private var cardActions: some View {
        MusicCardActions(label: showsMenu ? "播放" : "打开详情",
                         icon: showsMenu ? "play.fill" : "arrow.right",
                         action: open, url: result.url, result: isArtist ? nil : result,
                         openAlbum: openAlbum, assetTitle: result.title,
                         artwork: result.artworkURL.flatMap(CatalogArtworkImage.init(url:)),
                         artworkLabel: isArtist ? "下载艺人照片" : "下载封面")
    }
}

/// 分类卡片：16:9 封面 + 左下角白色标题，悬停时轻微放大并浮起阴影。
/// 编辑推荐页的卡片：方形封面（艺人为圆形）+ 标题 + 副标题，悬停显示播放键。
private struct MusicVideoRequest: Identifiable {
    let id = UUID()
    let catalogID: String?
    let title: String
    let url: String
    let artist: String?
    let artwork: URL?
}

private struct MusicVideoDetailView: View {
    @State var request: MusicVideoRequest
    let model: AppleMusicDownloadModel
    @Environment(\.dismiss) private var dismiss
    @State private var playing = false
    @State private var selectingDownload = false
    @State private var detecting = false
    @State private var detectionFailed = false
    @State private var videoFormats: [Int: String] = [:]
    @State private var metadata = ""
    @State private var more: [MusicSearchResult] = []
    @State private var related: [MusicSearchResult] = []
    private var heights: [Int] { videoFormats.keys.sorted(by: >) }
    @State private var audioTypes: [String] = []
    @State private var height: Int?
    @State private var audioType: String?
    @State private var detectionRequest = 0
    @State private var queued = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack {
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            HStack(spacing: 24) {
                ZStack {
                    Rectangle().fill(.quaternary)
                    AsyncImage(url: request.artwork) { image in
                        image.resizable().scaledToFill()
                    } placeholder: {
                        Image(systemName: "play.rectangle").font(.largeTitle)
                    }
                }
                .frame(width: 400, height: 225)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 10) {
                    Text(request.title).font(.title.bold())
                    if let artist = request.artist, !artist.isEmpty {
                        Text(artist).font(.title3).foregroundStyle(.secondary)
                    }
                    if !metadata.isEmpty { Text(metadata).font(.callout).foregroundStyle(.secondary) }
                    HStack {
                        Button("播放", systemImage: "play.fill") {
                            MusicPlaybackBridge.shared.pauseAudioForVideo()
                            playing = true
                        }
                        .workspaceButton(prominent: true)
                        Button("下载", systemImage: "arrow.down.to.line") {
                            selectingDownload = true
                            queued = false
                            if heights.isEmpty && !detecting { detectionRequest += 1 }
                        }
                    }
                    Button("检测视频品质", systemImage: "waveform") { detectionRequest += 1 }
                        .disabled(detecting)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if detecting {
                ProgressView("正在检测视频流和音频流…").controlSize(.small)
            } else if detectionFailed {
                Text("暂未查到视频规格，可重新检测。").foregroundStyle(.secondary)
            } else if !heights.isEmpty {
                if selectingDownload {
                    HStack {
                        Picker("视频流", selection: $height) {
                            ForEach(heights, id: \.self) { value in Text(videoFormats[value] ?? "\(value)p").tag(Optional(value)) }
                        }
                        Picker("音频流", selection: $audioType) {
                            ForEach(audioTypes, id: \.self) { value in Text(audioLabel(value)).tag(Optional(value)) }
                        }
                        Button("加入下载队列") {
                            guard let height, let audioType else { return }
                            model.enqueue(title: request.title, artist: request.artist, artworkURL: request.artwork,
                                          url: request.url, kind: .musicVideo, videoHeight: height, videoAudio: audioType)
                            selectingDownload = false
                            queued = true
                        }
                        .workspaceButton(prominent: true)
                        .disabled(height == nil || audioType == nil)
                    }
                } else {
                    Text((heights.compactMap { videoFormats[$0] } + audioTypes.map(audioLabel)).joined(separator: " · "))
                        .foregroundStyle(.secondary)
                }
            }
            if queued { Text("已提交下载任务").foregroundStyle(.secondary) }
            videoShelf("艺人的更多音乐视频", items: more)
            videoShelf("你可能也喜欢", items: related)
        }
        .padding(24)
        .frame(width: 770)
        .sheet(isPresented: $playing) { MusicVideoPlaybackView(request: request) }
        .task(id: request.id) {
            guard let id = request.catalogID else { return }
            let catalog = await model.musicVideoCatalog(id: id)
            guard !Task.isCancelled else { return }
            metadata = catalog.metadata
            more = catalog.more
            related = catalog.related
        }
        .task(id: detectionRequest) {
            guard detectionRequest > 0 else { return }
            await detectStreams()
        }
    }

    @ViewBuilder
    private func videoShelf(_ title: String, items: [MusicSearchResult]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(items) { item in
                            CategoryAlbumTile(album: item) {
                                selectingDownload = false
                                detectionRequest = 0
                                videoFormats = [:]
                                audioTypes = []
                                detectionFailed = false
                                queued = false
                                metadata = ""
                                more = []
                                related = []
                                request = MusicVideoRequest(catalogID: item.trackId.map(String.init), title: item.title,
                                                            url: item.url, artist: item.artistName, artwork: item.artworkURL)
                            }
                            .frame(width: 180)
                        }
                    }
                }
            }
        }
    }

    private func audioLabel(_ type: String) -> String {
        switch type {
        case "atmos": "杜比全景声"
        case "ac3": "杜比数字 AC-3"
        default: "高品质立体声"
        }
    }

    private func detectStreams() async {
        detecting = true
        detectionFailed = false
        defer { detecting = false }
        do {
            let formats = try await MusicPlaybackBridge.shared.detectMusicVideo(
                id: request.catalogID, server: model.configValue("lite-server"))
            try Task.checkCancellation()
            videoFormats = formats.video
            audioTypes = formats.audio
            height = heights.first
            audioType = audioTypes.first
        } catch {
            if !Task.isCancelled { detectionFailed = true }
        }
    }
}

private struct MusicVideoPlaybackView: View {
    let request: MusicVideoRequest
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?
    @State private var failure = false
    @State private var attempt = 0
    @State private var failureObserver: NSKeyValueObservation?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(request.title).font(.headline).lineLimit(1)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            ZStack {
                Color.black
                if failure {
                    VStack(spacing: 12) {
                        Text("无法播放此音乐视频")
                        Button("重试") { attempt += 1 }
                    }
                    .foregroundStyle(.white)
                } else if let player {
                    MusicVideoPlayerSurface(player: player)
                } else {
                    ProgressView("正在准备视频…")
                        .colorScheme(.dark)
                }
            }
            .aspectRatio(16.0 / 9.0, contentMode: .fit)
        }
        .frame(minWidth: 520, idealWidth: 800)
        .task(id: attempt) {
            failure = false
            player?.pause()
            player = nil
            failureObserver = nil
            do {
                let source = try await MusicPlaybackBridge.shared.prepareMusicVideo(id: request.catalogID, url: request.url)
                try Task.checkCancellation()
                let item = AVPlayerItem(url: source)
                let video = AVPlayer(playerItem: item)
                failureObserver = item.observe(\.status, options: [.initial, .new]) { item, _ in
                    guard item.status == .failed else { return }
                    Task { @MainActor in
                        guard player === video else { return }
                        failure = true
                    }
                }
                player = video
                video.play()
            } catch {
                if !Task.isCancelled { failure = true }
            }
        }
        .onDisappear {
            failureObserver = nil
            player?.pause()
            player = nil
        }
    }
}

private struct MusicVideoPlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player {
            view.player = player
        }
    }

    static func dismantleNSView(_ view: AVPlayerView, coordinator: Void) {
        view.player = nil
    }
}

private struct CuratorItemCard: View {
    let item: CuratorItem
    var showsHeroDescriptionOverlay = true
    var action: () -> Void

    @State private var hovering = false
    @State private var catalogDescription: String?
    @State private var editorialMotion: (page: URL, motion: CatalogArtworkMotion?)?
    @Environment(\.musicCardModel) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 音乐视频是 16:9 宽幅，其余按方形处理。
    private var isVideo: Bool { item.kind == .musicVideo }

    /// 卡片高度：艺人圆形略窄，MV 稍矮，其余 140pt。
    private var side: CGFloat {
        if item.isHero { return 190 }
        return 140
    }

    private var displayDescription: String {
        let supplied = item.description.trimmingCharacters(in: .whitespacesAndNewlines)
        return supplied.isEmpty ? (catalogDescription ?? "") : supplied
    }

    /// 卡片宽度按内容比例：顶部横幅 1000:670，MV 16:9，其余方形。
    private var cardWidth: CGFloat {
        if item.isHero { return (side * 1000 / 670).rounded() }
        if isVideo { return (side * 16.0 / 9.0).rounded() }
        return side
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if item.isHero {
                Text(item.heading.uppercased())
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .opacity(item.heading.isEmpty ? 0 : 1)
                Text(item.title)
                    .font(.system(size: 15, weight: .medium))
                    .lineLimit(1)
                Text(item.subtitle.isEmpty ? " " : item.subtitle)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .padding(.bottom, 6)
            }
            ZStack {
                AsyncImage(url: item.artworkURL(side: side)) { phase in
                    if let image = phase.image {
                        // 高分辨率源图缩到卡片尺寸：显式开高质量插值，
                        // 否则 SwiftUI 默认插值在小图上会发虚。
                        image
                            .resizable()
                            .interpolation(.high)
                            .antialiased(true)
                            .scaledToFill()
                    } else {
                        ZStack {
                            Rectangle().fill(.quaternary)
                            Image(systemName: icon)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: cardWidth, height: side)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: item.isCircular ? side / 2 : 7,
                                            style: .continuous))

                if hovering {
                    Circle()
                        .fill(.black.opacity(0.42))
                        .frame(width: 40, height: 40)
                    Image(systemName: "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                }

            }
            .overlay(alignment: .bottomLeading) {
                if item.isHero && showsHeroDescriptionOverlay {
                    let coverSide: CGFloat = 50
                    let coverURL = item.coverArtworkURL(side: coverSide)
                    HStack(alignment: .bottom, spacing: 10) {
                        Text(displayDescription)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 34, alignment: .bottomLeading)

                        if let coverURL {
                            AsyncImage(url: coverURL) { phase in
                                phase.image?.resizable().interpolation(.high).scaledToFill()
                            }
                            .frame(width: coverSide, height: coverSide)
                            .clipShape(RoundedRectangle(cornerRadius: 5))
                            .accessibilityHidden(true)
                        }
                    }
                    .padding(10)
                    .background {
                        LinearGradient(colors: [.clear, .black.opacity(0.65)],
                                       startPoint: .top, endPoint: .bottom)
                    }
                    .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: item.isCircular ? side / 2 : 7))
            .shadow(color: .black.opacity(hovering ? 0.22 : 0),
                    radius: hovering ? 9 : 0, y: hovering ? 3 : 0)

            if !item.isHero {
                Text(item.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .frame(width: cardWidth, alignment: item.isCircular ? .center : .leading)
                    .padding(.top, 4)

                Text(item.subtitle.isEmpty ? " " : item.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: cardWidth, alignment: item.isCircular ? .center : .leading)
                    .frame(height: 14)
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .contextMenu {
            MusicCardActions(label: item.kind == .musicVideo ? "播放" : (needsSearch ? "搜索此条目" : "打开详情"),
                             icon: item.kind == .musicVideo ? "play.fill" : (needsSearch ? "magnifyingglass" : "arrow.right"),
                             action: action, url: item.url, assetTitle: item.title,
                             artwork: item.downloadableCover, banner: item.isHero ? item.originalArtwork : nil,
                             motion: motionAsset, playlist: item.kind == .playlist ? editorialPage : nil,
                             artworkLabel: artworkLabel)
        }
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
        .task(id: hovering ? editorialPage : nil) {
            guard hovering, let page = editorialPage, editorialMotion?.page != page else { return }
            do {
                let motion = try await CuratorScraper.fetchEditorialMotion(page)
                guard !Task.isCancelled else { return }
                editorialMotion = (page, motion)
            } catch {
                // 菜单里的保存命令仍可重试。
            }
        }
        .task(id: item.id) {
            guard item.isHero, item.description.isEmpty, catalogDescription == nil,
                  let model, !item.itemID.isEmpty else { return }
            let resource: AppleMusicDownloadModel.EditorialResource
            switch item.kind {
            case .playlist: resource = .playlist
            case .album: resource = .album
            default: return
            }
            catalogDescription = await model.editorialNotes(id: item.itemID, resource: resource)
        }
        .accessibilityLabel("\(item.title) \(item.subtitle)")
    }

    private var needsSearch: Bool { item.kind == .radioStation || item.kind == .song }

    private var editorialPage: URL? {
        guard item.kind == .album || item.kind == .playlist else { return nil }
        return CuratorScraper.publicCatalogPage(item.url, kind: item.kind.rawValue)
    }

    private var motionAsset: MusicCardAsset? {
        guard let page = editorialPage else { return nil }
        if editorialMotion?.page == page { return editorialMotion?.motion.map(MusicCardAsset.motion) }
        return .editorialMotion(page)
    }

    private var artworkLabel: String {
        switch item.kind {
        case .artist: "下载艺人照片"
        case .musicVideo: "下载视频封面"
        default: "下载封面"
        }
    }

    private var icon: String {
        switch item.kind {
        case .artist: "person.fill"
        case .playlist: "music.note.list"
        case .musicVideo: "play.rectangle.fill"
        case .radioStation: "dot.radiowaves.left.and.right"
        default: "music.note"
        }
    }
}

/// 播放列表曲目行：封面、歌曲与专辑、艺人、音质、时长和下载。
/// 艺人名和专辑名可点击跳转，悬停时显示下划线。
private struct PlaylistTrackRow: View {
    let track: MusicSearchResult
    let narrow: Bool
    /// 是否隐藏音质 logo、改显示最高质量文本。
    let showsBestQuality: Bool
    /// m3u8 解析出的真实最高品质；nil 表示尚未探测完成。
    let realQuality: String?
    let badges: [QualityBadge]
    var play: () -> Void
    var openArtist: (MusicArtistCredit) -> Void
    var openAlbum: () -> Void
    var download: () -> Void

    @State private var hovering = false
    @State private var hoveringAlbum = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: narrow ? 6 : 10) {
            AsyncImage(url: track.artworkURL) { phase in
                if let image = phase.image {
                    image.resizable().scaledToFill()
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: 34, height: 34)
            .clipShape(RoundedRectangle(cornerRadius: 5))

            VStack(alignment: .leading, spacing: 2) {
                (Text(track.title) + Text(track.isExplicit ? " 🅴" : ""))
                    .font(.body)
                    .foregroundStyle(track.isPlayable ? Color.primary : Color(nsColor: .disabledControlTextColor))
                    .lineLimit(narrow ? 1 : nil)
                    .fixedSize(horizontal: false, vertical: true)
                if narrow {
                    ArtistCreditLinks(credits: track.artistCredits, fallbackName: track.artistName ?? "", open: openArtist)
                        .font(.caption)
                }

                if !narrow, let album = track.collectionName, !album.isEmpty {
                    Button(action: openAlbum) {
                        Text(album)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .underline(hoveringAlbum && track.albumID != nil)
                    }
                    .buttonStyle(.plain)
                    .disabled(track.albumID == nil)
                    .onHover { hoveringAlbum = $0 }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !narrow {
                ArtistCreditLinks(credits: track.artistCredits, fallbackName: track.artistName ?? "", open: openArtist)
                    .font(.callout)
                    .frame(width: Self.artistWidth, alignment: .leading)
            }

            HStack(spacing: narrow ? 5 : Self.durationSpacing) {
                ZStack(alignment: .trailing) {
                    Color.clear
                        .frame(height: 1)
                        .accessibilityHidden(true)
                    if showsBestQuality && track.isPlayable {
                        DetectedQualityLabel(result: realQuality)
                    } else {
                        HStack(spacing: 4) {
                            ForEach(badges, id: \.self) { badge in
                                QualityBadgeIcon(badge: badge, height: narrow ? 15 : 19, symbolOnly: true)
                            }
                        }
                    }
                }
                .frame(width: narrow ? (showsBestQuality ? 82 : 48) : Self.qualityWidth, alignment: .trailing)

                Text(durationText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: narrow ? 40 : Self.durationWidth, alignment: .leading)
            }

            Button(action: download) {
                Image(systemName: "arrow.down.circle")
                    .frame(width: Self.actionWidth)
            }
            .buttonStyle(.borderless)
            .disabled(!track.isPlayable)
            .help("下载这首歌")
        }
        .opacity(track.isPlayable ? 1 : 0.58)
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(hovering ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: play)
        .contextMenu {
            if track.isPlayable {
                MusicCardActions(label: "播放", icon: "play.fill", action: play, url: track.url,
                             openAlbum: track.albumID != nil || track.collectionId != nil ? openAlbum : nil,
                             download: download)
            }
        }
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
    }

    private static let artistWidth: CGFloat = 166
    private static let durationWidth: CGFloat = 44
    private static let durationSpacing: CGFloat = 6
    private static let actionWidth: CGFloat = 18

    private static let qualityWidth: CGFloat = 174

    static var columnHeaders: some View {
        HStack(spacing: 10) {
            Text("歌曲")
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("艺人")
                .frame(width: artistWidth, alignment: .leading)
            Text("时长")
                .frame(width: durationWidth, alignment: .leading)
                .padding(.leading, qualityWidth + durationSpacing)
            Color.clear.frame(width: actionWidth, height: 1)
                .accessibilityHidden(true)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
    }

    private var durationText: String {
        guard let milliseconds = track.durationMilliseconds, milliseconds > 0 else { return "–:––" }
        let seconds = milliseconds / 1000
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

}

private struct BrowseCategoryCard: View {
    let category: BrowseCategory
    var action: () -> Void

    @State private var hovering = false
    @State private var loaded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            GeometryReader { proxy in
                ZStack(alignment: .bottomLeading) {
                    // 底色先铺上：封面未到达时也是 Apple 卡片同色块，不会闪白。
                    category.backgroundColor
                    AsyncImage(url: category.artworkURL(width: proxy.size.width)) { phase in
                        if let image = phase.image {
                            image
                                .resizable()
                                .scaledToFill()
                                .onAppear { loaded = true }
                        }
                    }
                    // 底部渐变压暗，保证白色标题在任何封面上都可读。
                    LinearGradient(
                        colors: [.clear, .black.opacity(0.55)],
                        startPoint: .center,
                        endPoint: .bottom
                    )
                    Text(category.name)
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                        .padding(.horizontal, 12)
                        .padding(.bottom, 10)
                }
                .frame(width: proxy.size.width, height: proxy.size.width * 9 / 16)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(.white.opacity(0.08))
                }
                .shadow(color: .black.opacity(hovering ? 0.22 : 0), radius: hovering ? 10 : 0, y: hovering ? 4 : 0)
                .scaleEffect(hovering && !reduceMotion ? 1.015 : 1)
                .opacity(loaded || !hovering ? 1 : 0.92)
            }
            .aspectRatio(16 / 9, contentMode: .fit)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("打开分类", systemImage: "arrow.right", action: action)
            MusicCardAssetActions(title: category.name, banner: category.originalArtwork)
        }
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
        .help("搜索 \(category.name)")
        .accessibilityLabel(category.name)
    }
}

/// 专辑曲目行：同样的悬停行为与下载菜单。
private struct AlbumTrackRow: View {
    let compact: Bool
    let track: MusicAlbumDetail.Track
    let albumArtist: String
    /// 是否隐藏音质 logo、改显示最高质量文本。
    let showsBestQuality: Bool
    /// m3u8 解析出的真实最高品质；nil 表示尚未探测完成。
    let realQuality: String?
    let badges: [QualityBadge]
    /// 该曲目正在播放：序号位换成跳动的播放指示条。
    var isPlaying = false
    var play: () -> Void
    var openArtist: (MusicArtistCredit) -> Void
    /// 打开下载悬浮窗（品质 / 歌词 / 元数据）。
    var openVariants: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 曲目艺人与专辑艺人一致（忽略大小写与首尾空白）时不显示。
    private var showsTrackArtist: Bool {
        let trackArtist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let owner = albumArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trackArtist.isEmpty else { return false }
        return trackArtist.compare(owner, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame
            || track.artistCredits.contains { $0.name.compare(owner, options: [.caseInsensitive, .diacriticInsensitive]) != .orderedSame }
    }

    var body: some View {
        HStack(spacing: compact ? 10 : 12) {
            ZStack {
                if isPlaying {
                    NowPlayingBars()
                } else if hovering && track.isPlayable {
                    Button(action: play) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)
                    .transition(.opacity)
                } else {
                    Text("\(track.number)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        // 三位数曲序不能折行。
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .frame(width: compact ? 26 : 34, alignment: .trailing)
            .overlay(alignment: .leading) {
                // 热门标记：浮在序号左侧，不参与布局、不挤压其他元素。
                if track.isPopular && !isPlaying && !hovering {
                    Text("∙")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.gray)
                        .offset(x: -8)
                }
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    if track.isVideo {
                        Image(systemName: "play.rectangle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    (Text(track.title)
                        + Text(track.isExplicit ? " 🅴" : ""))
                        .font(.body)
                        .foregroundStyle(track.isPlayable ? Color.primary : Color(nsColor: .disabledControlTextColor))
                        .lineLimit(nil)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: play)
                if showsTrackArtist {
                    ArtistCreditLinks(credits: track.artistCredits, fallbackName: track.artist, open: openArtist)
                        .font(.caption)
                }
            }
            .frame(minHeight: 36, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)

            ZStack(alignment: .trailing) {
                Color.clear.frame(height: 1).accessibilityHidden(true)
                if showsBestQuality && track.isPlayable {
                    DetectedQualityLabel(result: realQuality)
                } else {
                    HStack(spacing: 4) {
                        ForEach(badges, id: \.self) { badge in
                            QualityBadgeIcon(badge: badge, height: 19, symbolOnly: true)
                        }
                    }
                }
            }
            .frame(width: showsBestQuality ? 108 : 58, alignment: .trailing)
            .frame(minHeight: 28)
            Text(track.durationText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            // 下载按钮：点击直接弹出悬浮窗（品质 + 歌词 + 元数据）。
            Button(action: openVariants) {
                Image(systemName: "arrow.down.circle")
            }
            .buttonStyle(.borderless)
            .disabled(!track.isPlayable)
            .frame(width: 24)
            .help("下载（品质 / 歌词 / 元数据）")
        }
        .opacity(track.isPlayable ? 1 : 0.58)
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .background(hovering ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .contextMenu {
            if track.isPlayable {
                MusicCardActions(label: "播放", icon: "play.fill", action: play,
                             url: track.url, download: openVariants)
            }
        }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
    }
}

/// 专辑封面：有动态封面时循环播放 HLS，否则显示高清静态图。
/// 专辑封面：有动态封面时循环播放 HLS，否则显示高清静态图。
/// 静态图用 Image(nsImage:) 渲染 → 跟随 SwiftUI 所有几何变换（包括页面切换动画）。
/// 动态图用 NSViewRepresentable → 只在页面稳定后挂上，避免它跳过过渡。
enum ArtworkVideoSource {
    enum SaveError: LocalizedError {
        case masterPlaylist, mediaPlaylist, ffmpegUnavailable, remux

        var errorDescription: String? {
            switch self {
            case .masterPlaylist: "无法从 Apple Music 获取可用的无声动态插图清单。"
            case .mediaPlaylist: "无法读取 Apple Music 提供的动态插图分段清单。"
            case .ffmpegUnavailable: "应用内的 FFmpeg 无法运行，请检查应用包是否完整。"
            case .remux: "FFmpeg 无法读完视频分段或写出 MP4。"
            }
        }
    }

    static func silentEditorialVariants(for source: URL) async throws -> [URL] {
        guard isEditorialURL(source) else { throw SaveError.masterPlaylist }
        let variants: [URL]
        do {
            variants = try await rankedVariants(for: source, silentEditorial: true)
        } catch {
            try Task.checkCancellation()
            throw SaveError.masterPlaylist
        }
        guard !variants.isEmpty else { throw SaveError.masterPlaylist }
        return variants
    }

    static func validatedEditorialStream(_ variant: URL) async throws -> URL {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: variant, timeoutInterval: 10))
        guard let actualURL = response.url, isEditorialURL(actualURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let manifest = String(data: data, encoding: .utf8), manifest.hasPrefix("#EXTM3U"),
              manifest.contains("#EXT-X-ENDLIST"), !manifest.contains("#EXT-X-KEY:"),
              !manifest.contains("#EXT-X-SESSION-KEY:"), !manifest.contains("#EXT-X-STREAM-INF:") else {
            throw SaveError.mediaPlaylist
        }
        return actualURL
    }

    private static func isEditorialURL(_ url: URL) -> Bool {
        url.scheme == "https" && url.host == "mvod.itunes.apple.com"
            && url.path.hasPrefix("/itunes-assets/") && url.pathExtension == "m3u8"
    }

    static func best(for source: URL) async throws -> URL {
        guard source.pathExtension.lowercased() == "m3u8" else { return source }
        return try await rankedVariants(for: source, silentEditorial: false).first ?? source
    }

    private static func rankedVariants(for source: URL, silentEditorial: Bool) async throws -> [URL] {
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: source, timeoutInterval: 10))
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let manifest = String(data: data, encoding: .utf8) else {
            throw URLError(.cannotDecodeContentData)
        }
        let lines = manifest.split(whereSeparator: \.isNewline)
        if silentEditorial {
            guard let url = response.url, isEditorialURL(url),
                  !manifest.contains("#EXT-X-SESSION-KEY:"),
                  !lines.contains(where: { $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") }) else {
                throw URLError(.cannotDecodeContentData)
            }
        }
        let variants = zip(lines, lines.dropFirst()).compactMap { metadata, path -> (URL, Int, Int)? in
            guard metadata.hasPrefix("#EXT-X-STREAM-INF:"), !path.hasPrefix("#"),
                  let url = URL(string: String(path), relativeTo: response.url ?? source)?.absoluteURL,
                  url.scheme == source.scheme
            else { return nil }
            if silentEditorial {
                guard isEditorialURL(url),
                      !metadata.contains("AUDIO="),
                      metadata.firstMatch(of: #/CODECS="(?:avc1|hvc1|hev1)\.[A-Za-z0-9.-]+"/#) != nil else { return nil }
            }
            let resolution = metadata.firstMatch(of: #/RESOLUTION=([0-9]+)x([0-9]+)/#)
            let pixels = (resolution.flatMap { Int($0.1) } ?? 0) * (resolution.flatMap { Int($0.2) } ?? 0)
            let bandwidth = metadata.firstMatch(of: #/[:,]BANDWIDTH=([0-9]+)/#).flatMap { Int($0.1) } ?? 0
            return (url, pixels, bandwidth)
        }
        var seen = Set<URL>()
        return variants.sorted { ($0.1, $0.2) > ($1.1, $1.2) }.map(\.0).filter { seen.insert($0).inserted }
    }
}

private struct AlbumArtworkView: View {
    @State private var resolvedVideo: (source: URL, playback: URL)?

    let id: String
    let artworkURL: URL?
    let motionURL: URL?
    let placeholder: String
    let reflectionWidth: CGFloat
    let trailingReflectionWidth: CGFloat
    let fillsHeader: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var videoURL: URL? {
        reduceMotion ? nil : motionURL
    }
    /// 手动加载的静态封面，用 Image(nsImage:) 渲染。
    /// 不用 AsyncImage：它的图挂在独立 CALayer 上，页面切换时只有边框动、图不动。
    @State private var staticImage: NSImage?

    let fallbackURL: URL?
    let isAlbum: Bool

    init(album: MusicAlbumDetail, tall: Bool = false, reflectionWidth: CGFloat = 0,
         trailingReflectionWidth: CGFloat = 0) {
        self.init(id: album.id, artworkURL: album.poster(tall: tall),
                  motionURL: album.motion(tall: tall), reflectionWidth: reflectionWidth,
                  trailingReflectionWidth: trailingReflectionWidth,
                  fallbackURL: album.stillArtworkURL ?? album.artworkURL, isAlbum: true, fillsHeader: tall)
    }

    init(id: String, artworkURL: URL?, motionURL: URL?, placeholder: String = "square.stack",
         reflectionWidth: CGFloat = 0, trailingReflectionWidth: CGFloat = 0,
         fallbackURL: URL? = nil, isAlbum: Bool = false, fillsHeader: Bool = false) {
        self.fillsHeader = fillsHeader
        self.fallbackURL = fallbackURL
        self.isAlbum = isAlbum
        self.id = id
        self.artworkURL = artworkURL
        self.motionURL = motionURL
        self.placeholder = placeholder
        self.reflectionWidth = reflectionWidth
        self.trailingReflectionWidth = trailingReflectionWidth
        // 命中缓存就直接用，切回页面不闪占位图。
        _staticImage = State(initialValue: artworkURL.flatMap { AlbumArtworkCache.image(for: $0) })
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if let staticImage {
                    let cover = Image(nsImage: staticImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                    cover
                    if reflectionWidth > 0 {
                        cover.scaleEffect(x: -1, y: 1, anchor: .leading)
                            .blur(radius: 28)
                            .mask { Rectangle().offset(x: -geometry.size.width) }
                            .allowsHitTesting(false)
                    }
                    if trailingReflectionWidth > 0 {
                        cover.scaleEffect(x: -1, y: 1, anchor: .trailing)
                            .blur(radius: 12)
                            .mask {
                                LinearGradient(stops: [
                                    .init(color: .black, location: 0.58),
                                    .init(color: .clear, location: 0.88)
                                ], startPoint: .top, endPoint: .bottom)
                                .offset(x: geometry.size.width)
                            }
                            .allowsHitTesting(false)
                    }
                } else {
                    Rectangle().fill(.quaternary)
                    Image(systemName: placeholder).foregroundStyle(.secondary)
                }

                if let videoURL, let resolvedVideo, resolvedVideo.source == videoURL {
                    if reflectionWidth > 0 {
                        PlaybackAnimatedArtwork(url: resolvedVideo.playback, playing: true,
                                                fadesIn: isAlbum, waitForFrame: isAlbum)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .scaleEffect(x: -1, y: 1, anchor: .leading)
                            .blur(radius: 28)
                            .mask { Rectangle().offset(x: -geometry.size.width) }
                            .allowsHitTesting(false)
                    }
                    if trailingReflectionWidth > 0 {
                        PlaybackAnimatedArtwork(url: resolvedVideo.playback, playing: true,
                                                fadesIn: isAlbum, waitForFrame: isAlbum)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                            .scaleEffect(x: -1, y: 1, anchor: .trailing)
                            .blur(radius: 12)
                            .mask {
                                LinearGradient(stops: [
                                    .init(color: .black, location: 0.58),
                                    .init(color: .clear, location: 0.88)
                                ], startPoint: .top, endPoint: .bottom)
                                    .offset(x: geometry.size.width)
                            }
                            .allowsHitTesting(false)
                    }
                    PlaybackAnimatedArtwork(url: resolvedVideo.playback, playing: true, fadesIn: isAlbum, waitForFrame: isAlbum)
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
        }
        .mask {
            RoundedRectangle(cornerRadius: fillsHeader || reflectionWidth > 0 ? 0 : 8)
                .padding(.leading, -reflectionWidth)
                .padding(.trailing, -trailingReflectionWidth)
        }
        .animation(AppMotion.page(reduceMotion: reduceMotion), value: id)
        .task(id: artworkURL) { await loadStaticArtwork() }
        .task(id: videoURL) {
            guard let videoURL else {
                resolvedVideo = nil
                return
            }
            let playback = (try? await ArtworkVideoSource.best(for: videoURL)) ?? videoURL
            guard !Task.isCancelled else { return }
            resolvedVideo = (videoURL, playback)
        }
    }

    private func loadStaticArtwork() async {
        guard let artworkURL else {
            staticImage = nil
            return
        }
        staticImage = AlbumArtworkCache.image(for: artworkURL)
            ?? fallbackURL.flatMap { AlbumArtworkCache.image(for: $0) }
        if staticImage == nil, let fallbackURL, fallbackURL != artworkURL {
            async let preferred = AlbumArtworkCache.load(artworkURL)
            let fallback = await AlbumArtworkCache.load(fallbackURL)
            guard !Task.isCancelled else { return }
            staticImage = fallback
            let poster = await preferred
            guard !Task.isCancelled else { return }
            staticImage = poster ?? fallback
            return
        }
        var image = await AlbumArtworkCache.load(artworkURL)
        if image == nil, !Task.isCancelled, let fallbackURL, fallbackURL != artworkURL {
            image = await AlbumArtworkCache.load(fallbackURL)
        }
        guard !Task.isCancelled else { return }
        staticImage = image
    }
}

/// 静态封面内存缓存：切回页面时立刻有图，不会先闪占位符。
@MainActor
enum AlbumArtworkCache {
    private final class PaletteEntry {
        let value: PlaybackArtworkPalette
        init(_ value: PlaybackArtworkPalette) { self.value = value }
    }

    private static let cache: NSCache<NSURL, NSImage> = {
        let cache = NSCache<NSURL, NSImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 96 * 1024 * 1024
        return cache
    }()
    private static let palettes: NSCache<NSURL, PaletteEntry> = {
        let cache = NSCache<NSURL, PaletteEntry>()
        cache.countLimit = 256
        return cache
    }()
    private static var requests: [URL: Task<NSImage?, Never>] = [:]

    static func image(for url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }
    static func store(_ image: NSImage, for url: URL) {
        let pixels = image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        cache.setObject(image, forKey: url as NSURL, cost: pixels * 4)
    }

    static func load(_ url: URL) async -> NSImage? {
        if let image = image(for: url) { return image }
        if let request = requests[url] { return await request.value }

        let request = Task { () -> NSImage? in
            defer { requests[url] = nil }
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = NSImage(data: data) else { return nil }
            store(image, for: url)
            return image
        }
        requests[url] = request
        return await request.value
    }

    static func cachedPalette(for url: URL) -> PlaybackArtworkPalette? {
        palettes.object(forKey: url as NSURL)?.value
    }

    static func palette(for url: URL) async -> PlaybackArtworkPalette? {
        if let cached = palettes.object(forKey: url as NSURL) { return cached.value }
        let source: NSImage?
        if let cached = image(for: url) {
            source = cached
        } else if let thumbnail = paletteThumbnail(for: url), let small = await load(thumbnail) {
            source = small
        } else {
            source = await load(url)
        }
        guard !Task.isCancelled, let source else { return nil }
        if let cached = cachedPalette(for: url) { return cached }
        let palette = PlaybackArtworkPalette(image: source, prefersBackground: true)
        palettes.countLimit = 100
        palettes.setObject(PaletteEntry(palette), forKey: url as NSURL)
        return palette
    }
    private static func paletteThumbnail(for url: URL) -> URL? {
        guard let host = url.host, host.hasSuffix(".mzstatic.com"),
              let size = url.lastPathComponent.prefixMatch(of: #/([0-9]+)x([0-9]+)/#),
              let width = Int(size.1), let height = Int(size.2), max(width, height) > 96,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let scale = 96.0 / Double(max(width, height))
        let suffix = url.lastPathComponent[size.range.upperBound...]
        let filename = "\(max(1, Int(Double(width) * scale)))x\(max(1, Int(Double(height) * scale)))\(suffix)"
        components.path = url.deletingLastPathComponent().path + "/" + filename
        return components.url
    }

}

private struct ArtistBanner: View {
    let poster: URL?
    let fallbackPoster: URL?
    let video: URL?
    let mirrorSides: Bool
    let leadingExtension: CGFloat
    let trailingExtension: CGFloat
    let onVideoPalette: (URL, PlaybackArtworkPalette) -> Void

    private static let frameContext = CIContext()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player: AVPlayer?
    @State private var hasVideoFrame = false

    private func bannerImage(_ image: Image, size: CGSize) -> some View {
        image.resizable().scaledToFill().frame(width: size.width, height: size.height).clipped()
    }

    @ViewBuilder
    private func bannerArtwork(_ url: URL, size: CGSize) -> some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                bannerImage(image, size: size)
            } else {
                Color.clear
            }
        }
    }

    private func bannerMedia(size: CGSize) -> some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let poster, let cached = AlbumArtworkCache.image(for: poster) {
                bannerImage(Image(nsImage: cached), size: size)
            } else if let poster {
                AsyncImage(url: poster) { phase in
                    if let image = phase.image {
                        bannerImage(image, size: size)
                    } else if case .failure = phase, let fallbackPoster {
                        bannerArtwork(fallbackPoster, size: size)
                    } else {
                        Color.clear
                    }
                }
            } else if let fallbackPoster {
                bannerArtwork(fallbackPoster, size: size)
            } else {
                Color.clear
            }
            if let player, !reduceMotion {
                AnimatedArtworkPlayer(player: player, onReady: {
                    guard self.player === player else { return }
                    withAnimation(.easeInOut(duration: 0.24)) { hasVideoFrame = true }
                })
                .id(ObjectIdentifier(player))
                .opacity(hasVideoFrame ? 1 : 0.001)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    private func mirroredVideo(size: CGSize) -> some View {
        Group {
            if let player, !reduceMotion {
                AnimatedArtworkPlayer(player: player)
                    .scaleEffect(x: -1, y: 1)
                    .blur(radius: 12)
            } else {
                bannerMedia(size: size).scaleEffect(x: -1, y: 1).blur(radius: 12)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }

    var body: some View {
        GeometryReader { geometry in
            let left = mirrorSides ? leadingExtension : 0
            let right = mirrorSides ? trailingExtension : 0
            let size = CGSize(width: max(1, geometry.size.width - left - right),
                              height: geometry.size.height)
            ZStack(alignment: .leading) {
                if left > 0 {
                    mirroredVideo(size: size).offset(x: -size.width)
                }
                if right > 0 {
                    mirroredVideo(size: size).offset(x: size.width)
                }
                bannerMedia(size: size)
            }
            .offset(x: left)
        }
        .clipped()
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: reduceMotion ? nil : video) {
            guard !reduceMotion, let video else { return }
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            let item = AVPlayerItem(url: video)
            let frameOutput = AVPlayerItemVideoOutput(pixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            item.add(frameOutput)
            let videoPlayer = AVPlayer(playerItem: item)
            videoPlayer.isMuted = true
            videoPlayer.actionAtItemEnd = .none
            hasVideoFrame = false
            player = videoPlayer
            defer {
                videoPlayer.pause()
                if player === videoPlayer {
                    player = nil
                    hasVideoFrame = false
                }
            }
            let playbackEnded = NotificationCenter.default.notifications(named: .AVPlayerItemDidPlayToEndTime, object: item)
            videoPlayer.playImmediately(atRate: 1)
            let paletteTask = Task {
                while !Task.isCancelled, !hasVideoFrame {
                    try? await Task.sleep(for: .milliseconds(33))
                }
                let deadline = ContinuousClock.now + .milliseconds(500)
                while !Task.isCancelled, ContinuousClock.now < deadline {
                    if let buffer = frameOutput.copyPixelBuffer(forItemTime: videoPlayer.currentTime(),
                                                                itemTimeForDisplay: nil) {
                        let frame = CIImage(cvPixelBuffer: buffer)
                        let scale = 48 / max(frame.extent.width, frame.extent.height)
                        let thumbnail = frame.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                        if let image = Self.frameContext.createCGImage(thumbnail, from: thumbnail.extent) {
                            let palette = PlaybackArtworkPalette(
                                image: NSImage(cgImage: image, size: .zero), prefersBackground: true)
                            onVideoPalette(video, palette)
                            return
                        }
                    }
                    try? await Task.sleep(for: .milliseconds(33))
                }
            }
            defer { paletteTask.cancel() }
            for await _ in playbackEnded {
                guard !Task.isCancelled else { return }
                await videoPlayer.seek(to: .zero)
                if !Task.isCancelled { videoPlayer.playImmediately(atRate: 1) }
            }
        }
    }
}

private struct ArtistLogoTitle: View {
    let name: String
    let url: URL?
    let alternateURL: URL?
    let scale: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220 * scale, maxHeight: 72 * scale, alignment: .center)
                    .transition(.opacity)
            } else {
                Text(name).font(.largeTitle.bold()).lineLimit(2)
                    .transition(.opacity)
            }
        }
        .frame(minHeight: url == nil ? 0 : 72 * scale)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .task(id: url) {
            image = nil
            guard let url else { return }
            let loaded = await Self.loadLogo(url, fallback: alternateURL)
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                image = loaded
            }
        }
    }

    nonisolated static func loadLogo(_ url: URL, fallback: URL?) async -> NSImage? {
        if let image = await loadLogo(url) { return image }
        guard !Task.isCancelled, let fallback, fallback != url else { return nil }
        return await loadLogo(fallback)
    }

    private nonisolated static func loadLogo(_ url: URL) async -> NSImage? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let original = NSImage(data: data),
              let image = original.cgImage(forProposedRect: nil, context: nil, hints: nil)
        else { return nil }

        let width = image.width
        let height = image.height
        guard width > 1, height > 1, width <= 1024, height <= 1024 else { return original }
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let canvas = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: width * 4, space: colorSpace,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = canvas.data?.assumingMemoryBound(to: UInt8.self)
        else { return original }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        func isBackground(_ pixel: Int) -> Bool {
            let index = pixel * 4
            return pixels[index + 3] == 255 && pixels[index] >= 246
                && pixels[index + 1] >= 246 && pixels[index + 2] >= 246
        }

        let corners = [0, width - 1, (height - 1) * width, width * height - 1]
        guard corners.allSatisfy(isBackground) else { return original }
        var queue: [Int] = []
        func clear(_ pixel: Int) {
            guard isBackground(pixel) else { return }
            let index = pixel * 4
            for channel in 0..<4 { pixels[index + channel] = 0 }
            queue.append(pixel)
        }

        for column in 0..<width {
            clear(column)
            clear((height - 1) * width + column)
        }
        for row in 0..<height {
            clear(row * width)
            clear(row * width + width - 1)
        }

        var next = 0
        while next < queue.count {
            let pixel = queue[next]
            next += 1
            if pixel % width > 0 { clear(pixel - 1) }
            if pixel % width < width - 1 { clear(pixel + 1) }
            if pixel >= width { clear(pixel - width) }
            if pixel < (height - 1) * width { clear(pixel + width) }
        }
        guard queue.count < width * height, let transparent = canvas.makeImage() else { return nil }
        return NSImage(cgImage: transparent, size: original.size)
    }
}

private struct AnimatedArtworkPlayer: NSViewRepresentable {
    let player: AVPlayer
    var onReady: (@MainActor @Sendable () -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = PlayerLayerView()
        view.wantsLayer = true
        let layer = view.layer as? AVPlayerLayer
        layer?.player = player
        // AVPlayerLayer 用 videoGravity 控制缩放；.resizeAspectFill 填满不留黑边。
        layer?.videoGravity = .resizeAspectFill
        layer?.masksToBounds = true
        if let layer, let onReady {
            view.displayObservation = layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { layer, _ in
                guard layer.isReadyForDisplay else { return }
                DispatchQueue.main.async { onReady() }
            }
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        let layer = view.layer as? AVPlayerLayer
        layer?.player = player
        layer?.videoGravity = .resizeAspectFill
        layer?.masksToBounds = true
    }

    private final class PlayerLayerView: NSView {
        var displayObservation: NSKeyValueObservation?
        override func makeBackingLayer() -> CALayer {
            let layer = AVPlayerLayer()
            layer.videoGravity = .resizeAspectFill
            layer.masksToBounds = true
            return layer
        }
    }
}

/// 正在播放指示：三根高度交替起伏的竖条。
private struct NowPlayingBars: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tall = false

    private let shortHeights: [CGFloat] = [5, 11, 7]
    private let tallHeights: [CGFloat] = [12, 5, 11]

    var body: some View {
        let heights = tall ? tallHeights : shortHeights
        HStack(alignment: .center, spacing: 2) {
            ForEach(Array(heights.enumerated()), id: \.offset) { _, height in
                Capsule()
                    .fill(Color.accentColor)
                    .frame(width: 3, height: height)
            }
        }
        .frame(width: 24, height: 16)
        .task(id: reduceMotion) {
            guard !reduceMotion else {
                tall = false
                return
            }
            while !Task.isCancelled {
                withAnimation(.easeInOut(duration: 0.5)) { tall.toggle() }
                do { try await Task.sleep(for: .milliseconds(500)) }
                catch { break }
            }
        }
        .accessibilityLabel("正在播放")
    }
}

/// 品牌 logo 按钮内容：用矢量 logo 代替文字，保持按钮为浅色描边样式。
private struct BrandLogoButtonLabel: View {
    let asset: String
    let title: String
    /// 按钮上显示的文字；logo 在前，文字在后。
    var text: String
    /// 侧栏 logo 是 20×20 方形，按钮里按 14pt 呈现。
    var side: CGFloat = 14

    var body: some View {
        HStack(spacing: 5) {
            Image(asset)
                .resizable()
                .scaledToFit()
                .frame(width: side, height: side)
            Text(text)
        }
        .accessibilityLabel(title)
        .help(title)
    }
}

private struct DetectedQualityLabel: View {
    let result: String?

    var body: some View {
        if let result {
            VStack(alignment: .trailing, spacing: 1) {
                ForEach(result.split(separator: "\n"), id: \.self) { line in
                    Text(String(line))
                        .multilineTextAlignment(.trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }
}

private struct CollectionActionSurface: ViewModifier {
    let tint: Color?
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @ViewBuilder func body(content: Content) -> some View {
        let activeTint = isEnabled ? tint : nil
        if #available(macOS 26.0, *), !reduceTransparency {
            content
                .foregroundStyle(activeTint == nil ? Color.primary : Color.white)
                .glassEffect(.regular.tint(activeTint).interactive(isEnabled), in: Capsule())
        } else {
            content
                .foregroundStyle(activeTint == nil ? Color.primary : Color.white)
                .background(activeTint ?? Color.primary.opacity(0.09), in: Capsule())
        }
    }
}

/// 音质 logo。当前先用内置英文素材，等中文/官方素材到位后替换即可。
private struct QualityBadgeIcon: View {
    let badge: QualityBadge
    /// 目标渲染高度；素材 viewBox 高 15，按此高度等比缩放。
    var height: CGFloat = 15
    var symbolOnly = false

    var body: some View {
        Image(symbolOnly ? badge.symbolAsset : badge.asset)
            .resizable()
            .scaledToFit()
            .frame(height: height)
            .foregroundStyle(.secondary)
            .accessibilityLabel(badge.title)
            .help(badge.title)
    }
}

/// 搜索结果的封面播放按钮：鼠标悬停浮出灰色遮罩与播放键，点击即解析播放。
/// 解析期间遮罩常显，并叠一圈进度环与百分比，让等待可见。
private struct MusicArtworkTile: View {
    let url: URL?
    var stage: MusicPlaybackStage?
    var play: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let side: CGFloat = 34

    private var busy: Bool { stage != nil }

    var body: some View {
        AsyncImage(url: url) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "music.note").foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: side, height: side)
        .overlay {
            ZStack {
                Color.black.opacity(busy ? 0.55 : (hovering ? 0.45 : 0))
                if let stage {
                    stageIndicator(stage)
                } else if hovering {
                    Image(systemName: "play.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 5))
        .contentShape(RoundedRectangle(cornerRadius: 5))
        .onHover { hovering = $0 && !busy }
        .onTapGesture(perform: play)
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
        .help(stage?.summary ?? "播放这首歌曲")
        .accessibilityLabel(stage?.summary ?? "播放这首歌曲")
        .accessibilityAddTraits(.isButton)
    }

    /// 有百分比就画环形进度，否则画不确定转圈。
    @ViewBuilder private func stageIndicator(_ stage: MusicPlaybackStage) -> some View {
        if let percent = stage.percent {
            ZStack {
                Circle().strokeBorder(.white.opacity(0.28), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: CGFloat(min(max(percent, 0), 100)) / 100)
                    .stroke(.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(percent)")
                    .font(.system(size: 8, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }
            .frame(width: 22, height: 22)
        } else {
            ProgressView().controlSize(.mini).tint(.white)
        }
    }
}

/// 音质标签。Apple Music 的 audioTraits 同一条目可能同时带 hi-res 与 lossless，
/// 展示时按信息量从高到低去重。
enum QualityBadge: String, CaseIterable {
    case hiRes, lossless, atmos

    var asset: String {
        switch self {
        case .hiRes: "QualityHiRes"
        case .lossless: "QualityLossless"
        case .atmos: "QualityDolbyAtmos"
        }
    }

    var symbolAsset: String {
        switch self {
        case .hiRes, .lossless: "SidebarLossless"
        case .atmos: "SidebarAtmos"
        }
    }

    var title: String {
        switch self {
        case .hiRes: "高解析度无损"
        case .lossless: "无损"
        case .atmos: "杜比全景声"
        }
    }

}

extension AppleMusicDownloadView {
    func qualityBadges(for traits: [String]) -> [QualityBadge] {
        let lowered = traits.map { $0.lowercased() }
        func has(_ needles: [String]) -> Bool { lowered.contains { trait in needles.contains { trait.contains($0) } } }
        var badges: [QualityBadge] = []
        if has(["hi-res", "hires", "hi_res"]) { badges.append(.hiRes) }
        else if has(["lossless"]) { badges.append(.lossless) }
        if has(["atmos", "spatial"]) { badges.append(.atmos) }
        return badges
    }

    func preferredQuality(for traits: [String]) -> String {
        let lowered = traits.map { $0.lowercased() }
        if lowered.contains(where: { $0.contains("atmos") || $0.contains("spatial") }) { return "atmos" }
        return "alac"
    }
}
