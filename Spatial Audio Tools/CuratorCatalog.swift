import SwiftUI

struct CatalogArtworkImage: Hashable {
    let url: URL
    var width: Int? = nil
    var height: Int? = nil

    init?(url: URL) {
        guard url.scheme == "https", url.host?.hasSuffix(".mzstatic.com") == true else { return nil }
        self.url = url
    }

    init?(original dictionary: [String: Any]?, uncropped: Bool = false) {
        guard let dictionary, let template = dictionary["url"] as? String,
              let width = dictionary["width"] as? Int, width > 0,
              let height = dictionary["height"] as? Int, height > 0 else { return nil }
        let format = template.contains(".png/") ? "png" : "jpg"
        var address = template
            .replacingOccurrences(of: "{w}", with: String(width))
            .replacingOccurrences(of: "{h}", with: String(height))
            .replacingOccurrences(of: "{c}", with: "bb")
            .replacingOccurrences(of: "{f}", with: format)
        if uncropped {
            address = address.replacingOccurrences(of: #"(?<=\d)sr(?=\.)"#, with: "bb", options: .regularExpression)
        }
        guard let url = URL(string: address), !address.contains("{") else { return nil }
        self.init(url: url)
        self.width = width
        self.height = height
    }
}

struct CatalogArtworkMotion {
    let square: URL?
    let tall: URL?

    init?(square: URL?, tall: URL?) {
        guard square != nil || tall != nil else { return nil }
        self.square = square
        self.tall = square == tall ? nil : tall
    }
}

/// 编辑推荐页的一个分区（如 Playlists、Hot Tracks、Videos）。
/// 数据取自 music.apple.com 的 curator 页面服务端渲染内容，
/// 打开分类时从 Apple Music 请求并解析。
struct CuratorSection: Identifiable {
    let id: String
    let title: String
    let items: [CuratorItem]
    var seeAllURL: URL? = nil
}

/// 分区内的一张卡片。
struct CuratorItem: Identifiable {
    enum Kind: String {
        case album, playlist, song, musicVideo, artist, radioStation
    }

    let kind: Kind
    let title: String
    let subtitle: String
    let url: String
    /// Apple 侧唯一 id：播放列表是 pl.xxx，其余是数字 id。
    let itemID: String
    /// 完整封面模板，含 `{w}x{h}` 占位符与 Apple 自己的后缀（如 `mv`、`SC.FPESS05`）。
    /// 不能只截到 `/{w}` 之前再用统一后缀，否则视频、艺人图会被换成错误格式。
    let artwork: String
    var coverArtwork: String = ""
    var description: String = ""
    var heading: String = ""
    var audioTraits: [String] = []
    /// 是否属于顶部「新品推荐」大横幅（flowcaseLockup）。这类封面是宽幅图。
    var isHero: Bool = false
    var originalArtwork: CatalogArtworkImage? = nil
    var originalCoverArtwork: CatalogArtworkImage? = nil

    var downloadableCover: CatalogArtworkImage? {
        if isHero { return originalCoverArtwork }
        return originalArtwork ?? artworkURL(side: 500).flatMap(CatalogArtworkImage.init(url:))
    }

    var id: String { "\(kind.rawValue)-\(itemID.isEmpty ? title : itemID)" }

