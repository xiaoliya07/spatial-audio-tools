import AVFoundation
import AppKit
import Combine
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
    let trackName: String?
    let collectionName: String?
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
    var durationMilliseconds: Int? = nil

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
    let genre: String?
    let releaseDate: String?
    let copyright: String?
    /// 专辑是否带 Explicit 标记（Apple 的 contentRating == "explicit"）。
    let isExplicit: Bool
    let audioTraits: [String]
    var tracks: [Track]

    /// 其他版本（views=other-versions 返回的数据）。
    var otherVersions: [OtherVersion] = []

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
            animatedVideoURL: nil,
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
}

struct ArtistProfile: Identifiable {
    let id: String
    let name: String
    let artworkURL: URL?
    let genre: String?
    /// 代表作：热门歌曲。
    let topSongs: [MusicSearchResult]
    /// 精选专辑（views=featured-albums），网页版置顶的「代表作」区。
    let featuredAlbums: [MusicSearchResult]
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
        case let .artist(r): "artist-\(r.id)"
        case let .playlist(r): "playlist-\(r.id)"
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
        case aac = "AAC"
        case lyricsPlain = "LRC 歌词"
        case lyricsLine = "TTML 逐句歌词"
        case lyricsWord = "TTML 逐字歌词"
        case animated = "动态插图"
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
    /// 具体品质档位描述，如「AAC · 128 Kbps · 下混」，显示在任务列表里。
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

    /// 详情请求代次：每次清空层级或发起新搜索都自增。
    /// 异步请求返回时若代次已变，说明用户已经离开该页面，丢弃结果，
    /// 否则会把刚清空的详情又写回来，表现为「搜索后仍停在原页面」。
    private var detailGeneration = 0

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
    private var probingQuality: Set<String> = []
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
        guard let bundledResources else { return nil }
        let url = bundledResources.appendingPathComponent("ffmpeg")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    func refresh() {
        loginCached = FileManager.default.fileExists(atPath: wrapperData.appendingPathComponent("token_cache.json").path)
            || !(configValue("authorization-token") ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ffmpegAvailable = bundledFFmpeg != nil
        wrapperRunning = false
        Task {
            var request = URLRequest(url: wrapperAddress, timeoutInterval: 2)
            request.httpMethod = "GET"
            do {
                let (_, response) = try await URLSession.shared.data(for: request)
                wrapperRunning = (response as? HTTPURLResponse).map { $0.statusCode < 500 } ?? false
            } catch { wrapperRunning = false }
        }
        if coreURL == nil { statusMessage = "未找到 amdl 核心" }
        else { statusMessage = wrapperRunning ? "wrapper-lite 已连接" : loginCached ? "已登录，可启动 wrapper-lite" : "需要登录 Apple Music" }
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
            else { if quality == "atmos" { args.append("--atmos") }; if quality == "aac" { args.append("--aac") }; args.append(value) }
            let job = MusicDownloadJob(title: value, artist: nil, artworkURL: nil, kind: kind)
            jobs.insert(job, at: 0)
            return (binary, args, search, job.id)
        }
        pendingCommands.append(contentsOf: commands)
        updateQueuedCount()
        runNext()
    }

    var topResults: [MusicSearchHit] {
        let featuredArtist = searchResults.first { $0.section == .artists }
        let songs = searchResults.filter { $0.section == .songs }
        let otherResults = searchResults.filter { $0.section != .artists && $0.section != .songs }
        let ordered = [featuredArtist].compactMap { $0 } + songs + otherResults
        return Array(ordered.prefix(16))
    }

    /// 清空搜索框时复位搜索状态，让页面回到浏览分类。
    func resetSearchState() {
        searchGeneration &+= 1
        lastSearchedTerm = ""
        searchError = nil
        isSearching = false
        searchResults = []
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
                ? "登录状态已存在，但没有找到 Apple Music Catalog token。请重新启动 wrapper-lite 后重试。"
                : "请先登录 Apple Music，登录后会自动保存登录 token。"
            return
        }