    /// 按目标展示尺寸生成封面地址。
    ///
    /// Apple 的封面有三种比例，写错会把画面拉伸变形（看起来"模糊"）：
    /// - 专辑 / 单曲 / 艺人：1:1 方图
    /// - 播放列表：4:1 横幅
    /// - 音乐视频：16:9，官方推荐 680×382
    func artworkURL(side: CGFloat, scale: CGFloat = 2) -> URL? {
        guard !artwork.isEmpty else { return nil }
        let wanted = Int((side * scale).rounded())

        // 目标尺寸：按内容类型取各自正确的比例。
        let size: (w: Int, h: Int)
        if isHero {
            // 顶部新品横幅 1000×670（约 3:2）。
            size = (1000, 670)
        } else {
            switch kind {
            case .musicVideo:
                // 视频源图 16:9，官方推荐 680×382。
                let w = max(680, wanted * 2)
                size = (w, w * 382 / 680)
            case .playlist:
                // 播放列表封面多为 1:1（Apple 编辑歌单是 4:1 横幅，
                // 但艺人歌单是 1080×1080 方图），统一按方图请求最稳。
                let px = max(1000, wanted)
                size = (px, px)
            default:
                // 专辑 / 单曲 / 艺人 1:1。
                let px = max(1000, wanted)
                size = (px, px)
            }
        }

        // 有占位符就替换；没有则退回追加尺寸。
        // 顶部横幅用 sr：bb 会按源图比例（常为 4:1）返回，sr 才真正裁成 3:2。
        if artwork.contains("{w}") {
            var template = artwork
            if isHero {
                template = template.replacingOccurrences(of: "bb.{f}", with: "sr.{f}")
            }
            return URL(string: template
                .replacingOccurrences(of: "{w}", with: String(size.w))
                .replacingOccurrences(of: "{h}", with: String(size.h))
                .replacingOccurrences(of: "{f}", with: "jpg"))
        }
        return URL(string: "\(artwork)/\(size.w)x\(size.h)bb.jpg")
    }

    func coverArtworkURL(side: CGFloat) -> URL? {
        guard !coverArtwork.isEmpty else { return nil }
        let pixels = String(Int((side * 2).rounded()))
        return URL(string: coverArtwork
            .replacingOccurrences(of: "{w}", with: pixels)
            .replacingOccurrences(of: "{h}", with: pixels)
            .replacingOccurrences(of: "{f}", with: "jpg"))
    }

    /// 艺人卡片用圆形；其余方形。
    var isCircular: Bool { kind == .artist }
}

enum CuratorScraper {
    struct PlaylistTrack {
        let title: String
        let artist: String
        let album: String
        let link: String
    }

    struct PlaylistListing {
        let tracks: [PlaylistTrack]
        let isComplete: Bool
    }

    static func publicCatalogPage(_ address: String, kind: String) -> URL? {
        guard let url = URL(string: address), url.scheme == "https", url.host == "music.apple.com",
              url.pathComponents.dropFirst().dropFirst().first == kind else { return nil }
        return url
    }

    static func fetchPlaylistListing(_ url: URL) async throws -> PlaylistListing {
        let sections = try await detailSections(url)
        let tracks = sections.filter { ($0["itemKind"] as? String) == "trackLockup" }
            .flatMap { $0["items"] as? [[String: Any]] ?? [] }
            .compactMap { track -> PlaylistTrack? in
                guard let title = track["title"] as? String else { return nil }
                let descriptor = track["contentDescriptor"] as? [String: Any]
                let album = (track["tertiaryLinks"] as? [[String: Any]])?.first?["title"] as? String
                return PlaylistTrack(title: title, artist: track["artistName"] as? String ?? "",
                                     album: album ?? "", link: descriptor?["url"] as? String ?? "")
            }
        let count = detailHeader(sections)?["trackCount"] as? Int
        return PlaylistListing(tracks: tracks, isComplete: count.map { $0 == tracks.count } ?? !tracks.isEmpty)
    }

    static func fetchEditorialMotion(_ url: URL) async throws -> CatalogArtworkMotion? {
        let sections = try await detailSections(url)
        guard let header = detailHeader(sections) else { throw URLError(.cannotParseResponse) }
        func video(_ key: String, _ motionKey: String) -> URL? {
            let artwork = header[key] as? [String: Any]
            let dictionary = artwork?["dictionary"] as? [String: [String: Any]]
            return (dictionary?[motionKey]?["video"] as? String).flatMap { URL(string: $0) }
        }
        return CatalogArtworkMotion(square: video("videoArtwork", "motionDetailSquare"),
                                    tall: video("tallVideoArtwork", "motionDetailTall"))
    }

    private static func detailSections(_ url: URL) async throws -> [[String: Any]] {
        guard let html = await fetchHTML(url), let sections = sections(from: html) else {
            throw URLError(.cannotLoadFromNetwork)
        }
        return sections
    }

    private static func detailHeader(_ sections: [[String: Any]]) -> [String: Any]? {
        let header = sections.first { ($0["itemKind"] as? String) == "containerDetailHeaderLockup" }
        return (header?["items"] as? [[String: Any]])?.first
    }

    static func fetchCharts(storefront: String) async -> [CuratorSection]? {
        guard storefront.count == 2, storefront.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
        return await fetch(pageURL: "https://music.apple.com/\(storefront)/new/top-charts")
    }

    static func parseGenreCharts(data: Data) -> [CuratorSection] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = root["results"] as? [String: [[String: Any]]] else { return [] }

        let groups: [(type: String, kind: CuratorItem.Kind, title: String)] = [
            ("songs", .song, "Top Songs"), ("playlists", .playlist, "Top Playlists"),
            ("albums", .album, "Top Albums"), ("music-videos", .musicVideo, "Top Videos"),
        ]
        return groups.compactMap { group in
            let entries = results[group.type]?.first?["data"] as? [[String: Any]] ?? []
            let items = entries.compactMap { entry -> CuratorItem? in
                guard let id = entry["id"] as? String,
                      let attributes = entry["attributes"] as? [String: Any],
                      let title = attributes["name"] as? String else { return nil }
                let artwork = attributes["artwork"] as? [String: Any]
                return CuratorItem(kind: group.kind, title: title,
                                   subtitle: attributes["artistName"] as? String ?? attributes["curatorName"] as? String ?? "",
                                   url: attributes["url"] as? String ?? "", itemID: id,
                                   artwork: artwork?["url"] as? String ?? "",
                                   audioTraits: attributes["audioTraits"] as? [String] ?? [],
                                   originalArtwork: CatalogArtworkImage(original: artwork))
            }
            guard !items.isEmpty else { return nil }
            return CuratorSection(id: group.type, title: localized(group.title), items: items)
        }
    }

    /// 抓取并解析一个 curator 页面；失败返回 nil，由调用方回退。
    static func fetch(pageURL: String) async -> [CuratorSection]? {
        guard let url = URL(string: pageURL),
              let html = await fetchHTML(url) else { return nil }
        return parse(html: html)
    }

    static func fetchPlaylistArtists(id: String, storefront: String) async -> [CuratorItem] {
        for region in storefront == "cn" ? ["cn"] : ["cn", storefront] {
            guard !Task.isCancelled else { return [] }
            guard let base = URL(string: "https://music.apple.com/\(region)/playlist"),
                  let html = await fetchHTML(base.appendingPathComponent(id)),
                  let shelf = sections(from: html)?.first(where: { section in
                      let header = section["header"] as? [String: Any]
                      let item = header?["item"] as? [String: Any]
                      let link = item?["titleLink"] as? [String: Any]
                      let segue = link?["segue"] as? [String: Any]
                      let destination = segue?["destination"] as? [String: Any]
                      let intent = destination?["intent"] as? [String: Any]
                      return intent?["viewKind"] as? String == "featured-artists"
                  }) else { continue }
            var seen = Set<String>()
            let artists = (shelf["items"] as? [[String: Any]] ?? [])
                .compactMap { card(from: $0) }
                .filter { $0.kind == .artist && !$0.itemID.isEmpty && seen.insert($0.itemID).inserted }
            if !artists.isEmpty { return artists }
        }
        return []
    }

    static func fetchBrowseCategories(storefront: String) async -> [BrowseCategory]? {
        let isValidStorefront = storefront.count == 2 && storefront.utf8.allSatisfy { (97...122).contains($0) }
        let storefronts = isValidStorefront && storefront != "cn" ? [storefront, "cn"] : ["cn"]

        // Apple can redirect a storefront's search page to its home page without any category tiles.
        for region in storefronts {
            guard !Task.isCancelled else { return nil }
            if let categories = await browseCategories(in: region) { return categories }
        }
        return nil
    }

    private static func browseCategories(in storefront: String) async -> [BrowseCategory]? {
        guard let url = URL(string: "https://music.apple.com/\(storefront)/search"),
              let html = await fetchHTML(url, reload: true),
              let sections = sections(from: html) else { return nil }

        let categories = sections
            .filter { $0["itemKind"] as? String == "brickLockup" }
            .flatMap { $0["items"] as? [[String: Any]] ?? [] }
            .compactMap(BrowseCategory.init(appleItem:))
        var seen = Set<String>()
        let uniqueCategories = categories.filter { seen.insert($0.id).inserted }
        return uniqueCategories.isEmpty ? nil : uniqueCategories
    }