        isSearching = true
        let storefront = configValue("storefront") ?? "us"
        // 连续搜索时只认最后一次，避免先发后到的旧结果覆盖新结果。
        Task {
            defer {
                if generation == searchGeneration { isSearching = false }
            }
            if let hits = await fetchCombinedSearch(term: term, storefront: storefront, token: token) {
                guard generation == searchGeneration else { return }
                searchResults = hits
                return
            }
            // 回退：iTunes search 只给单一类型，按当前选择取一种。
            let legacy = await fetchLegacySearch(term: term)
            guard generation == searchGeneration else { return }
            if let legacy {
                searchResults = legacy
            } else {
                searchError = "搜索失败，请稍后重试"
            }
        }
    }

    private func fetchCombinedSearch(term: String, storefront: String, token: String) async -> [MusicSearchHit]? {
        // 一次取全所有分区，前端按 Section 分组成横向滑动行。
        let types = "artists,albums,songs,playlists,music-videos"
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "types", value: types),
            URLQueryItem(name: "limit", value: "25"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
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

        return hits.isEmpty ? nil : hits
    }

    private func fetchLegacySearch(term: String) async -> [MusicSearchHit]? {
        let entity = searchMode == "artist" ? "musicArtist" : searchMode == "album" ? "album" : "song"
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: entity),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "limit", value: "40"),
            URLQueryItem(name: "country", value: "us"),
        ]
        guard let url = components.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let decoded = try? JSONDecoder().decode(MusicSearchResponse.self, from: data) else { return nil }
        let hits = decoded.results.map { result -> MusicSearchHit in
            if result.trackId != nil { return .song(result) }
            if result.collectionId != nil { return .album(result) }
            return .artist(result)
        }
        return hits.isEmpty ? nil : hits
    }

    /// Apple Music 的封面模板是 `{w}x{h}bb.jpg`，替换成具体尺寸。
    /// 批量查询曲目的专辑 / 艺人 id。
    /// 播放列表的 tracks 关系不返回子关系，只能单独查 songs 端点。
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

            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = root["data"] as? [[String: Any]] else { continue }

            for entry in entries {
                guard let trackID = entry["id"] as? String else { continue }
                result[trackID] = (album: relationshipID(entry, "albums"),
                                   artists: artistCredits(entry))
            }
        }
        return result
    }

    private func artistCredits(_ entry: [String: Any]) -> [MusicArtistCredit] {
        let relationships = entry["relationships"] as? [String: Any]
        let relation = relationships?["artists"] as? [String: Any]
        let artists = relation?["data"] as? [[String: Any]] ?? []
        var seen = Set<String>()
        return artists.compactMap { artist in
            let attributes = artist["attributes"] as? [String: Any]
            guard let id = artist["id"] as? String, !id.isEmpty,
                  seen.insert(id).inserted else { return nil }
            let entryAttributes = entry["attributes"] as? [String: Any]
            let name = attributes?["name"] as? String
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
    func openAlbum(collectionID: String, fallbackName: String, fallbackArtist: String?, artworkURL: URL?) {
        // 只有当前没有打开任何专辑时才显示整页加载态；
        // 从「其他版本」跳转时保留旧内容，等新数据到达后平滑替换，避免闪白。
        let isSwitching = openedAlbum != nil
        // 详情层级互斥：从播放列表点进专辑时清掉列表，否则两者同时存在，
        // 路由会优先渲染播放列表，看起来像「专辑点不动」，返回也会退错层。
        openedPlaylist = nil
        openedCategory = nil
        if !isSwitching {
            pushDetail(DetailSnapshot(level: .album, album: nil))
            isLoadingAlbum = true
        }
        albumError = nil
        let storefront = configValue("storefront") ?? "us"
        // 记录发起时的代次，await 回来后校验是否已过期。
        let generation = detailGeneration

        Task {
            defer { isLoadingAlbum = false }

            // 主请求：不带 views，最快返回曲目列表并立即渲染。
            if let token = catalogToken(),
               let detail = await fetchAlbumViaAPI(collectionID: collectionID, storefront: storefront, token: token) {
                guard generation == detailGeneration else { return }
                openedAlbum = detail
                refreshTopSnapshot()
            } else if let detail = await fetchAlbumViaLookup(collectionID: collectionID,
                                                             name: fallbackName,
                                                             artist: fallbackArtist,
                                                             artworkURL: artworkURL) {
                guard generation == detailGeneration else { return }
                openedAlbum = detail
                refreshTopSnapshot()
            } else {
                guard generation == detailGeneration else { return }
                albumError = "无法加载专辑曲目，请稍后重试"
                return
            }

            // 其他版本是慢接口（实测 4 秒），主数据就绪后异步补充，不阻塞渲染。
            guard generation == detailGeneration else { return }
            if let token = catalogToken(),
               let versions = await fetchOtherVersions(collectionID: collectionID, storefront: storefront, token: token) {
                guard generation == detailGeneration else { return }
                openedAlbum?.otherVersions = versions
            }

            // 热门标记来自网页版专辑页 HTML，异步补充到曲目。
            guard generation == detailGeneration else { return }
            if let popularity = await fetchPopularity(collectionID: collectionID),
               var album = openedAlbum {
                for index in album.tracks.indices {
                    album.tracks[index].isPopular = popularity[album.tracks[index].id] ?? false
                }
                openedAlbum = album
            }
        }
    }

    func closeAlbum() {
        openedAlbum = nil
        albumError = nil
    }

    // MARK: - 分类页

    /// 进入分类页：优先抓 curator 页面复刻编辑推荐分区，失败再回退 genre 排行榜。
    func openCategory(_ category: BrowseCategory) {
        openedCategory = category
        openedArtist = nil
        openedAlbum = nil
        openedPlaylist = nil
        pushDetail(DetailSnapshot(level: .category, category: category))
        reloadCategory(category)
    }

    func reloadCategory(_ category: BrowseCategory) {
        categoryRequest?.cancel()
        categoryError = nil
        categoryAlbums = []
        categorySections = []
        isLoadingCategory = true

        let storefront = configValue("storefront") ?? "us"
        // 与其它详情页一致：捕获代次，过期结果直接丢弃。
        let generation = detailGeneration
        categoryRequest = Task {
            defer {
                if !Task.isCancelled, generation == detailGeneration, openedCategory == category {
                    isLoadingCategory = false
                }
            }

            // 1) curator 页面：分区内容，不需要 token。
            if !category.curatorURL.isEmpty,
               let sections = await CuratorScraper.fetch(pageURL: category.curatorURL) {
                guard !Task.isCancelled, generation == detailGeneration, openedCategory == category else { return }
                categorySections = sections
                return
            }

            // 2) 回退：genre 排行榜 / 关键词搜索，需要 token。
            guard let token = catalogToken() else {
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
        pushDetail(DetailSnapshot(level: .artist, artist: nil))
        artistError = nil
        isLoadingArtist = true

        let storefront = configValue("storefront") ?? "us"
        let generation = detailGeneration
        Task {
            defer { if generation == detailGeneration { isLoadingArtist = false } }
            guard let token = catalogToken() else {
                if generation == detailGeneration {
                    artistError = "需要先登录 Apple Music 才能查看艺人。"
                }
                return
            }
            if let profile = await fetchArtistProfile(artistID: artistID, storefront: storefront, token: token, generation: generation) {
                guard generation == detailGeneration else { return }
                openedArtist = profile
                refreshTopSnapshot()
            } else if generation == detailGeneration, openedArtist != nil {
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

        let storefront = configValue("storefront") ?? "us"
        let generation = detailGeneration
        Task {
            defer { isLoadingPlaylist = false }
            guard let token = catalogToken() else {
                if generation == detailGeneration {
                    playlistError = "需要先登录 Apple Music 才能查看播放列表。"
                }
                return
            }
            if let detail = await fetchPlaylist(id: id, storefront: storefront, token: token) {
                guard generation == detailGeneration else { return }
                openedPlaylist = detail
                refreshTopSnapshot()
            } else if generation == detailGeneration {
                playlistError = "播放列表加载失败，请稍后重试。"
            }
        }
    }

    func closePlaylist() {
        openedPlaylist = nil
        playlistError = nil
    }

    /// 拉取播放列表：include=tracks 一次带回全部曲目（最多 100 首）。
    private func fetchPlaylist(id: String, storefront: String, token: String) async -> PlaylistDetail? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/playlists/\(id)")!
        components.queryItems = [
            // 曲目需要带上专辑与艺人关系，才能做「点专辑 / 点艺人」跳转。
            URLQueryItem(name: "include", value: "tracks,albums,artists"),
            URLQueryItem(name: "limit[tracks]", value: "100"),
            URLQueryItem(name: "l", value: "en-US"),
        ]
        var request = URLRequest(url: components.url!, timeoutInterval: 25)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let entry = entries.first else { return nil }

        let attributes = entry["attributes"] as? [String: Any] ?? [:]
        let name = attributes["name"] as? String ?? "播放列表"
        let curator = attributes["curatorName"] as? String
        let artwork = artworkTemplate(attributes["artwork"], size: 600).flatMap { URL(string: $0) }
        let notes = (attributes["description"] as? [String: Any])?["standard"] as? String

        var tracks: [MusicSearchResult] = []
        if let relationships = entry["relationships"] as? [String: Any],
           let trackRel = relationships["tracks"] as? [String: Any],
           let trackEntries = trackRel["data"] as? [[String: Any]] {
            for track in trackEntries {
                guard let a = track["attributes"] as? [String: Any],
                      let trackName = a["name"] as? String else { continue }
                tracks.append(MusicSearchResult(
                    trackId: Int(track["id"] as? String ?? ""),
                    collectionId: nil,
                    trackName: trackName,
                    collectionName: a["albumName"] as? String,
                    artistName: a["artistName"] as? String,
                    artworkUrl100: artworkTemplate(a["artwork"], size: 100),
                    trackViewUrl: a["url"] as? String,
                    collectionViewUrl: nil,
                    kind: "song",
                    primaryGenreName: (a["genreNames"] as? [String])?.first,
                    audioTraits: (a["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                    isExplicit: (a["contentRating"] as? String)?.lowercased() == "explicit",
                    artistCredits: artistCredits(track),
                    albumID: relationshipID(track, "albums"),
                    durationMilliseconds: a["durationInMillis"] as? Int
                ))
            }
        }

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

        return PlaylistDetail(id: id, name: name, curator: curator,
                              artworkURL: artwork, description: notes, tracks: tracks)
    }

    /// 详情页的返回按钮统一走这里：优先退回上一级，而不是直接跳回分类墙。
    /// 清空全部详情层级，回到列表根。
    /// 切换到下载 / 设置页时调用，避免下次进搜索页直接落在旧详情里。
    func clearDetailStack() {
        detectBestQuality = false
        categoryRequest?.cancel()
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
        // 恢复后不再处于加载态。
        isLoadingAlbum = false
        isLoadingArtist = false
        isLoadingPlaylist = false
        isLoadingCategory = false
        if let category = snapshot.category { reloadCategory(category) }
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

    /// 压入一层详情快照；同一层连续进入不重复压栈。
    private func pushDetail(_ snapshot: DetailSnapshot) {
        detectBestQuality = false
        if detailStack.last?.level != snapshot.level {
            detailStack.append(snapshot)
        }
    } /// 按 genre 拉排行榜专辑：比关键词搜索精确，是分类页的首选数据源。
    private func fetchGenreCharts(genreID: String, storefront: String, token: String) async -> [MusicSearchResult]? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/charts")!
        components.queryItems = [
            URLQueryItem(name: "types", value: "albums"),
            URLQueryItem(name: "genre", value: genreID),
            URLQueryItem(name: "limit", value: "24"),
            URLQueryItem(name: "l", value: "en-US"),
        ]
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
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
        var request = URLRequest(url: components.url!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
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

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let entry = entries.first else { return nil }

        let attributes = entry["attributes"] as? [String: Any] ?? [:]
        let name = attributes["name"] as? String ?? "未知艺人"
        let artwork = artworkTemplate(attributes["artwork"], size: 600).flatMap { URL(string: $0) }
        let genre = (attributes["genreNames"] as? [String])?.first
        let entryViews = entry["views"] as? [String: Any] ?? [:]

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
        async let webMedia = video == nil || poster == nil || logo == nil
            ? fetchArtistHeaderMedia(artistID: artistID, storefront: storefront) : nil


        let fallbackMedia = await webMedia
        let headerMedia = ArtistHeaderMedia(
            portrait: fallbackMedia?.portrait ?? artwork,
            banner: poster ?? fallbackMedia?.banner,
            video: video ?? fallbackMedia?.video,
            logo: fallbackMedia?.logo ?? logo,
            alternateLogo: originalLogo
        )
        guard generation == detailGeneration else { return nil }
        openedArtist = ArtistProfile(id: artistID, name: name, artworkURL: artwork, genre: genre,
                                     topSongs: [], featuredAlbums: [], albums: [], singlesAndEPs: [],
                                     liveAlbums: [], compilations: [], playlists: [], appearsOn: [],
                                     headerMedia: headerMedia)
        refreshTopSnapshot()

        let addedSongs = await fetchArtistPages(next: (entryViews["top-songs"] as? [String: Any])?["next"] as? String, request: request)
        let addedAlbums = await fetchArtistPages(next: (entryViews["full-albums"] as? [String: Any])?["next"] as? String, request: request)
        let addedSingles = await fetchArtistPages(next: (entryViews["singles"] as? [String: Any])?["next"] as? String, request: request)
        let catalogAlbums = await fetchAllArtistAlbums(artistID: artistID, storefront: storefront, token: token)

        func viewData(_ key: String) -> [[String: Any]] {
            (entryViews[key] as? [String: Any])?["data"] as? [[String: Any]] ?? []
        }

        // 热门歌曲
        var topSongs: [MusicSearchResult] = []
        var seenSongs = Set<String>()
        for song in viewData("top-songs") + (addedSongs) {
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
                releaseYear: (songAttributes["releaseDate"] as? String).flatMap { date in
                    date.count >= 4 ? String(date.prefix(4)) : nil
                }
            ))
        }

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
                    isExplicit: (a["contentRating"] as? String)?.lowercased() == "explicit"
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
                    collectionName: listName,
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

        let extraAlbums = addedAlbums
        let fullAlbumEntries = viewData("full-albums") + extraAlbums
        let fullAlbums = newestFirst(albumItems("full-albums", extra: extraAlbums), fullAlbumEntries)

        // EP 与单曲：views=singles 只给 10 条且不含 EP，需要从全量专辑里按名称补。
        // Apple 把 EP 标成 isSingle=false，名称后缀是唯一可靠依据。
        var singleEP: [MusicSearchResult] = []
        var seen = Set<String>()
        func addSingleEP(_ items: [MusicSearchResult]) {
            for item in items where !seen.contains(item.id) {
                seen.insert(item.id)
                singleEP.append(item)
            }
        }
        let extraSingles = addedSingles
        let allAlbums = catalogAlbums
        addSingleEP(albumItems("singles", extra: extraSingles))
        if let allAlbums {
            let epItems = allAlbums.compactMap { entry -> MusicSearchResult? in
                guard let a = entry["attributes"] as? [String: Any],
                      let albumName = a["name"] as? String else { return nil }
                // 只收名称明确标为 Single / EP 的条目。
                guard albumName.contains(" - Single") || albumName.contains(" - EP") else { return nil }
                return MusicSearchResult(
                    trackId: nil,
                    collectionId: Int(entry["id"] as? String ?? ""),
                    trackName: nil,
                    collectionName: albumName,
                    artistName: a["artistName"] as? String,
                    artworkUrl100: artworkTemplate(a["artwork"], size: 300),
                    trackViewUrl: nil,
                    collectionViewUrl: a["url"] as? String,
                    kind: "album",
                    primaryGenreName: (a["genreNames"] as? [String])?.first,
                    audioTraits: (a["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
                    isExplicit: (a["contentRating"] as? String)?.lowercased() == "explicit"
                )
            }
            addSingleEP(epItems)
        }
        let singlesAndEPs = newestFirst(singleEP, viewData("singles") + extraSingles + (allAlbums ?? []))

        let liveAlbums = albumItems("live-albums")
        let compilations = albumItems("compilation-albums")
        let featuredAlbums = albumItems("featured-albums")
        let playlists = playlistItems()
        let appearsOn = albumItems("appears-on-albums")

        return ArtistProfile(
            id: artistID, name: name, artworkURL: artwork, genre: genre,
            topSongs: topSongs,
            featuredAlbums: featuredAlbums,
            albums: fullAlbums,
            singlesAndEPs: singlesAndEPs,
            liveAlbums: liveAlbums,
            compilations: compilations,
            playlists: playlists,
            appearsOn: appearsOn,
            headerMedia: headerMedia
        )
    }

    private func fetchArtistHeaderMedia(artistID: String, storefront: String) async -> ArtistHeaderMedia? {
        // The public artist page supplies the editorial artwork and logo used by Apple Music on the web.
        let url = URL(string: "https://music.apple.com")!
            .appendingPathComponent(storefront).appendingPathComponent("artist").appendingPathComponent(artistID)
        let request = URLRequest(url: url, timeoutInterval: 8)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8),
              let script = html.range(of: #"id="serialized-server-data">"#),
              let end = html.range(of: "</script>", range: script.upperBound..<html.endIndex),
              let root = try? JSONSerialization.jsonObject(with: Data(html[script.upperBound..<end.lowerBound].utf8)) as? [String: Any],
              let pages = root["data"] as? [[String: Any]] else { return nil }

        let sections = pages.flatMap { ($0["data"] as? [String: Any])?["sections"] as? [[String: Any]] ?? [] }
        guard let header = sections.lazy.compactMap({ $0["items"] as? [[String: Any]] })
            .joined().first(where: { $0["id"] as? String == artistID && $0.keys.contains("circleArtwork") })
        else { return nil }

        let portrait = header["circleArtwork"] as? [String: Any]
        let wide = header["wideArtwork"] as? [String: Any]
        let wideVideo = (header["wideVideoArtwork"] as? [String: Any])?["dictionary"] as? [String: Any]
        let motion = (wideVideo?["motionArtistWide16x9"] ?? wideVideo?["motionArtistFullscreen16x9"]) as? [String: Any]
        let poster = motion?["previewFrame"] as? [String: Any]
        let logo = (header["artistLogo"] as? [String: Any])?["dictionary"] as? [String: Any]

        return ArtistHeaderMedia(
            portrait: artistArtworkURL(portrait?["dictionary"] as? [String: Any], width: 480, height: 480,
                                 crop: portrait?["cropStyle"] as? String ?? "sr"),
            banner: artistArtworkURL(poster, width: 1440, height: 810, crop: "sr")
                ?? artistArtworkURL(wide?["dictionary"] as? [String: Any], width: 1440, height: 810,
                              crop: wide?["cropStyle"] as? String ?? "sr"),
            video: (motion?["video"] as? String).flatMap { URL(string: $0) },
            logo: artistArtworkURL(logo, width: 640, height: 640, crop: "bb", format: "png")
        )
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

    private func fetchArtistPages(next: String?, request: URLRequest) async -> [[String: Any]] {
        guard let baseURL = request.url else { return [] }
        var next = next
        var visited = Set<URL>()
        var collected: [[String: Any]] = []
        while !Task.isCancelled, let path = next,
              let url = URL(string: path, relativeTo: baseURL)?.absoluteURL,
              url.scheme == baseURL.scheme, url.host == baseURL.host,
              visited.insert(url).inserted {
            var pageRequest = request
            pageRequest.url = url
            guard let (data, response) = try? await URLSession.shared.data(for: pageRequest),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let entries = root["data"] as? [[String: Any]] else { break }
            collected.append(contentsOf: entries)
            next = root["next"] as? String
        }
        return collected
    }

    private func fetchAllArtistAlbums(artistID: String, storefront: String, token: String) async -> [[String: Any]]? {
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/artists/\(artistID)/albums")!
        components.queryItems = [
            URLQueryItem(name: "limit", value: "100"),
            URLQueryItem(name: "l", value: "en-US"),
        ]
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        let entries = await fetchArtistPages(next: url.absoluteString, request: request)
        return entries.isEmpty ? nil : entries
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

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]],
              let album = entries.first,
              let attributes = album["attributes"] as? [String: Any] else { return nil }

        let tracks = (album["relationships"] as? [String: Any])
            .flatMap { $0["tracks"] as? [String: Any] }
            .flatMap { $0["data"] as? [[String: Any]] } ?? []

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
                isVideo: ((track["attributes"] as? [String: Any])?["playParams"] as? [String: Any])?["kind"] as? String == "musicVideo"
            ))
        }
        guard !items.isEmpty else { return nil }

        // 专辑页封面用 1200px，避免放大发虚。
        let artwork = artworkTemplate(attributes["artwork"], size: 1200).flatMap { URL(string: $0) }
        // 动态封面：1:1 与 3:4 两种尺寸，下载时都要。
        let editorial = attributes["editorialVideo"] as? [String: Any]
        let motion = (editorial?["motionDetailSquare"] as? [String: Any])?["video"] as? String
        let animated = motion.flatMap { URL(string: $0) }
        let tallMotion = (editorial?["motionDetailTall"] as? [String: Any])?["video"] as? String
        let animatedTall = tallMotion.flatMap { URL(string: $0) }

        // 其他版本由 fetchOtherVersions 单独异步加载，主请求不再等待。

        return MusicAlbumDetail(
            id: collectionID,
            name: attributes["name"] as? String ?? "",
            artist: attributes["artistName"] as? String ?? "",
            artistCredits: artistCredits(album),
            artworkURL: artwork,
            animatedVideoURL: animated,
            animatedTallURL: animatedTall,
            genre: (attributes["genreNames"] as? [String])?.first,
            releaseDate: attributes["releaseDate"] as? String,
            copyright: attributes["copyright"] as? String,
            isExplicit: (attributes["contentRating"] as? String)?.lowercased() == "explicit",
            audioTraits: (attributes["audioTraits"] as? [String] ?? []).map { $0.lowercased() },
            tracks: items,
            otherVersions: []
        )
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

        guard let (data, response) = try? await URLSession.shared.data(for: request),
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
    private func fetchAlbumViaLookup(collectionID: String, name: String,
                                     artist: String?, artworkURL: URL?) async -> MusicAlbumDetail? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [
            URLQueryItem(name: "id", value: collectionID),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "200"),
        ]
        guard let url = components.url,
              let (data, _) = try? await URLSession.shared.data(from: url),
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
                isVideo: ((entry["playParams"] as? [String: Any])?["kind"] as? String) == "musicVideo"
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
        let storefront = configValue("storefront") ?? "us"
        let entity = searchMode == "album" ? "albums" : "songs"
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/search")!
        components.queryItems = [URLQueryItem(name: "term", value: term), URLQueryItem(name: "types", value: entity), URLQueryItem(name: "limit", value: "40")]
        var request = URLRequest(url: components.url!)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request) else { return }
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

    private func authorizationToken() -> String? { configValue("authorization-token") }

    private func catalogToken() -> String? {
        if let configured = authorizationToken()?.trimmingCharacters(in: .whitespacesAndNewlines),
           !configured.isEmpty, configured != "your-authorization-token" {
            return configured.replacingOccurrences(of: "Bearer ", with: "")
        }
        let tokenCache = wrapperData.appendingPathComponent("token_cache.json")
        if let data = try? Data(contentsOf: tokenCache),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let token = object["dev_token"] as? String, !token.isEmpty {
            return token
        }
        let devTokenURL = wrapperData.appendingPathComponent("DEV_TOKEN")
        if let token = try? String(contentsOf: devTokenURL, encoding: .utf8) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    /// 拉取一首歌的音频档位：先拿 enhancedHls m3u8，再解析主播放列表变体。
    /// 拉取制作人员（出演艺人 / 作曲作词 / 制作混音）。
    /// 通过 amp-api 的 include=credits 直接获取，无需抓网页版 HTML。
    func fetchCredits(trackID: String) async -> [TrackCreditsSection]? {
        guard let token = catalogToken() else { return nil }
        let storefront = configValue("storefront") ?? "us"

        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/songs/\(trackID)")!
        components.queryItems = [URLQueryItem(name: "include", value: "credits")]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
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
    func fetchPopularity(collectionID: String) async -> [String: Bool]? {
        guard let url = URL(string: "https://music.apple.com/us/album/\(collectionID)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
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
        guard let token = catalogToken() else { return nil }
        let storefront = configValue("storefront") ?? "us"

        // 1. 拿 enhancedHls m3u8 地址。
        var songComponents = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/songs/\(trackID)")!
        songComponents.queryItems = [URLQueryItem(name: "extend", value: "extendedAssetUrls")]
        var songRequest = URLRequest(url: songComponents.url!, timeoutInterval: 15)
        songRequest.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        songRequest.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        songRequest.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (songData, songResp) = try? await URLSession.shared.data(for: songRequest),
              (songResp as? HTTPURLResponse)?.statusCode == 200,
              let songRoot = try? JSONSerialization.jsonObject(with: songData) as? [String: Any],
              let entries = songRoot["data"] as? [[String: Any]],
              let attrs = entries.first?["attributes"] as? [String: Any],
              let extended = attrs["extendedAssetUrls"] as? [String: Any],
              let hls = extended["enhancedHls"] as? String,
              let hlsURL = URL(string: hls) else { return nil }

        // 2. 拉主播放列表。
        guard let (m3u8Data, m3u8Resp) = try? await URLSession.shared.data(from: hlsURL),
              (m3u8Resp as? HTTPURLResponse)?.statusCode == 200,
              let playlist = String(data: m3u8Data, encoding: .utf8) else { return nil }

        let variants = AudioVariantParser.parse(masterPlaylist: playlist)
        guard !variants.isEmpty else { return nil }
        var profile = TrackAudioProfile(trackID: trackID, variants: variants)
        // 保留完整 catalog attributes，供「查询原数据」面板展示所有字段。
        profile.metadata = attrs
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

        guard !supported.isEmpty else {
            append("该专辑没有支持此品质的曲目")
            return
        }
        for track in supported {
            enqueue(title: track.title, artist: track.artist,
                    artworkURL: album.artworkURL, url: track.url,
                    kind: kind, includeLyrics: kind != .lyricsPlain && kind != .lyricsLine && kind != .lyricsWord)
        }
    }

    /// 切换「检测最高品质」：隐藏音质 logo，改显示每首歌的最高质量。
    /// 开启时逐首解析完整的主播放列表，再一次显示该曲目的品质结果。
    func toggleDetectBestQuality() {
        detectBestQuality.toggle()
        guard detectBestQuality else { return }
        let ids = currentTrackIDs()
        guard !ids.isEmpty else { return }
        Task {
            for trackID in ids {
                guard !bestQualityLabels.keys.contains(trackID),
                      !probingQuality.contains(trackID) else { continue }
                probingQuality.insert(trackID)
                // defer 必须在独立作用域内，否则会在每次迭代结束时立刻移除，
                // 起不到防重复探测的作用。
                if let profile = await fetchAudioProfile(trackID: trackID),
                   let text = profile.bestQualityDescription {
                    bestQualityLabels[trackID] = text
                }
                probingQuality.remove(trackID)
            }
        }
    }

    /// 当前页面（专辑或播放列表）里所有可探测的曲目 id。
    /// 当前页面（专辑或播放列表）里所有可探测的曲目 id。
    /// 优先看正在浏览的详情页，其次看档位面板来源。
    private func currentTrackIDs() -> [String] {
        if let album = openedAlbum {
            return album.tracks.map(\.id).filter { !$0.isEmpty }
        }
        if let playlist = openedPlaylist ?? variantPlaylist {
            return playlist.tracks.compactMap { $0.trackId.map(String.init) }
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
        guard !supported.isEmpty else {
            append("该播放列表没有支持此品质的曲目")
            return
        }
        for track in supported {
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
    func enqueue(title: String, artist: String?, artworkURL: URL?, url: String,
                 kind: MusicDownloadJob.Kind, includeLyrics: Bool = false,
                 variant: AudioVariant? = nil) {
        guard !url.isEmpty else { append("该条目没有可用的 Apple Music 链接"); return }
        guard let binary = coreURL else { append("没有找到 amdl 核心，请将下载器放入 ~/Downloads/amdl"); return }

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
        if kind == .lyricsPlain || kind == .lyricsLine || kind == .lyricsWord {
            let adamID = Self.trackAdamID(from: url) ?? title
            pendingLyrics.append((job.id, adamID, url, title, kind))
            updateQueuedCount()
            append("已加入歌词队列：\(title)")
            runNextLyrics()
            return
        }

        var args = ["--config", configURL.path, "--json"]
        switch kind {
        case .atmos:
            args.append("--atmos")
            // 指定 Atmos 码率档位（低码率 2448 / 高码率 2768 等）。
            if let variant, variant.kind == .atmos {
                args.append(contentsOf: ["--atmos-max", String(variant.bitrateOrSampleRate)])
            }
        case .aac:
            args.append("--aac")
            // 指定 AAC 精确档位：传 groupID 作为 --aac-type。
            if let variant, variant.kind == .aac, let aacType = variant.aacType {
                args.append(contentsOf: ["--aac-type", aacType])
            }
        case .alac:
            // 指定 ALAC 采样率上限。
            if let variant, variant.kind == .alac {
                args.append(contentsOf: ["--alac-max", String(variant.bitrateOrSampleRate)])
            }
        case .lyricsPlain, .lyricsLine, .lyricsWord, .animated: break
        }
        args.append(url)

        pendingCommands.append((binary, args, false, job.id))

        if includeLyrics {
            // 歌词单独再跑一次：只落 ttml，不重复下载音频。
            var lyricArgs = ["--config", configURL.path, "--json"]
            if kind == .atmos { lyricArgs.append("--atmos") }
            lyricArgs.append(url)
            pendingCommands.append((binary, lyricArgs, false, job.id))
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

    private func runNext() {
        guard !isRunning, !pendingCommands.isEmpty else { return }
        let (binary, arguments, interactive, jobID) = pendingCommands.removeFirst()
        updateQueuedCount()
        markJob(jobID, .running(percent: nil))
        let task = Process()
        task.executableURL = binary
        task.arguments = arguments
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
        task.terminationHandler = { [weak self] finished in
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

    private var pendingLyrics: [(id: UUID, adamID: String, url: String, title: String, kind: MusicDownloadJob.Kind)] = []
    private var lyricsRunning = false

    /// 从歌曲 URL 里提取 adamId（i= 参数）。
    private static func trackAdamID(from url: String) -> String? {
        guard let components = URLComponents(string: url),
              let items = components.queryItems else { return nil }
        return items.first { $0.name == "i" }?.value
    }

    /// 歌词独立执行：直接调 wrapper-lite /lyrics 拉 TTML 落盘。
    private func runNextLyrics() {
        guard !lyricsRunning, !pendingLyrics.isEmpty else { return }
        let (jobID, adamID, url, title, kind) = pendingLyrics.removeFirst()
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
            let resolvedID = adamID.isEmpty ? Self.trackAdamID(from: url) ?? "" : adamID
            let syllable = kind == .lyricsWord ? "1" : "0"
            var components = URLComponents(url: URL(string: "http://127.0.0.1:12340/lyrics")!, resolvingAgainstBaseURL: false)
            components?.queryItems = [
                URLQueryItem(name: "adamId", value: resolvedID),
                URLQueryItem(name: "language", value: ""),
                URLQueryItem(name: "syllable", value: syllable),
            ]
            guard let endpoint = components?.url else {
                await MainActor.run {
                    self.markJob(jobID, .failed("歌词地址无效"))
                    self.append("歌词下载失败：地址无效")
                }
                return
            }

            var request = URLRequest(url: endpoint, timeoutInterval: 15)
            request.httpMethod = "GET"
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200 else {
                await MainActor.run {
                    self.markJob(jobID, .failed("歌词请求失败"))
                    self.append("歌词下载失败：\(title)")
                }
                return
            }

            struct Envelope: Decodable {
                let code: Int?
                let data: Payload?
                struct Payload: Decodable { let lyrics: String? }
            }
            guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
                  (envelope.code ?? 0) == 0,
                  let ttml = envelope.data?.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !ttml.isEmpty else {
                await MainActor.run {
                    self.markJob(jobID, .failed("无歌词"))
                    self.append("该曲目没有可用歌词：\(title)")
                }
                return
            }

            // 落盘到 AM-Lyrics 目录。
            let dir = self.downloadRoot.appendingPathComponent("AM-Lyrics", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safe = title.replacingOccurrences(of: "/", with: "_")
            let ext = kind == .lyricsPlain ? "lrc" : "ttml"
            let output = dir.appendingPathComponent("\(safe).\(ext)")

            let content: String
            if kind == .lyricsPlain {
                content = Self.plainText(fromTTML: ttml)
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

    /// 从 Line 时间轴 TTML 转成 LRC 格式（普通歌词）：
    /// 每行 `[mm:ss.cc] 歌词文本`。TTML 的 p 元素 begin 属性就是逐句时间。
    private static func plainText(fromTTML ttml: String) -> String {
        // 逐行扫描 <p begin="...">文字</p>，提取 begin 时间与正文。
        var lines: [String] = []
        let pattern = #"<p begin="([^"]+)"[^>]*>([^<]*)</p>"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return ttml }
        let ns = ttml as NSString
        for match in regex.matches(in: ttml, range: NSRange(location: 0, length: ns.length)) {
            guard match.numberOfRanges >= 3 else { continue }
            let begin = ns.substring(with: match.range(at: 1))
            let text = ns.substring(with: match.range(at: 2))
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            lines.append("\(Self.lrcTimeTag(from: begin)) \(text)")
        }
        return lines.isEmpty ? ttml : lines.joined(separator: "\n")
    }

    /// 把 TTML 的 begin 时间（如 "11.368"、"1:02.749"）转成 LRC 标签 [mm:ss.cc]。
    private static func lrcTimeTag(from begin: String) -> String {
        var value = begin.trimmingCharacters(in: .whitespaces)
        value = value.replacingOccurrences(of: "s", with: "")
        let parts = value.split(separator: ":")
        var centiseconds = 0
        // 最后一段是秒（可能带小数）。
        let last = String(parts.last ?? "")
        let secondsPart = last.split(separator: ".")
        centiseconds += (Int(secondsPart.first ?? "0") ?? 0) * 100
        if secondsPart.count > 1 {
            var frac = String(secondsPart[1])
            if frac.count > 2 { frac = String(frac.prefix(2)) }
            frac += String(repeating: "0", count: max(0, 2 - frac.count))
            centiseconds += Int(frac) ?? 0
        }
        // 前面的段是分钟（或小时），每段乘 60 秒。
        for field in parts.dropLast() {
            centiseconds += (Int(field) ?? 0) * 6000
        }
        let minutes = centiseconds / 6000
        let seconds = (centiseconds % 6000) / 100
        let cs = centiseconds % 100
        return String(format: "[%02d:%02d.%02d]", minutes, seconds, cs)
    }

    /// 动态插图独立执行：用 ffmpeg 把专辑的 HLS 动态封面存成 mp4。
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
        let storefront = configValue("storefront") ?? "us"
        var components = URLComponents(string: "https://amp-api.music.apple.com/v1/catalog/\(storefront)/albums/\(collectionID)")!
        components.queryItems = [URLQueryItem(name: "extend", value: "editorialVideo")]
        var request = URLRequest(url: components.url!, timeoutInterval: 15)
        request.setValue("Bearer \(token.replacingOccurrences(of: "Bearer ", with: ""))", forHTTPHeaderField: "Authorization")
        request.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
        request.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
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
            case .atmos, .alac, .aac: jobs[index].state = .failed("已停止")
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

    func startWrapper() {
        guard loginCached else { loginPresented = true; return }
        docker(["rm", "-f", "wrapper-lite"], silent: true)
        docker(["run", "-d", "--name", "wrapper-lite", "--privileged", "-p", "127.0.0.1:12340:12340", "-v", "\(wrapperData.path):/app/rootfs/data", "--entrypoint", "/app/wrapper-lite-rootless", "wrapper-lite-app:latest", "--base-dir", "/data", "--host", "0.0.0.0", "--port", "12340"])
        refresh()
    }

    func login() {
        guard !username.isEmpty, !password.isEmpty else { loginStep = "请输入 Apple Music 账号和密码"; statusMessage = loginStep; return }
        guard dockerURL != nil else { loginStep = "未找到 Docker。请安装并启动 Docker Desktop 后重试"; statusMessage = loginStep; return }
        needsTwoFactor = false
        loginInProgress = true
        loginCached = false
        loginDetail = ""
        loginStep = "正在启动登录服务…"
        statusMessage = loginStep
        try? FileManager.default.createDirectory(at: wrapperData, withIntermediateDirectories: true)
        docker(["rm", "-f", "wrapper-lite"], silent: true)
        let loginValue = "\(username):\(password)"
        password = ""
        docker(["run", "-d", "--name", "wrapper-lite", "--privileged", "-p", "127.0.0.1:12340:12340", "-v", "\(wrapperData.path):/app/rootfs/data", "--entrypoint", "/app/wrapper-lite-rootless", "wrapper-lite-app:latest", "--login", loginValue, "--code-from-file", "--base-dir", "/data", "--host", "0.0.0.0", "--port", "12340"])
        loginMonitor?.cancel()
        loginMonitor = Task {
            for _ in 0..<100 {
                if Task.isCancelled { return }
                let logs = dockerOutput(["logs", "wrapper-lite"])
                if logs.localizedCaseInsensitiveContains("two-factor") || logs.localizedCaseInsensitiveContains("2fa") || logs.localizedCaseInsensitiveContains("verification code") {
                    needsTwoFactor = true
                    loginStep = "Apple Music 要求验证码，请输入验证码后提交"
                    statusMessage = loginStep
                } else if logs.localizedCaseInsensitiveContains("invalid") || logs.localizedCaseInsensitiveContains("failed") || logs.localizedCaseInsensitiveContains("error") {
                    loginStep = "登录失败"
                    loginDetail = loginFailureDetail(from: logs)
                    statusMessage = loginStep
                    loginInProgress = false
                    loginMonitor?.cancel()
                }
                refresh()
                if loginCached && wrapperRunning && loginDetail.isEmpty {
                    loginInProgress = false
                    loginStep = "登录完成，authorization-token 已保存"
                    statusMessage = loginStep
                    loginPresented = false
                    return
                }
                try? await Task.sleep(for: .seconds(2))
            }
            loginInProgress = false
            if !loginCached { loginStep = "登录超时，请查看 Docker 日志后重试"; statusMessage = loginStep }
        }
    }

    private func loginFailureDetail(from logs: String) -> String {
        let lines = logs.split(whereSeparator: \.isNewline).map(String.init)
        if let server = lines.last(where: { $0.localizedCaseInsensitiveContains("server message:") }) {
            return server.replacingOccurrences(of: "server message:", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let auth = lines.last(where: { $0.localizedCaseInsensitiveContains("auth error:") }) {
            return auth.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return "请检查 Apple Music 账号、密码，或确认账号所在地区与网络可用。"
    }

    func submitCode() {
        let code = twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        try? FileManager.default.createDirectory(at: wrapperData, withIntermediateDirectories: true)
        try? (code + "\n").write(to: wrapperData.appendingPathComponent("2fa.txt"), atomically: true, encoding: .utf8)
        twoFactorCode = ""
        loginStep = "验证码已提交，等待 Apple Music 完成验证…"
        statusMessage = loginStep
    }

    private func dockerOutput(_ args: [String]) -> String {
        guard let docker = dockerURL else { return "" }
        let task = Process(); task.executableURL = docker; task.arguments = args
        let pipe = Pipe(); task.standardOutput = pipe; task.standardError = pipe
        do { try task.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit(); return String(data: data, encoding: .utf8) ?? "" } catch { return "" }
    }

    private var dockerURL: URL? { ["/opt/homebrew/bin/docker", "/usr/local/bin/docker"].map(URL.init(fileURLWithPath:)).first { FileManager.default.isExecutableFile(atPath: $0.path) } }
    private func docker(_ args: [String], silent: Bool = false) {
        guard let dockerURL else { statusMessage = "登录需要 Docker；下载核心已内置"; return }
        let task = Process(); task.executableURL = dockerURL; task.arguments = args
        let pipe = Pipe(); task.standardOutput = pipe; task.standardError = pipe
        do { try task.run(); let data = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit(); let result = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""; if !silent { statusMessage = task.terminationStatus == 0 ? "\(result.isEmpty ? "wrapper-lite 启动中" : result)" : result } } catch { statusMessage = error.localizedDescription }
    }
}

struct AppleMusicDownloadView: View {
    @ObservedObject var model: AppleMusicDownloadModel
    var transportBottomInset: CGFloat = 0
    var titlebarClearance: CGFloat = 0
    var shelfInsets = EdgeInsets()
    @ObservedObject private var bridge = MusicPlaybackBridge.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(AppThemeAccent.storageKey) private var appAccent = AppThemeAccent.system
    @State private var artworkTheme: (url: URL, palette: PlaybackArtworkPalette)?
    @State private var savingArtistAsset = false
    @State private var artistSaveError: String?

    private var detailArtwork: URL? {
        guard model.section == .search else { return nil }
        if let playlist = model.openedPlaylist { return playlist.artworkURL }
        if let album = model.openedAlbum { return album.artworkURL }
        guard let artist = model.openedArtist else { return nil }
        guard let media = artist.headerMedia else { return nil }
        return media.banner ?? (media.video == nil ? media.portrait ?? artist.artworkURL : nil)
    }

    private var detailPalette: PlaybackArtworkPalette? {
        guard let artworkTheme, artworkTheme.url == detailArtwork else { return nil }
        return artworkTheme.palette
    }

    private var controlTint: Color {
        guard let color = detailPalette?.dynamicBackgroundColor.usingColorSpace(.sRGB) else {
            return appAccent.color ?? Color(nsColor: .controlAccentColor)
        }
        return Color(hue: color.hueComponent, saturation: max(0.18, color.saturationComponent),
                     brightness: colorScheme == .dark ? 0.93 : 0.45)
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
        .transition(.asymmetric(
            insertion: .opacity.combined(with: .offset(y: 10)),
            removal: .opacity.combined(with: .offset(y: -8))
        ))
        .id(model.section)
        .safeAreaInset(edge: .top, spacing: 16) {
            headerBar
                .padding(.top, titlebarClearance + 4)
                .padding(.bottom, 2)
        }
        .background(alignment: .top) {
            if let palette = detailPalette {
                LinearGradient(colors: [Color(nsColor: palette.monitorBackground(for: colorScheme)),
                                        Color(nsColor: palette.monitorBackground(for: colorScheme)).opacity(0.65),
                                        .clear],
                               startPoint: .top, endPoint: .bottom)
                    .padding(.leading, -shelfInsets.leading)
                    .padding(.trailing, -shelfInsets.trailing)
                    .ignoresSafeArea(.container, edges: .top)
                    .allowsHitTesting(false)
            }
        }
        .tint(controlTint)
        .accentColor(controlTint)
        .task(id: detailArtwork) {
            guard let url = detailArtwork else { return }
            let image: NSImage?
            if let cached = AlbumArtworkCache.image(for: url) {
                image = cached
            } else if let (data, _) = try? await URLSession.shared.data(from: url),
                      let downloaded = NSImage(data: data) {
                AlbumArtworkCache.store(downloaded, for: url)
                image = downloaded
            } else {
                image = nil
            }
            guard !Task.isCancelled, let image else { return }
            artworkTheme = (url, PlaybackArtworkPalette(image: image))
        }
        .alert("无法保存艺人素材", isPresented: Binding(
            get: { artistSaveError != nil },
            set: { if !$0 { artistSaveError = nil } }
        )) {
            Button("好", role: .cancel) { artistSaveError = nil }
        } message: {
            Text(artistSaveError ?? "")
        }
        .modifier(WorkspaceScrollEdgeVisibility(edges: .top))
        .onAppear {
            model.refresh()
            model.loadLibrary()
            if let category = model.openedCategory { model.reloadCategory(category) }
        }
        .onChange(of: model.section) { _, _ in
            // 切换页面时先关掉页内过渡，等这一轮插入动画结束再恢复。
            pageSettled = false
            Task {
                try? await Task.sleep(for: .milliseconds(260))
                pageSettled = true
            }
        }
        .task {
            try? await Task.sleep(for: .milliseconds(260))
            pageSettled = true
        }
        .sheet(isPresented: $model.loginPresented) { loginSheet.frame(width: 380).padding(24) }
    }

    /// 顶部栏：返回（仅详情页显示）+ 居中搜索框 + 右侧下载/设置。
    private var headerBar: some View {
        HStack(spacing: 10) {
            browseNavigationButton

            // 搜索框占据中间弹性空间。
            searchField
                .frame(maxWidth: 520)

            Spacer(minLength: 0)

            sectionToggle
            statusControl
        }
        .frame(maxWidth: .infinity)
    }

    /// 有详情层级时顶部左侧才出现返回按钮。
    /// 播放列表、专辑、艺人、分类任一层级打开都要显示，漏一个就点不回上一级。
    private var showsBackButton: Bool {
        model.openedPlaylist != nil
            || model.openedAlbum != nil
            || model.openedArtist != nil
            || model.openedCategory != nil
    }

    private var browseNavigationButton: some View {
        Button {
            if model.openedAlbum == nil, model.openedPlaylist == nil,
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
        } label: {
            Image(systemName: showsBackButton ? "chevron.left" : "house")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 32, height: 32)
                .contentShape(Circle())
        }
        .buttonStyle(BrowseGlassBackStyle(shape: .circle))
        .keyboardShortcut(showsBackButton ? KeyboardShortcut(.escape, modifiers: []) : nil)
        .accessibilityLabel(showsBackButton ? "返回上一级" : "下载器主页")
        .help(showsBackButton ? "返回上一级" : "下载器主页")
    }

    /// 右侧「下载 / 设置」分段按钮。
    /// 搜索页没有单独的切换按钮：点左侧返回或直接输入关键词即可回到搜索。
    private var sectionToggle: some View {
        HStack(spacing: 2) {
            ForEach([MusicSection.download, .settings]) { section in
                Button {
                    withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
                        // 切换页面时清掉详情层级，避免下次进搜索页直接落在旧详情里。
                        model.clearDetailStack()
                        model.section = section
                    }
                } label: {
                    Text(section.rawValue)
                        .font(.callout.weight(model.section == section ? .semibold : .regular))
                        .foregroundStyle(model.section == section ? .primary : .secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .background {
                    if model.section == section {
                        Capsule().fill(.quaternary)
                    }
                }
            }
        }
        .padding(2)
        .modifier(WorkspaceGlassCapsule())
        .accessibilityLabel("下载器页面")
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
        .frame(height: 34)
        .modifier(WorkspaceGlassCapsule())
    }

    /// 从顶部搜索框发起搜索，并确保停留在搜索页。
    private func submitSearch() {
        model.section = .search
        model.searchCatalog()
    }

    private var statusControl: some View {
        let ready = model.wrapperRunning && model.coreURL != nil
        return Button {
            model.refresh()
            model.statusExpanded.toggle()
        } label: {
            Image(systemName: ready ? "checkmark" : "exclamationmark")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ready ? Color.green : Color.orange)
                .frame(width: 34, height: 34)
                .contentShape(Circle())
        }
        .buttonStyle(BrowseGlassBackStyle(shape: .circle))
        .help("登录与插件状态")
        .accessibilityLabel("登录与插件状态")
        .accessibilityValue(ready ? "核心就绪" : "核心未就绪")
        .popover(isPresented: $model.statusExpanded, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 12) {
                statusRow("Apple Music", value: model.loginCached ? "已登录" : "未登录", good: model.loginCached)
                statusRow("wrapper-lite", value: model.wrapperRunning ? "已连接" : "未运行", good: model.wrapperRunning)
                statusRow("amdl 核心", value: model.coreURL == nil ? "未找到" : "就绪", good: model.coreURL != nil)
                statusRow("ffmpeg", value: model.ffmpegAvailable ? "已安装" : "未安装", good: model.ffmpegAvailable)
                Divider()
                if model.loginCached { Button("启动 wrapper-lite", systemImage: "play.fill") { model.startWrapper() }.disabled(model.wrapperRunning) }
                Button(model.loginCached ? "切换 Apple Music 账号…" : "登录 Apple Music…", systemImage: "person.crop.circle") { model.loginPresented = true }
                if !model.statusMessage.isEmpty { Text(model.statusMessage).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
                .padding(14)
                .frame(width: 252, alignment: .leading)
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
                        Text("AAC").tag("aac")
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
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(model.urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if model.isRunning {
                        Button(role: .destructive) { model.stop() } label: {
                            Label("停止音频下载", systemImage: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Spacer()
                    Text("\(model.queuedCount) 个待处理")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))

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
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))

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
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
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
            // 搜索框已移到顶部栏，这里只负责内容层级。

            // 详情层级：播放列表 > 专辑 > 艺人 > 分类 > 搜索结果。进入任一详情时都让出列表位置。
            if let playlist = model.openedPlaylist {
                playlistDetailView(playlist)
                    .transition(.opacity)
            } else if let album = model.openedAlbum {
                albumDetailView(album)
                    // 切换专辑（含其他版本跳转）时用叠加过渡：旧内容淡出、新内容淡入。
                    // 只有从搜索结果页首次进入时才用横向滑入。
                    .transition(pageSettled
                        ? .asymmetric(insertion: .opacity, removal: .opacity)
                        : .opacity)
            } else if let artist = model.openedArtist {
                artistDetailView(artist)
                    .id(artist.id)
                    .transition(.opacity)
            } else if let category = model.openedCategory {
                categoryDetailView(category)
                    .transition(.opacity)
            } else {
                searchResultsList
                    .transition(.opacity)
            }
        }
        .animation(detailAnimation, value: detailIdentity)
        .onChange(of: detailIdentity, initial: true) {
            displayedArtistPage = detailIdentity.hasPrefix("artist-")
        }
    }

    private var artistPageAnimation: Animation? {
        reduceMotion ? nil : .easeInOut(duration: 0.30)
    }

    private var detailAnimation: Animation? {
        if model.openedArtist != nil || displayedArtistPage {
            return artistPageAnimation
        }
        return AppMotion.transition(reduceMotion: reduceMotion)
    }

    @State private var displayedArtistPage = false

    /// 详情页身份：任何一个层级切换都触发一次统一过渡。
    private var detailIdentity: String {
        if let playlist = model.openedPlaylist { return "playlist-\(playlist.id)" }
        if let album = model.openedAlbum { return "album-\(album.id)" }
        if let artist = model.openedArtist { return "artist-\(artist.id)" }
        if let category = model.openedCategory { return "category-\(category.id)" }
        return "list"
    }

    /// 页面刚插入时先等过渡走完，避免内层 transition 与外层页面上滑相互干扰。
    @State private var pageSettled = false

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
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if !model.topResults.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("最佳结果").font(.title3.weight(.semibold))
                            ScrollView(.horizontal) {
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
                ScrollView(.horizontal) {
                    LazyHGrid(rows: Array(repeating: GridItem(.fixed(54), spacing: 3),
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
                            .frame(width: 300, height: 54)
                            .overlay(alignment: .bottom) {
                                if index % 3 != 2 && index + 1 < songs.count {
                                    Divider().padding(.leading, 54)
                                }
                            }
                        }
                    }
                }
                .modifier(MusicShelfUnderlay(insets: shelfInsets))
            }
        }
    }

    /// 「浏览分类」卡片墙：复刻 Apple Music 网页版搜索页未输入时的分类入口。
    /// 自适应列数：按可用宽度算出能放下几张最小宽 170pt 的卡片，最少两列。
    @State private var browseCategories: [BrowseCategory]?
    @State private var browseLoadFailed = false
    @State private var browseReloadID = 0

    private var browseCategoriesGrid: some View {
        GeometryReader { proxy in
            let spacing: CGFloat = 12
            let minWidth: CGFloat = 170
            let columns = max(2, Int((proxy.size.width + spacing) / (minWidth + spacing)))
            ScrollView {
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
                        columns: Array(repeating: GridItem(.flexible(), spacing: spacing), count: columns),
                        spacing: spacing
                    ) {
                        ForEach(browseCategories ?? []) { category in
                            BrowseCategoryCard(category: category) {
                                model.openCategory(category)
                            }
                        }
                    }
                }
                .padding(.bottom, transportBottomInset)
            }
        }
        .task(id: browseReloadID) {
            browseCategories = nil
            browseLoadFailed = false
            let storefront = (model.configValue("storefront") ?? "us").lowercased()
            let categories = await CuratorScraper.fetchBrowseCategories(storefront: storefront)
            guard !Task.isCancelled else { return }
            browseCategories = categories
            browseLoadFailed = categories == nil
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
            if !model.categorySections.isEmpty {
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
            categoryHeader(category)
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
        }
        .padding(.bottom, 14)
    }

    /// 编辑推荐页：标题 + 多个横向滑动分区，和 music.apple.com 的 curator 页一致。
    private func curatorDetailView(_ category: BrowseCategory, sections: [CuratorSection]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            categoryHeader(category)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(section.title).font(.title3.weight(.semibold))
                            ScrollView(.horizontal, showsIndicators: false) {
                                LazyHStack(spacing: 14) {
                                    ForEach(section.items) { item in
                                        CuratorItemCard(item: item) { openCuratorItem(item) }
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
            .modifier(MusicShelfUnderlay(insets: shelfInsets))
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
        case .song, .musicVideo:
            // 单曲 / MV 没有现成的直接播放入口，用曲名再搜索一次作为反馈。
            model.searchText = item.title
            model.section = .search
            model.searchCatalog()
        }
    }

    /// 没有编辑推荐数据时的兜底：按 genre 排行榜展示专辑网格。
    private func categoryGenreView(_ category: BrowseCategory) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                // 分类色块缩略图，让页面顶部保留该分类的识别色。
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
            }
            .padding(.bottom, 14)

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
                ScrollView {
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
    private func playlistDetailView(_ playlist: PlaylistDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 头部：封面 + 标题 + 操作按钮，与专辑页保持一致的结构。
            HStack(alignment: .center, spacing: 20) {
                AsyncImage(url: playlist.artworkURL) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        ZStack {
                            Rectangle().fill(.quaternary)
                            Image(systemName: "music.note.list").foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(width: 160, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                // 封面投影：让封面从背景中浮起，和网页版一致。
                .shadow(color: .black.opacity(0.28), radius: 14, y: 6)

                VStack(alignment: .leading, spacing: 8) {
                    Text(playlist.name).font(.title.weight(.bold)).lineLimit(2)
                    if let curator = playlist.curator {
                        Text(curator).font(.title3.weight(.semibold))
                            .foregroundStyle(.secondary).lineLimit(1)
                    }
                    // 标题区只显示曲目数，不显示音质标签（音质由行内标记表达）。
                    if !playlist.tracks.isEmpty {
                        Text("\(playlist.tracks.count) 首歌曲")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .padding(.bottom, 6)
                    }

                    playlistActionButtons(playlist)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.bottom, 14)

            if model.isLoadingPlaylist {
                ProgressView("正在载入曲目…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else if let error = model.playlistError {
                Text(error).font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
            } else if playlist.tracks.isEmpty {
                ContentUnavailableView("播放列表为空", systemImage: "music.note.list",
                                       description: Text("该列表没有可播放的曲目"))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        PlaylistTrackRow.columnHeaders
                        ForEach(Array(playlist.tracks.enumerated()), id: \.element.id) { index, track in
                            if index > 0 { Divider().padding(.leading, 50) }
                            PlaylistTrackRow(
                                track: track,
                                showsBestQuality: model.detectBestQuality,
                                realQuality: model.bestQualityLabels[track.trackId.map(String.init) ?? ""],
                                badges: qualityBadges(for: track.audioTraits),
                                play: { playPlaylistTrack(track) },
                                openArtist: { artist in
                                    model.openArtist(artistID: artist.id, fallbackName: artist.name, artworkURL: nil)
                                },
                                openAlbum: { openTrackAlbum(track) },
                                download: { model.openPlaylistTrackVariants(track, playlist: playlist) }
                            )
                        }
                    }
                    .padding(.bottom, transportBottomInset)
                }
            }
        }
        .sheet(isPresented: $model.downloadVariantsPresented) {
            // 播放列表复用专辑的档位面板：用一个临时上下文承接曲目信息。
            downloadVariantsSheet(album: playlist.asAlbumContext)
        }
    }

    /// 播放列表头部的批量操作按钮：与专辑页同构。
    @ViewBuilder
    private func playlistActionButtons(_ playlist: PlaylistDetail) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if playlist.supportsAtmos {
                    Button {
                        model.enqueuePlaylist(playlist, kind: .atmos)
                    } label: {
                        BrandLogoButtonLabel(asset: "SidebarAtmos", title: "杜比全景声", text: "下载杜比全景声")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("只下载支持杜比全景声的曲目")
                }

                if playlist.supportsLossless {
                    Button {
                        model.enqueuePlaylist(playlist, kind: .alac)
                    } label: {
                        BrandLogoButtonLabel(asset: "SidebarLossless", title: "无损", text: "下载无损")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("只下载支持无损的曲目")
                }

                if !playlist.supportsAtmos && !playlist.supportsLossless {
                    Button {
                        model.enqueuePlaylist(playlist, kind: .aac)
                    } label: {
                        Label("下载全部（AAC）", systemImage: "arrow.down.circle")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("下载整个播放列表的 AAC")
                }

                // 动态插图：播放列表没有专辑级封面动画，按首曲封面处理。
                if !playlist.tracks.isEmpty {
                    Button {
                        model.enqueue(title: playlist.name, artist: playlist.curator,
                                      artworkURL: playlist.artworkURL, url: playlist.tracks[0].url,
                                      kind: .animated, includeLyrics: false)
                    } label: {
                        Label("动态插图", systemImage: "square.stack.3d.down.right")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("只下载播放列表的动态插图")
                }
            }

            // 第二行：下载其他品质 + 检测最高品质。
            HStack(spacing: 8) {
                Button {
                    model.openPlaylistVariants(playlist)
                } label: {
                    Label("下载其他品质", systemImage: "slider.horizontal.3")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("聚合整个播放列表的码率与格式")

                Button {
                    model.toggleDetectBestQuality()
                } label: {
                    Label(model.detectBestQuality ? "显示全部音质" : "检测最高品质",
                          systemImage: model.detectBestQuality ? "eye" : "sparkle.magnifyingglass")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("隐藏音质标记，直接显示每首歌的最高质量")
            }
        }
    }

    /// 点击曲目里的专辑名：跳转专辑页。
    private func openTrackAlbum(_ track: MusicSearchResult) {
        guard let albumID = track.albumID, !albumID.isEmpty else { return }
        model.openAlbum(collectionID: albumID,
                        fallbackName: track.collectionName ?? track.title,
                        fallbackArtist: track.artistName,
                        artworkURL: track.artworkURL)
    }

    private func playPlaylistTrack(_ track: MusicSearchResult) {
        bridge.play(id: track.id,
                    url: track.url,
                    title: track.title,
                    artist: track.artistName,
                    album: track.collectionName,
                    artworkURL: track.artworkURL,
                    trackID: track.trackId.map(String.init),
                    collectionID: nil,
                    audioTraits: track.audioTraits)
    }

    // MARK: - 艺人页

    private enum ArtistCollection: String {
        case songs = "热门歌曲"
        case albums = "专辑"
        case singles = "EP 与单曲"
    }

    @State private var artistSelection: (artistID: String, collection: ArtistCollection)?

    @State private var artistShelfWidth: CGFloat = 0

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
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if collection == .songs {
                    Text("热门歌曲").font(.largeTitle.bold())
                    LazyVStack(spacing: 0) {
                        ForEach(artist.topSongs) { song in
                            let subtitle = [song.collectionName, song.releaseYear]
                                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                            MusicResultTile(result: song, subtitle: subtitle, artworkSize: 48,
                                            isArtist: false, showsMenu: true, badges: qualityBadges(for: song.audioTraits),
                                            usesSongListStyle: true) {
                                playArtistSong(song)
                            }
                            .padding(.vertical, 4)
                            if song.id != artist.topSongs.last?.id {
                                Divider().padding(.leading, 58)
                            }
                        }
                    }
                } else {
                    Text(artist.name).font(.callout).foregroundStyle(.secondary)
                    Text("全部\(collection.rawValue)").font(.title.bold())
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 16)], spacing: 18) {
                        ForEach(collection == .albums ? artist.albums : artist.singlesAndEPs) { album in
                            CategoryAlbumTile(album: album) { openAlbumIfAvailable(album) }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, transportBottomInset)
        }
        .modifier(MusicShelfUnderlay(insets: shelfInsets))
        .id(collection)
    }

    private func artistDetailView(_ artist: ArtistProfile) -> some View {
        let collection = artistSelection?.artistID == artist.id ? artistSelection?.collection : nil

        return ZStack(alignment: .topLeading) {
            if let collection {
                artistCollectionView(collection, artist: artist)
                    .transition(.opacity.combined(with: .offset(x: 24)))
            } else {
                artistOverview(artist)
                    .transition(.opacity.combined(with: .offset(x: -12)))
            }
        }
        .animation(artistPageAnimation, value: collection)
    }

    private func artistOverview(_ artist: ArtistProfile) -> some View {
        ScrollView {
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

                if let error = model.artistError {
                    Text(error).font(.callout).foregroundStyle(.secondary)
                }

                songShelf("热门歌曲", songs: artist.topSongs, showAlbum: true,
                          onViewAll: artistShelfOverflows(columns: (artist.topSongs.count + 2) / 3,
                                                      itemWidth: 300, spacing: 18)
                              ? { artistSelection = (artist.id, .songs) } : nil,
                          play: playArtistSong)

                // 三个专辑类分区，各自一整行横向滑动；空的自动隐藏。
                // 分区顺序与 Apple Music 网页版一致；空的自动隐藏。
                artistAlbumSection("代表作", artist.featuredAlbums)
                artistAlbumSection("专辑", artist.albums,
                                   onViewAll: artistShelfOverflows(columns: artist.albums.count,
                                                                  itemWidth: 140, spacing: 14, padding: 4)
                                       ? { artistSelection = (artist.id, .albums) } : nil)
                artistAlbumSection("EP 与单曲", artist.singlesAndEPs,
                                   onViewAll: artistShelfOverflows(columns: artist.singlesAndEPs.count,
                                                                  itemWidth: 140, spacing: 14, padding: 4)
                                       ? { artistSelection = (artist.id, .singles) } : nil)
                artistAlbumSection("现场专辑", artist.liveAlbums)
                artistAlbumSection("合集", artist.compilations)
                artistPlaylistSection(artist.playlists)
                artistAlbumSection("参演作品", artist.appearsOn)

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
        .animation(artistPageAnimation, value: artist.headerMedia != nil)
    }

    /// 播放列表分区：点击打开播放列表详情。
    @ViewBuilder
    private func artistPlaylistSection(_ playlists: [MusicSearchResult]) -> some View {
        if !playlists.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("播放列表").font(.title3.weight(.semibold))
                ScrollView(.horizontal, showsIndicators: false) {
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
    private func artistAlbumSection(_ title: String, _ albums: [MusicSearchResult],
                                    onViewAll: (() -> Void)? = nil) -> some View {
        if !albums.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                artistSectionHeading(title, onViewAll: onViewAll)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 14) {
                        ForEach(albums) { album in
                            CategoryAlbumTile(album: album) {
                                openAlbumIfAvailable(album)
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

    @ViewBuilder
    private func artistHeader(_ artist: ArtistProfile) -> some View {
        let media = artist.headerMedia
        let portrait = media?.portrait ?? artist.artworkURL
        let hasBanner = media?.banner != nil || media?.video != nil
        VStack(alignment: .leading, spacing: 0) {
            if hasBanner {
                Spacer(minLength: 0)
                artistHeading(artist)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .bottomTrailing) {
                        artistSaveMenu(artist, onBanner: true)
                    }
                    .padding(.bottom, 32)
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
                .overlay(alignment: .bottomTrailing) {
                    artistSaveMenu(artist, onBanner: false)
                }
                .padding(.bottom, 36)
            }
        }
        .padding(.top, titlebarClearance + 68)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: hasBanner ? 540 : 0, alignment: .bottomLeading)
        .background {
            Group {
                if hasBanner {
                    ArtistBanner(poster: media?.banner, video: media?.video)
                        .overlay {
                            LinearGradient(stops: [
                                .init(color: .black.opacity(0.22), location: 0),
                                .init(color: .clear, location: 0.38),
                                .init(color: .black.opacity(0.30), location: 0.76),
                                .init(color: .black.opacity(0.30), location: 1)
                            ], startPoint: .top, endPoint: .bottom)
                        }
                } else if let portrait {
                    GeometryReader { geometry in
                        AsyncImage(url: portrait) { image in
                            image.resizable().scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height)
                                .blur(radius: 56)
                                .opacity(0.38)
                        } placeholder: {
                            Color.clear
                        }
                    }
                    .clipped()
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
            }
            .padding(.leading, -24)
            .padding(.trailing, -24)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func artistSaveMenu(_ artist: ArtistProfile, onBanner: Bool) -> some View {
        let media = artist.headerMedia
        let background = media?.banner ?? (media?.video == nil ? media?.portrait ?? artist.artworkURL : nil)
        if media?.logo != nil || background != nil || media?.video != nil {
            Menu {
                if let logo = media?.logo {
                    Button("保存艺人标志", systemImage: "signature") {
                        saveArtistAsset(logo, name: artist.name + " - Logo", type: .png, fallback: media?.alternateLogo)
                    }
                }
                if let background {
                    Button("保存背景图片", systemImage: "photo") {
                        saveArtistAsset(background, name: artist.name + " - 背景", type: .jpeg)
                    }
                }
                if let video = media?.video {
                    Button("保存动态背景", systemImage: "film") {
                        saveArtistAsset(video, name: artist.name + " - 动态背景", type: .mpeg4Movie)
                    }
                }
            } label: {
                Label("保存艺人素材", systemImage: "arrow.down.to.line")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(onBanner ? .white : controlTint)
                    .frame(width: 36, height: 36)
                    .background(.regularMaterial, in: Circle())
                    .overlay {
                        Circle().strokeBorder(controlTint.opacity(0.65), lineWidth: 1)
                    }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(savingArtistAsset)
            .help("保存艺人标志或背景")
        }
    }

    private func saveArtistAsset(_ source: URL, name: String, type: UTType, fallback: URL? = nil) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [type]
        panel.nameFieldStringValue = name.replacingOccurrences(of: "/", with: "-")
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let destination = panel.url else { return }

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
                artistSaveError = error.localizedDescription
            }
        }
    }

    private func saveArtistVideo(_ source: URL, to destination: URL) async throws {
        guard let ffmpeg = model.bundledFFmpeg else {
            throw CocoaError(.executableNotLoadable)
        }
        let temporaryFile = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("mp4")
        defer { try? FileManager.default.removeItem(at: temporaryFile) }

        let input: URL
        if source.pathExtension.lowercased() == "m3u8" {
            let (data, response) = try await URLSession.shared.data(from: source)
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let manifest = String(data: data, encoding: .utf8) else {
                throw URLError(.cannotDecodeContentData)
            }
            let lines = manifest.split(whereSeparator: \.isNewline)
            let variant = zip(lines, lines.dropFirst()).first { metadata, path in
                metadata.hasPrefix("#EXT-X-STREAM-INF:") && metadata.contains("avc1.") && !path.hasPrefix("#")
            }
            input = variant.flatMap { URL(string: String($0.1), relativeTo: response.url ?? source)?.absoluteURL } ?? source
        } else {
            input = source
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = ffmpeg
            process.arguments = ["-nostdin", "-loglevel", "error", "-rw_timeout", "15000000",
                                 "-i", input.absoluteString, "-map", "0:v:0", "-c:v", "copy",
                                 "-movflags", "+faststart", temporaryFile.path]
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                if process.terminationStatus == 0 {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: URLError(.cannotDecodeContentData))
                }
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }

        let data = try Data(contentsOf: temporaryFile, options: .mappedIfSafe)
        try data.write(to: destination, options: .atomic)
    }

    private func artistHeading(_ artist: ArtistProfile) -> some View {
        VStack(alignment: .center, spacing: artist.headerMedia?.logo == nil ? 6 : 14) {
            ArtistLogoTitle(name: artist.name, url: artist.headerMedia?.logo, alternateURL: artist.headerMedia?.alternateLogo)
                .multilineTextAlignment(.center)
                .accessibilityAddTraits(.isHeader)
            let metadata = [artist.genre, artist.releaseCount > 0 ? "\(artist.releaseCount) 个作品" : nil]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            if !metadata.isEmpty {
                Text(metadata.joined(separator: " · "))
                    .font(.callout)
                    .opacity(0.82)
                    .lineLimit(1)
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
                    collectionID: nil,
                    audioTraits: song.audioTraits)
    }

    /// 单曲直接播；专辑进入详情挑选。
    private func playSearchHit(_ hit: MusicSearchHit) {
        switch hit {
        case let .album(result):
            openAlbumIfAvailable(result)
        case let .song(result), let .musicVideo(result):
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

    private func albumDetailView(_ album: MusicAlbumDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // 返回按钮统一放在顶部栏，这里不再重复渲染。

            // 右侧信息整体与封面纵向居中对齐。
            HStack(alignment: .center, spacing: 20) {
                AlbumArtworkView(album: album)
                    // 封面投影：与播放列表页保持一致的浮起效果。
                    .shadow(color: .black.opacity(0.28), radius: 14, y: 6)

                VStack(alignment: .leading, spacing: 8) {
                    // 专辑名按词自然换行：一个词放不下就折到下一行，不截断单词。
                    (
                        Text(album.name)
                        + Text(album.isExplicit ? " 🅴" : "")
                    )
                    .font(.title.weight(.bold))
                    .lineLimit(nil)
                    // 歌手名可点击跳转艺人页，悬停显示下划线。
                    ArtistCreditLinks(credits: album.artistCredits, fallbackName: album.artist) { artist in
                        model.openArtist(artistID: artist.id, fallbackName: artist.name, artworkURL: nil)
                    }
                    .font(.title3.weight(.semibold))
                    // 类别 · 年 · 杜比全景声 · 无损/高解析度无损，统一用 · 分隔且同一基线。
                    albumMetaRow(album)
                        .padding(.bottom, 10)

                    // 按专辑实际支持的品质显示按钮；都没有时只给「下载专辑（AAC）」。
                    HStack(spacing: 8) {
                        if supportsAtmos(album) {
                            Button {
                                model.enqueueAlbum(album: album, kind: .atmos)
                            } label: {
                                BrandLogoButtonLabel(asset: "SidebarAtmos", title: "杜比全景声", text: "下载杜比全景声")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("只下载支持杜比全景声的曲目")
                        }

                        if supportsLossless(album) {
                            Button {
                                model.enqueueAlbum(album: album, kind: .alac)
                            } label: {
                                BrandLogoButtonLabel(asset: "SidebarLossless", title: losslessTitle(album),
                                                     text: "下载\(losslessTitle(album))")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("只下载支持无损的曲目")
                        }

                        if album.animatedVideoURL != nil {
                            Button {
                                model.enqueue(title: album.name, artist: album.artist,
                                              artworkURL: album.artworkURL, url: albumURL(album),
                                              kind: .animated, includeLyrics: false)
                            } label: {
                                Label("动态插图", systemImage: "square.stack.3d.down.right")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("只下载专辑的动态插图")
                        }

                        // 三种都没有（或只有 AAC）时，给一个兜底下载入口。
                        if !supportsAtmos(album) && !supportsLossless(album) {
                            Button {
                                model.enqueue(title: album.name, artist: album.artist,
                                              artworkURL: album.artworkURL, url: albumURL(album),
                                              kind: .aac, includeLyrics: true)
                            } label: {
                                Label("下载专辑（AAC）", systemImage: "arrow.down.circle")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("下载整张专辑的 AAC")
                        }
                    }

                    // 第二行：下载其他品质 + 检测最高品质。
                    if !album.tracks.isEmpty {
                        HStack(spacing: 8) {
                            Button {
                                model.openAlbumVariants(album: album)
                            } label: {
                                Label("下载其他品质", systemImage: "slider.horizontal.3")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("聚合整张专辑的码率与格式")

                            Button {
                                model.toggleDetectBestQuality()
                            } label: {
                                Label(model.detectBestQuality ? "显示全部音质" : "检测最高品质",
                                      systemImage: model.detectBestQuality ? "eye" : "sparkle.magnifyingglass")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help("隐藏音质标记，直接显示每首歌的最高质量")
                        }
                        .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.leading, albumContentLeading)
            .padding(.bottom, 12)

            if model.isLoadingAlbum {
                ProgressView("正在载入曲目…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else if let error = model.albumError {
                Text(error).font(.callout).foregroundStyle(.secondary).padding(.vertical, 12)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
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
                                if index > 0 { Divider().padding(.leading, 40) }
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
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 2)
                    .padding(.bottom, transportBottomInset)
                }
                .padding(.horizontal, -24)
            }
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
                                                          includeLyrics: false)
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

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(album.otherVersions) { version in
                        Button {
                            // 切换专辑：用叠加过渡，避免整页跳变。
                            withAnimation(AppMotion.transition(reduceMotion: reduceMotion)) {
                                model.openAlbum(collectionID: version.id,
                                                fallbackName: version.name,
                                                fallbackArtist: version.artistName,
                                                artworkURL: version.artworkURL)
                            }
                        } label: {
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
                                Text(version.trackCount > 0 ? "\(version.trackCount) 首歌曲" : " ")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 150, alignment: .leading)
                            }
                            .frame(width: 150)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                // 首项缩进与标题对齐；横向滚动时内容可延伸到栏边缘。
                .padding(.horizontal, 24 + albumContentLeading)
            }
            // 滚动视口延伸到分栏边缘，首项仍与标题对齐。
            .defaultScrollAnchor(.leading)
            .id(album.id)
            .frame(maxWidth: .infinity)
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

        return HStack(alignment: .center, spacing: 3) {
            ForEach(Array(words.enumerated()), id: \.offset) { index, word in
                if index > 0 { Text("·").foregroundStyle(.tertiary) }
                Text(word)
            }
            ForEach(ordered, id: \.self) { badge in
                Text("·").foregroundStyle(.tertiary)
                qualityBadgeView(badge, height: 10)
            }
        }
        .font(.callout.weight(.semibold))
        .foregroundStyle(.secondary)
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
            track: track,
            albumArtist: album.artist,
            showsBestQuality: model.detectBestQuality,
            realQuality: model.bestQualityLabels[track.id],
            badges: qualityBadges(for: track.audioTraits),
            isPlaying: bridge.playingTrackID == track.id,
            play: {
                bridge.play(id: track.id,
                            url: track.url,
                            title: track.title,
                            artist: track.artist,
                            album: album.name,
                            artworkURL: album.artworkURL,
                            trackID: track.id,
                            collectionID: album.id,
                            audioTraits: track.audioTraits)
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
            HStack { VStack(alignment: .leading, spacing: 4) { Text("已下载曲库").font(.title3.weight(.semibold)); Text("\(model.library.count) 个目录 · ~/Music/amdl").font(.caption).foregroundStyle(.secondary) }; Spacer(); Button("刷新", systemImage: "arrow.clockwise") { model.loadLibrary() }.buttonStyle(.bordered) }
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
                    Button("重载", systemImage: "arrow.clockwise") { model.loadConfig() }.buttonStyle(.bordered)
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
        .buttonStyle(.borderedProminent)
        .disabled(!saveConfigNeeded)
        .help("所有字段的改动都会自动写回 config.yaml")
    }

    private var saveConfigNeeded: Bool {
        AMDLConfigCodec.encode(model.config, into: model.configText) != model.configText
    }

    private var modelConfigPath: String { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/amdl/config.yaml").path }
    private var logView: some View { ScrollViewReader { proxy in ScrollView { Text(model.output.isEmpty ? "等待任务…" : model.output).font(.system(size: 12, design: .monospaced)).foregroundStyle(model.output.isEmpty ? .tertiary : .primary).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled).padding(12).id("tail") }.background(.black.opacity(0.035), in: RoundedRectangle(cornerRadius: 8)).onChange(of: model.output) { _, _ in proxy.scrollTo("tail", anchor: .bottom) } }.frame(minHeight: 140, maxHeight: .infinity) }

    private var loginSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Apple Music 登录").font(.title2.weight(.semibold))
            Text("登录信息交由本机 wrapper-lite 处理，并保存在 amdl 的本地登录缓存中。").font(.callout).foregroundStyle(.secondary)
            TextField("Apple Music 账号", text: $model.username).textFieldStyle(.roundedBorder)
            SecureField("密码", text: $model.password).textFieldStyle(.roundedBorder)
            if model.needsTwoFactor {
                VStack(alignment: .leading, spacing: 8) {
                    Label("需要 Apple Music 双重认证", systemImage: "checkmark.shield").font(.callout.weight(.medium))
                    TextField("输入 Apple 验证码", text: $model.twoFactorCode).textFieldStyle(.roundedBorder)
                        .onSubmit { model.submitCode() }
                    Button("提交验证码", systemImage: "arrow.up.circle.fill") { model.submitCode() }
                        .buttonStyle(.borderedProminent).disabled(model.twoFactorCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }.padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if model.loginInProgress { ProgressView().controlSize(.small) }
            if !model.loginStep.isEmpty { Text(model.loginStep).font(.callout).foregroundStyle(model.needsTwoFactor ? .primary : .secondary).fixedSize(horizontal: false, vertical: true) }
            else if !model.statusMessage.isEmpty { Text(model.statusMessage).font(.caption).foregroundStyle(.secondary) }
            if !model.loginDetail.isEmpty { Text(model.loginDetail).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack { Spacer(); Button("关闭") { model.loginPresented = false }.keyboardShortcut(.cancelAction); Button(model.loginInProgress ? "正在登录…" : "登录") { model.login() }.buttonStyle(.borderedProminent).disabled(model.loginInProgress || model.needsTwoFactor) }
        }
        .animation(.easeInOut(duration: 0.22), value: model.needsTwoFactor)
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
                // 音质标记贴在封面右下角，不额外占高度。
                HStack(spacing: 3) {
                    ForEach(badges, id: \.self) { badge in
                        QualityBadgeIcon(badge: badge, height: 9)
                    }
                }
                .padding(5)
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
private struct CategoryAlbumTile: View {
    let album: MusicSearchResult
    var action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
                    .frame(width: proxy.size.width, height: proxy.size.width)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(hovering ? 0.24 : 0),
                            radius: hovering ? 10 : 0, y: hovering ? 4 : 0)
                }
                .aspectRatio(1, contentMode: .fit)

                (Text(album.title) + Text(album.isExplicit ? " 🅴" : ""))
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .foregroundStyle(.primary)
                    .padding(.top, 4)
                if let artist = album.artistName, !artist.isEmpty {
                    Text(artist)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel("\(album.title) \(album.artistName ?? "")")
    }
}

private struct ArtistCreditLinks: View {
    let credits: [MusicArtistCredit]
    let fallbackName: String
    var open: (MusicArtistCredit) -> Void

    var body: some View {
        if credits.isEmpty {
            Text(fallbackName).foregroundStyle(.secondary).lineLimit(1)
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
                            ArtistCreditLabel(name: artist.name)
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
                    ArtistCreditLabel(name: credits.map(\.name).joined(separator: "、"))
                }
                .menuStyle(.borderlessButton)
                .accessibilityLabel("选择艺人")
            }
        }
    }
}

private struct ArtistCreditLabel: View {
    let name: String
    @State private var hovering = false

    var body: some View {
        Text(name)
            .foregroundStyle(.secondary)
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
    var open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Button(action: open) {
                HStack(spacing: 10) {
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

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Text(result.title)
                                .font(usesSongListStyle ? .body : .callout.weight(.semibold))
                                .lineLimit(1)
                            if result.isExplicit {
                                Image(systemName: "e.square.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .accessibilityLabel("含露骨内容")
                            }
                        }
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

            if showsMenu {
                HStack(spacing: 4) {
                    ForEach(badges, id: \.self) { badge in
                        QualityBadgeIcon(badge: badge, height: 19, symbolOnly: true)
                    }
                }
                Menu {
                    Button("播放", systemImage: "play.fill", action: open)
                    if !result.url.isEmpty {
                        Button("复制链接", systemImage: "link") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(result.url, forType: .string)
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis").frame(width: 20, height: 28)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("\(result.title)的更多操作")
            }
        }
    }
}

/// 分类卡片：16:9 封面 + 左下角白色标题，悬停时轻微放大并浮起阴影。
/// 编辑推荐页的卡片：方形封面（艺人为圆形）+ 标题 + 副标题，悬停显示播放键。
private struct CuratorItemCard: View {
    let item: CuratorItem
    var action: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// 音乐视频是 16:9 宽幅，其余按方形处理。
    private var isVideo: Bool { item.kind == .musicVideo }

    /// 卡片高度：艺人圆形略窄，MV 稍矮，其余 140pt。
    private var side: CGFloat {
        if item.isCircular { return 124 }
        if isVideo && !item.isHero { return 120 }
        return 140
    }

    /// 卡片宽度按内容比例：顶部横幅 1000:670，MV 16:9，其余方形。
    private var cardWidth: CGFloat {
        if item.isHero { return (side * 1000 / 670).rounded() }
        if isVideo { return (side * 16.0 / 9.0).rounded() }
        return side
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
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
            .shadow(color: .black.opacity(hovering ? 0.22 : 0),
                    radius: hovering ? 9 : 0, y: hovering ? 3 : 0)

            Text(item.title)
                .font(.callout.weight(.medium))
                .lineLimit(1)
                .frame(width: cardWidth, alignment: item.isCircular ? .center : .leading)
                .padding(.top, 4)

            if !item.subtitle.isEmpty {
                Text(item.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: cardWidth, alignment: item.isCircular ? .center : .leading)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: action)
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
        .accessibilityLabel("\(item.title) \(item.subtitle)")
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
        HStack(spacing: 10) {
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
                    .lineLimit(1)

                if let album = track.collectionName, !album.isEmpty {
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

            ArtistCreditLinks(credits: track.artistCredits, fallbackName: track.artistName ?? "",
                              open: openArtist)
                .font(.callout)
                .frame(width: Self.artistWidth, alignment: .leading)

            HStack(spacing: Self.durationSpacing) {
                ZStack(alignment: .trailing) {
                    Color.clear.accessibilityHidden(true)
                    if showsBestQuality {
                        DetectedQualityLabel(result: realQuality)
                    } else {
                        HStack(spacing: 4) {
                            ForEach(badges, id: \.self) { badge in
                                QualityBadgeIcon(badge: badge, height: 19, symbolOnly: true)
                            }
                        }
                    }
                }
                .frame(width: Self.qualityWidth, height: 28, alignment: .trailing)

                Text(durationText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(width: Self.durationWidth, alignment: .leading)
            }

            Button(action: download) {
                Image(systemName: "arrow.down.circle")
                    .frame(width: Self.actionWidth)
            }
            .buttonStyle(.borderless)
            .help("下载这首歌")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 6)
        .background(hovering ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: play)
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
    }

    private static let artistWidth: CGFloat = 232
    private static let durationWidth: CGFloat = 44
    private static let durationSpacing: CGFloat = 6
    private static let actionWidth: CGFloat = 18

    private static let qualityWidth: CGFloat = 112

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

/// 返回按钮的液态玻璃胶囊：macOS 26 用系统 glassEffect，
/// 更早版本回退到 ultraThinMaterial，并在悬停/按下时补上光泽与缩放反馈。
private struct BrowseGlassBackStyle: ButtonStyle {
    /// 胶囊用于带文字的返回，圆形用于标题栏的图标返回。
    enum Shape { case capsule, circle }

    var shape: Shape = .capsule

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                if #available(macOS 26.0, *) {
                    Color.clear
                        .glassEffect(.regular.interactive(), in: fallbackShape)
                } else {
                    fallbackShape.fill(.ultraThinMaterial)
                }
            }
            .overlay {
                // 顶缘一道细高光，模拟玻璃折射的边缘亮度。
                fallbackShape
                    .stroke(
                        LinearGradient(
                            colors: [.white.opacity(hovering ? 0.55 : 0.35),
                                     .white.opacity(0.06)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.8
                    )
            }
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: configuration.isPressed)
            .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
            .onHover { hovering = $0 }
    }

    private var fallbackShape: AnyShape {
        switch shape {
        case .capsule: AnyShape(Capsule())
        case .circle: AnyShape(Circle())
        }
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
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
        .help("搜索 \(category.name)")
        .accessibilityLabel(category.name)
    }
}

/// 专辑曲目行：同样的悬停行为与下载菜单。
private struct AlbumTrackRow: View {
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
    }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                if isPlaying {
                    NowPlayingBars()
                } else if hovering {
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
            .frame(width: 34, alignment: .trailing)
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
                        .lineLimit(1)
                }
                // 曲目艺人与专辑艺人一致时整行不渲染；用固定高度的容器兜住，
                // 保证有无艺人行的行高完全一致，且不留占位文字。
                if showsTrackArtist {
                    // 合作曲拆开显示，组合名保持完整。
                    Text(MusicSearchResult.splitArtistNames(track.artist).joined(separator: "、"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            // 曲名 + 艺人两行所需高度，固定住。
            .frame(height: 36, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: play)

            // 音质区固定宽度：切换检测模式时不挤动前面的曲名/艺人列。
            ZStack(alignment: .trailing) {
                Color.clear.accessibilityHidden(true)
                if showsBestQuality {
                    DetectedQualityLabel(result: realQuality)
                } else {
                    HStack(spacing: 4) {
                        ForEach(badges, id: \.self) { badge in
                            QualityBadgeIcon(badge: badge, height: 19, symbolOnly: true)
                        }
                    }
                }
            }
            // 宽高都固定，切换检测模式时不改变行高。
            .frame(width: 190, height: 28, alignment: .trailing)
            Text(track.durationText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            // 下载按钮：点击直接弹出悬浮窗（品质 + 歌词 + 元数据）。
            Button(action: openVariants) {
                Image(systemName: "arrow.down.circle")
            }
            .buttonStyle(.borderless)
            .frame(width: 24)
            .help("下载（品质 / 歌词 / 元数据）")
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 7)
        .background(hovering ? Color.primary.opacity(0.06) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6))
        .onHover { hovering = $0 }
        .animation(AppMotion.feedback(reduceMotion: reduceMotion), value: hovering)
    }
}

/// 专辑封面：有动态封面时循环播放 HLS，否则显示高清静态图。
/// 专辑封面：有动态封面时循环播放 HLS，否则显示高清静态图。
/// 静态图用 Image(nsImage:) 渲染 → 跟随 SwiftUI 所有几何变换（包括页面切换动画）。
/// 动态图用 NSViewRepresentable → 只在页面稳定后挂上，避免它跳过过渡。
private struct AlbumArtworkView: View {
    let album: MusicAlbumDetail
    @State private var player: AVPlayer?
    @State private var animatedReady = false
    @State private var allowsPlayerLayer = false
    /// 手动加载的静态封面，用 Image(nsImage:) 渲染。
    /// 不用 AsyncImage：它的图挂在独立 CALayer 上，页面切换时只有边框动、图不动。
    @State private var staticImage: NSImage?

    init(album: MusicAlbumDetail) {
        self.album = album
        // 命中缓存就直接用，切回页面不闪占位图。
        _staticImage = State(initialValue: album.artworkURL.flatMap { AlbumArtworkCache.image(for: $0) })
    }

    var body: some View {
        ZStack {
            if let staticImage {
                Image(nsImage: staticImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.quaternary)
                    Image(systemName: "square.stack").foregroundStyle(.secondary)
                }
            }

            if let player, animatedReady, allowsPlayerLayer {
                AnimatedArtworkPlayer(player: player)
                    .transition(.opacity)
            }
        }
        .frame(width: 180, height: 180)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .animation(.easeInOut(duration: 0.3), value: album.id)
        .animation(.easeInOut(duration: 0.3), value: animatedReady)
        .task(id: album.id) {
            // 切换专辑时同时重置静态图与动态封面，避免残留上一版本。
            allowsPlayerLayer = false
            animatedReady = false
            player?.pause()
            player = nil
            await loadStaticArtwork()
            guard !Task.isCancelled, let url = album.animatedVideoURL else { return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            allowsPlayerLayer = true
            await loadAndPlay(url: url)
        }
        .onDisappear {
            player?.pause()
            player = nil
            animatedReady = false
            allowsPlayerLayer = false
        }
    }

    private func loadStaticArtwork() async {
        // 切换专辑时先清掉旧图，否则会残留上一版本的封面。
        staticImage = nil
        guard let url = album.artworkURL else { return }
        if let cached = AlbumArtworkCache.image(for: url) { staticImage = cached; return }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let image = NSImage(data: data) else { return }
        AlbumArtworkCache.store(image, for: url)
        guard !Task.isCancelled else { return }
        staticImage = image
    }

    @MainActor
    private func loadAndPlay(url: URL) async {
        let item = AVPlayerItem(url: url)
        let created = AVPlayer(playerItem: item)
        created.isMuted = true
        created.actionAtItemEnd = .none
        player = created

        for _ in 0..<40 {
            if Task.isCancelled { return }
            if item.status == .readyToPlay,
               let tracks = item.tracks as [AVPlayerItemTrack]?,
               tracks.contains(where: { $0.assetTrack?.mediaType == .video }),
               created.currentItem?.presentationSize != .zero {
                break
            }
            if item.status == .failed { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard !Task.isCancelled, item.status == .readyToPlay else { return }
        created.play()
        animatedReady = true

        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main
        ) { _ in
            created.seek(to: .zero)
            created.play()
        }
    }
}

/// 静态封面内存缓存：切回页面时立刻有图，不会先闪占位符。
private enum AlbumArtworkCache {
    nonisolated(unsafe) private static let cache = NSCache<NSURL, NSImage>()
    static func image(for url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }
    static func store(_ image: NSImage, for url: URL) { cache.setObject(image, forKey: url as NSURL) }
}

private struct ArtistBanner: View {
    let poster: URL?
    let video: URL?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player: AVPlayer?
    @State private var hasVideoFrame = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle().fill(.quaternary)
                AsyncImage(url: poster) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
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
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
        .task(id: reduceMotion ? nil : video) {
            guard !reduceMotion, let video else { return }
            let item = AVPlayerItem(url: video)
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

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 220, maxHeight: 72, alignment: .center)
                    .transition(.opacity)
            } else {
                Text(name).font(.largeTitle.bold()).lineLimit(2)
                    .transition(.opacity)
            }
        }
        .frame(minHeight: url == nil ? 0 : 72)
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
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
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
        .help(stage?.summary ?? "以杜比全景声播放")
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