    private static func fetchHTML(_ url: URL, reload: Bool = false) async -> String? {
        var request = URLRequest(url: url, cachePolicy: reload ? .reloadIgnoringLocalCacheData : .useProtocolCachePolicy, timeoutInterval: 20)
        if reload { request.setValue("no-cache", forHTTPHeaderField: "Cache-Control") }
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/18.5 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        let language = url.pathComponents.dropFirst().first == "cn"
            ? "zh-Hans-CN,zh-Hans;q=0.9"
            : "en-US,en;q=0.9"
        request.setValue(language, forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await MusicCatalogRequests.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { return nil }

        return html
    }

    private static func sections(from html: String) -> [[String: Any]]? {
        guard let json = extractSectionsJSON(html) else { return nil }
        return (try? JSONSerialization.jsonObject(with: json)) as? [[String: Any]]
    }

    /// 从页面 HTML 里取出 sections 并转换为展示模型。
    static func parse(html: String) -> [CuratorSection]? {
        guard let raw = sections(from: html) else {
            return nil
        }

        var sections: [CuratorSection] = []
        for section in raw {
            let itemKind = section["itemKind"] as? String ?? ""
            let items = section["items"] as? [[String: Any]] ?? []
            if itemKind == "headerComponentModel" || items.isEmpty { continue }

            // 每个分区自带 header.item.titleLink.title，这是唯一可靠的名称来源；
            // 早先按 DOM 顺序配对会因为 section 与标题数量不一致而整体错位。
            guard let title = sectionTitle(section), !title.isEmpty else { continue }

            // 顶部新品栏（flowcaseLockup）的封面是宽幅图，需要单独标记。
            let isHeroSection = itemKind == "flowcaseLockup"
            let cards = items.compactMap { card(from: $0, isHero: isHeroSection) }
            guard !cards.isEmpty else { continue }

            let header = section["header"] as? [String: Any]
            let item = header?["item"] as? [String: Any]
            let link = item?["titleLink"] as? [String: Any]
            let url = (link?["url"] as? String).flatMap { URL(string: $0) }
            sections.append(CuratorSection(id: title, title: title, items: cards,
                                           seeAllURL: url?.host == "music.apple.com" && url?.scheme == "https" ? url : nil))
        }

        return sections.isEmpty ? nil : sections
    }

    /// 英文分区名 → 中文名。Apple 的 curator 页面按语言返回不同标题，
    /// 这里统一映射成简体中文，避免中英混排。
    private static let sectionNameMap: [String: String] = [
        "Playlists": "歌单",
        "Artist Playlists": "明星曲目单",
        "New Releases": "最新发行",
        "Latest Releases": "最新发行",
        "Hot Tracks": "热门歌曲",
        "Top Songs": "热门歌曲",
        "City Charts": "城市排行榜",
        "Daily Top 100": "每日 Top 100",
        "Top Playlists": "热门歌单",
        "Top Albums": "热门专辑",
        "Top Videos": "热门音乐视频",
        "Essential Albums": "经典专辑",
        "Artists We Love": "我们喜欢的艺人",
        "Hits by Year": "年度热门作品",
        "Hits by Decade": "年代热门",
        "Videos": "音乐视频",
        "Music Videos": "音乐视频",
        "New Music Videos": "最新音乐视频",
        "Best New Songs": "最佳新歌",
        "Pop Radio": "Pop 电台",
        "Coming Soon": "即将发行",
        "Fitness": "健身",
        "Interviews": "访谈",
        "Pop Around the World": "世界各地流行",
        "Music Video Playlists": "音乐视频歌单",
        "简介": "简介",
    ]

    /// 把分区名转成中文；未收录的保留原名，并把「X in Spatial Audio」统一改写。
    private static func localized(_ title: String) -> String {
        if MusicCatalogRequests.prefersEnglish { return title }
        if let mapped = sectionNameMap[title] { return mapped }
        if title.hasSuffix(" in Spatial Audio") {
            let prefix = String(title.dropLast(" in Spatial Audio".count))
            return "空间音频：\(prefix)"
        }
        return title
    }

    /// 取分区标题：优先 header.item.titleLink.title。
    /// flowcaseLockup（顶部新品栏）没有 header，它的条目自带 heading，
    /// 这里用「新品推荐」作为分区名，保留该栏不被丢弃。
    private static func sectionTitle(_ section: [String: Any]) -> String? {
        if let header = section["header"] as? [String: Any],
           let item = header["item"] as? [String: Any] {
            if let link = item["titleLink"] as? [String: Any],
               let title = link["title"] as? String, !title.isEmpty {
                return localized(title)
            }
            if let title = item["title"] as? String, !title.isEmpty {
                return localized(title)
            }
        }
        if (section["itemKind"] as? String) == "flowcaseLockup" {
            return MusicCatalogRequests.prefersEnglish ? "New Releases" : "新品推荐"
        }
        return nil
    }

    /// 单条 item → 卡片模型。
    private static func card(from item: [String: Any], isHero: Bool = false) -> CuratorItem? {
        guard let descriptor = item["contentDescriptor"] as? [String: Any] else { return nil }
        let rawKind = descriptor["kind"] as? String ?? ""
        let kind: CuratorItem.Kind
        switch rawKind {
        case "album": kind = .album
        case "playlist": kind = .playlist
        case "song": kind = .song
        case "musicVideo", "artistUploadedVideo": kind = .musicVideo
        case "artist": kind = .artist
        case "radioStation": kind = .radioStation
        default: return nil
        }

        let urlString = descriptor["url"] as? String ?? ""

        // 标题：优先 titleLinks[0].title，其次顶层 title（flowcaseLockup 用这种）。
        func text(_ linksKey: String, _ plainKey: String) -> String {
            if let links = item[linksKey] as? [[String: Any]],
               let first = links.first,
               let title = first["title"] as? String, !title.isEmpty {
                return title
            }
            return item[plainKey] as? String ?? ""
        }
        let title = text("titleLinks", "title")
        guard !title.isEmpty else { return nil }
        let subtitle = text("subtitleLinks", "subtitle")

        let artwork = (item["artwork"] as? [String: Any])?["dictionary"] as? [String: Any]
        let coverArtwork = (item["coverArtwork"] as? [String: Any])?["dictionary"] as? [String: Any]

        // id：播放列表取 pl.xxx，其余取 url 末段数字。
        let identifiers = descriptor["identifiers"] as? [String: Any]
        var itemID = identifiers?["storeAdamID"] as? String ?? ""
        if itemID.isEmpty, kind == .playlist {
            if let range = urlString.range(of: #"pl\.[a-f0-9]+"#, options: .regularExpression) {
                itemID = String(urlString[range])
            }
        } else if itemID.isEmpty, let range = urlString.range(of: #"/\d{5,}(?:\?|$)"#, options: .regularExpression) {
            itemID = urlString[range].trimmingCharacters(in: CharacterSet(charactersIn: "/?"))
        }

        return CuratorItem(kind: kind, title: title, subtitle: subtitle,
                           url: urlString, itemID: itemID, artwork: artwork?["url"] as? String ?? "",
                           coverArtwork: coverArtwork?["url"] as? String ?? "",
                           description: item["description"] as? String ?? "",
                           heading: item["heading"] as? String ?? "",
                           isHero: isHero,
                           originalArtwork: CatalogArtworkImage(original: artwork, uncropped: isHero),
                           originalCoverArtwork: CatalogArtworkImage(original: coverArtwork))
    }

    /// 取 `"sections":[ ... ]` 的原始字节，按括号配平截断（跳过字符串内的括号）。
    private static func extractSectionsJSON(_ html: String) -> Data? {
        guard let marker = html.range(of: "\"sections\":[") else { return nil }
        let arrayStart = html.index(before: marker.upperBound)
        var depth = 0
        var inString = false
        var escaped = false
        var index = arrayStart

        while index < html.endIndex {
            let ch = html[index]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else if ch == "\"" {
                inString = true
            } else if ch == "[" {
                depth += 1
            } else if ch == "]" {
                depth -= 1
                if depth == 0 {
                    return String(html[arrayStart...index]).data(using: .utf8)
                }
            }
            index = html.index(after: index)
        }
        return nil
    }

}

/// Shared by browsing, detail navigation and playback metadata lookups.
/// Only public Apple catalog documents are eligible. Never cache media manifests.
actor MusicCatalogRequests {
    static let shared = MusicCatalogRequests()
    typealias Reply = (Data, URLResponse)
    private struct Key: Hashable {
        let url: URL
        let headers: [String: String]
        let policy: UInt
    }
    private struct Entry {
        let reply: Reply
        let saved: ContinuousClock.Instant
    }
    private struct Flight {
        let task: Task<Void, Never>
        var readers: [UUID: CheckedContinuation<Reply, Error>]
    }
    private var flights: [Key: Flight] = [:]
    private var cached: [Key: Entry] = [:]
    private let session: URLSession

    init(session: URLSession = .shared) { self.session = session }

    nonisolated static var prefersEnglish: Bool {
        UserDefaults.standard.string(forKey: "workspace.language") == "en"
    }

    func data(for originalRequest: URLRequest) async throws -> Reply {
        var request = originalRequest
        try Task.checkCancellation()
        guard let url = request.url, url.scheme == "https", request.httpMethod == "GET",
              let host = url.host, ["amp-api.music.apple.com", "api.music.apple.com",
                                    "music.apple.com", "itunes.apple.com"].contains(host),
              host == "music.apple.com" || host == "itunes.apple.com" || url.path.hasPrefix("/v1/catalog/")
        else { return try await session.data(for: request) }

        if Self.prefersEnglish {
            request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
            if host != "itunes.apple.com", var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
                var query = components.queryItems ?? []
                query.removeAll { $0.name == "l" }
                query.append(URLQueryItem(name: "l", value: "en-US"))
                components.queryItems = query
                request.url = components.url ?? url
            }
        }
        let requestToSend = request
        let key = Key(url: requestToSend.url ?? url, headers: request.allHTTPHeaderFields ?? [:], policy: request.cachePolicy.rawValue)
        if let hit = cached[key], hit.saved.duration(to: .now) < .seconds(60) {
            return hit.reply
        }
        cached[key] = nil
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { reader in
                if flights[key] != nil {
                    flights[key]?.readers[id] = reader
                    return
                }
                let task = Task {
                    do {
                        let reply = try await session.data(for: requestToSend)
                        try Task.checkCancellation()
                        finish(key, .success(reply))
                    } catch {
                        if !Task.isCancelled { finish(key, .failure(error)) }
                    }
                }
                flights[key] = Flight(task: task, readers: [id: reader])
            }
        } onCancel: {
            Task { await self.cancel(key, id) }
        }
    }

    private func cancel(_ key: Key, _ id: UUID) {
        guard let reader = flights[key]?.readers.removeValue(forKey: id) else { return }
        reader.resume(throwing: CancellationError())
        if flights[key]?.readers.isEmpty == true {
            flights.removeValue(forKey: key)?.task.cancel()
        }
    }

    private func finish(_ key: Key, _ result: Result<Reply, Error>) {
        guard let flight = flights.removeValue(forKey: key) else { return }
        if case let .success(reply) = result, let http = reply.1 as? HTTPURLResponse,
           http.statusCode == 200, !reply.0.isEmpty, reply.0.count <= 4 * 1024 * 1024,
           key.policy == URLRequest.CachePolicy.useProtocolCachePolicy.rawValue,
           !(http.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased().contains("no-store") {
            cached[key] = Entry(reply: reply, saved: .now)
            var bytes = cached.values.reduce(0) { $0 + $1.reply.0.count }
            while cached.count > 120 || bytes > 24 * 1024 * 1024,
                  let oldest = cached.min(by: { $0.value.saved < $1.value.saved }) {
                cached[oldest.key] = nil
                bytes -= oldest.value.reply.0.count
            }
        }
        for reader in flight.readers.values { reader.resume(with: result) }
    }
}
