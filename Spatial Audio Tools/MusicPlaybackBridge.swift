import AVFoundation
import Combine
import Foundation
import os
import SwiftUI

/// 解析播放的当前阶段，用于在封面与状态条上展示进度。
enum MusicPlaybackStage: Equatable, Sendable {
    /// 正在向 Apple Music 请求曲目信息。
    case locating
    /// 正在解密/下载音源，percent 为 nil 表示进度未知。
    case downloading(format: String, percent: Int?)
    /// 音源就绪，正在交给播放器。
    case loading

    var summary: String {
        switch self {
        case .locating: "正在查询 Apple Music 曲目信息…"
        case let .downloading(format, percent): percent.map { "正在缓冲 \(format) \($0)%" } ?? "正在请求 \(format) 音源…"
        case .loading: "音源已就绪，正在载入播放器…"
        }
    }

    /// 下载阶段的百分比，其它阶段为 nil。
    var percent: Int? {
        if case let .downloading(_, percent) = self { return percent }
        return nil
    }
}

/// 把下载器搜索结果的曲目直接送进空间音频播放器：
/// 按所选音质拿音源 → 取逐字歌词 → 切到播放器页面并打开歌词面板。
@MainActor
final class MusicPlaybackBridge: ObservableObject {
    static let shared = MusicPlaybackBridge()

    @Published private(set) var preparingID: String?
    /// 当前解析阶段。变化时同步给播放条，让进度条充当缓冲指示器。
    @Published private(set) var stage: MusicPlaybackStage? {
        didSet { syncBufferingProgress() }
    }
    @Published private(set) var failureMessage: String?
    @Published private(set) var lastPlayedTitle: String?
    /// 已经交给播放器、正在播放的曲目 id，列表据此把序号/播放键换成播放指示条。
    @Published private(set) var playingTrackID: String?

    private func syncBufferingProgress() {
        guard let player else { return }
        player.updateBufferingProgress(stage?.percent.map { Double($0) / 100 },
                                       message: stage?.summary)
    }

    private weak var player: PlaybackModel?
    private weak var navigation: WorkspaceNavigation?
    private weak var downloader: AppleMusicDownloadModel?
    private var task: Task<Void, Never>?

    private var queueTask: Task<Void, Never>?
    private var queueLyricsTask: Task<Void, Never>?
    private var selectionObserver: AnyCancellable?
    private var queuedOrigins: [URL: PlaybackOrigin] = [:]

    struct QueueTrack {
        let id: String
        let url: String
        let title: String
        let artist: String?
        let collectionID: String?
        let artworkURL: URL?
        let animatedArtworkURL: URL?
        let audioTraits: [String]
        var portrait: PlaybackModel.PortraitArtwork? = nil
    }

    static func albumQueue(_ album: MusicAlbumDetail) -> [QueueTrack] {
        album.tracks.filter { $0.isPlayable && !$0.isVideo }.map {
            QueueTrack(id: $0.id, url: $0.url, title: $0.title, artist: $0.artist,
                       collectionID: album.id, artworkURL: album.artworkURL,
                       animatedArtworkURL: album.animatedVideoURL ?? album.animatedTallURL,
                       audioTraits: $0.audioTraits,
                       portrait: .init(poster: album.tallPosterURL, video: album.animatedTallURL))
        }
    }

    /// 最近一次播放的来源，供全屏页的三点菜单使用（前往专辑 / 各项下载）。
    struct PlaybackOrigin: Equatable {
        var trackID: String?
        var collectionID: String?
        var trackURL: String
        var albumURL: String?
        var title: String
        var artist: String?
        var artworkURL: URL?
        var audioTraits: [String]

        var albumID: String? {
            if let collectionID, !collectionID.isEmpty { return collectionID }
            guard let albumURL, !albumURL.isEmpty else { return nil }
            return AppleMusicDownloadModel.collectionID(from: albumURL)
        }
    }

    @Published private(set) var origin: PlaybackOrigin?
    @Published private(set) var originFile: URL?

    private let support = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/amdl", isDirectory: true)
    private var configURL: URL { support.appendingPathComponent("config.yaml") }
    /// wrapper-lite 的本地登录缓存目录，token_cache.json 就在这里。
    private var wrapperData: URL { support.appendingPathComponent("wrapper-data", isDirectory: true) }
    private var downloadRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/amdl", isDirectory: true)
    }

    /// 曲目标识 → 已落盘文件，避免重复解析同一首。
    private var resolvedCache: [String: URL] = [:]
    private let playbackCache = FileManager.default.temporaryDirectory
        .appendingPathComponent("SpatialAudioTools-Playback-\(UUID().uuidString)", isDirectory: true)
    private var directlyRequestedLyrics = Set<URL>()

    private var coreURL: URL? {
        guard let bundled = Bundle.main.resourceURL?.appendingPathComponent("AppleMusic/amdl"),
              FileManager.default.isExecutableFile(atPath: bundled.path) else { return nil }
        return bundled
    }

    func attach(player: PlaybackModel, navigation: WorkspaceNavigation,
                downloader: AppleMusicDownloadModel? = nil) {
        self.player = player
        self.navigation = navigation
        selectionObserver = player.$file.removeDuplicates().sink { [weak self] file in
            guard let self else { return }
            self.queueLyricsTask?.cancel()
            self.queueLyricsTask = nil
            guard let file = file?.standardizedFileURL,
                  let source = self.queuedOrigins[file],
                  !self.directlyRequestedLyrics.contains(file) else { return }
            self.originFile = file
            self.origin = source
            self.playingTrackID = source.trackID
            self.loadQueueLyrics(for: file, source: source)
        }
        if let downloader { self.downloader = downloader }
    }

    // Selection covers automatic advances and manual skips, even with no lyrics view mounted.
    private func loadQueueLyrics(for file: URL, source: PlaybackOrigin) {
        guard let player else { return }
        player.appleMusicLyricsErrorFile = nil
        if let cached = player.downloadedLyrics[file] ?? MusicLyricsCache.text(for: file) {
            player.setLyrics(cached, for: file)
            return
        }
        queueLyricsTask = Task { [weak self, weak player] in
            guard let self, !Task.isCancelled else { return }
            let result = await fetchPlaybackLyrics(songID: source.trackID, url: source.trackURL)
            guard !Task.isCancelled, let player, player.file?.standardizedFileURL == file,
                  queuedOrigins[file] == source else { return }
            applyLyrics(result, to: file, player: player)
        }
    }

    private func applyLyrics(_ result: (text: String?, gatewayFailed: Bool), to file: URL, player: PlaybackModel) {
        guard player.files.contains(file) else { return }
        if let text = result.text ?? MusicLyricsCache.text(for: file) ?? Self.readSiblingLyrics(for: file) {
            player.setLyrics(text, for: file)
        } else if result.gatewayFailed, player.file?.standardizedFileURL == file {
            player.appleMusicLyricsErrorFile = file
        }
    }

    private func loadPlaybackArtwork(_ url: URL?, file: URL, player: PlaybackModel) async {
        guard let url else { return }
        if let larger = Self.largerPlaybackArtworkURL(url),
           let image = await AlbumArtworkCache.load(larger),
           !Task.isCancelled, player.files.contains(file) {
            player.setArtwork(image, for: file)
            return
        }
        guard !Task.isCancelled, player.artwork[file] == nil,
              let image = await AlbumArtworkCache.load(url), !Task.isCancelled,
              player.files.contains(file), player.artwork[file] == nil else { return }
        player.setArtwork(image, for: file)
    }

    private static func largerPlaybackArtworkURL(_ url: URL) -> URL? {
        guard url.host?.hasSuffix(".mzstatic.com") == true,
              let size = url.lastPathComponent.prefixMatch(of: #/([0-9]+)x([0-9]+)/#),
              let width = Int(size.1), let height = Int(size.2),
              (1..<1200).contains(max(width, height)), min(width, height) > 0,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        let scale = 1200.0 / Double(max(width, height))
        let suffix = url.lastPathComponent[size.range.upperBound...]
        let filename = "\(Int((Double(width) * scale).rounded()))x\(Int((Double(height) * scale).rounded()))\(suffix)"
        components.path = url.deletingLastPathComponent().path + "/" + filename
        return components.url
    }

    func isPreparing(_ id: String) -> Bool { preparingID == id }
    func stage(for id: String) -> MusicPlaybackStage? { preparingID == id ? stage : nil }

    private static func playbackQuality(for traits: [String]) -> String {
        let traits = traits.map { $0.lowercased() }
        if traits.contains(where: { $0.contains("atmos") || $0.contains("spatial") }) {
            return "atmos"
        }
        return traits.contains(where: { $0.contains("lossless") || $0.contains("hi-res") }) ? "alac" : "aac"
    }

    /// 播放入口按曲目音质选择音源。
    /// `trackID` 是单曲 adamId，`collectionID` 是专辑 adamId——专辑结果用它反查首曲。
    func play(id: String,
              url: String,
              title: String,
              artist: String?,
              album: String?,
              artworkURL: URL?,
              trackID: String?,
              collectionID: String?,
              audioTraits: [String] = [],
              animatedArtworkURL: URL? = nil,
              queue: [QueueTrack]? = nil) {
        guard let player, let navigation else {
            failureMessage = "播放器尚未就绪"
            return
        }
        guard !url.isEmpty else {
            failureMessage = "该条目没有可用的 Apple Music 链接"
            return
        }
        guard let coreURL else {
            failureMessage = "未找到 amdl 核心"
            return
        }

        task?.cancel()
        queueTask?.cancel()
        preparingID = id
        stage = .locating
        failureMessage = nil
        lastPlayedTitle = title
        // 单曲搜索的 URL 是 album 链接带 i= 参数，从里面也能解析出专辑 ID。
        let resolvedCollection = collectionID ?? AppleMusicDownloadModel.collectionID(from: url)
        originFile = nil
        origin = PlaybackOrigin(trackID: trackID, collectionID: resolvedCollection,
                                trackURL: url, albumURL: url,
                                title: title, artist: artist,
                                artworkURL: artworkURL, audioTraits: audioTraits)

        // 立刻把曲目信息与封面推到播放条，用户不必等到下载结束。
        player.beginBuffering(title: title, artist: artist, album: album, artworkURL: artworkURL)
        syncBufferingProgress()

        task = Task { [weak self] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.preparingID = nil
                    self.stage = nil
                    player.endBuffering()
                }
            }
            do {
                // 专辑结果没有 trackId，得先用 collectionId 反查首曲。
                // 单曲结果直接用 trackId，省掉这次网络往返。
                let songID: String?
                if let trackID = trackID ?? Self.adamID(from: url), !trackID.isEmpty {
                    songID = trackID
                } else {
                    songID = await self.firstSongID(collectionID: resolvedCollection)
                }

                // 歌词请求与音源解析并行，互不阻塞。
                async let lyricsTask = self.fetchPlaybackLyrics(songID: songID, url: url)

                let file = try await self.resolveFile(coreURL: coreURL, url: url,
                                                      songID: songID, collectionID: collectionID,
                                                      quality: Self.playbackQuality(for: audioTraits))
                try Task.checkCancellation()

                let lyricsFile = file.standardizedFileURL
                if player.file?.standardizedFileURL == lyricsFile { self.queueLyricsTask?.cancel() }
                let source = PlaybackOrigin(trackID: songID, collectionID: resolvedCollection,
                                            trackURL: url, albumURL: url, title: title, artist: artist,
                                            artworkURL: artworkURL, audioTraits: audioTraits)
                self.queuedOrigins[lyricsFile] = source
                self.origin = source
                self.directlyRequestedLyrics.insert(lyricsFile)
                defer { self.directlyRequestedLyrics.remove(lyricsFile) }
                self.stage = .loading
                navigation.page = .spatialPlayback
                navigation.inspector = .lyrics

                // 把点播时拿到的封面挂到文件上：已下载的老文件常没有内嵌封面，
                // 这条路径保证播放条不出现空白封面。
                if let image = player.bufferingArtwork {
                    player.setArtwork(image, for: file)
                }

                player.appleMusicLyricsErrorFile = nil
                self.originFile = file.standardizedFileURL
                await player.playAppleMusicFile(file)
                try Task.checkCancellation()
                guard player.files.contains(file.standardizedFileURL) else {
                    throw BridgeError.processFailed("音源已缓冲，但播放器无法导入该文件。")
                }
                if let motionURL = PlaybackMetadataReader.adjacentAnimatedArtwork(for: file) ?? animatedArtworkURL {
                    player.setAnimatedArtwork(motionURL, for: file)
                }
                self.playingTrackID = id
                self.preparingID = nil
                self.stage = nil
                player.endBuffering()
                self.cacheQueue(queue, startingAt: songID ?? id, anchor: lyricsFile,
                                collectionID: resolvedCollection, album: album ?? title,
                                artist: artist, artworkURL: artworkURL,
                                coreURL: coreURL, player: player)

                async let artworkTask: Void = self.loadPlaybackArtwork(artworkURL, file: lyricsFile, player: player)
                let lyrics = await lyricsTask
                try Task.checkCancellation()
                self.applyLyrics(lyrics, to: lyricsFile, player: player)
                await artworkTask
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.failureMessage = "《\(title)》\(error.localizedDescription)"
            }
        }
    }

    private func cacheQueue(_ supplied: [QueueTrack]?, startingAt id: String, anchor: URL,
                            collectionID: String?, album: String, artist: String?, artworkURL: URL?,
                            coreURL: URL, player: PlaybackModel) {
        queueTask = Task { [weak self, weak player] in
            guard let self, let player else { return }
            let tracks: [QueueTrack]
            if let supplied {
                tracks = supplied
            } else if let collectionID,
                      let detail = await downloader?.albumForPlayback(id: collectionID, title: album,
                                                                     artist: artist, artworkURL: artworkURL) {
                guard !Task.isCancelled, player.files.contains(anchor) else { return }
                player.portraitArtwork[anchor] = .init(poster: detail.tallPosterURL, video: detail.animatedTallURL)
                tracks = Self.albumQueue(detail)
            } else {
                return
            }
            guard !Task.isCancelled, player.files.contains(anchor),
                  let index = tracks.firstIndex(where: { $0.id == id }) else { return }
            player.portraitArtwork[anchor] = tracks[index].portrait
            var tail = anchor
            // Buffer the songs the listener will hear next before filling in earlier tracks.
            let order = Array(tracks.indices.dropFirst(index + 1)) + Array(tracks.indices.prefix(index).reversed())
            var head = anchor
            var seen: Set<String> = [id]
            for position in order {
                guard !Task.isCancelled, player.files.contains(anchor) else { return }
                let track = tracks[position]
                guard seen.insert(track.id).inserted else { continue }
                do {
                    let file = try await resolveFile(coreURL: coreURL, url: track.url,
                                                     songID: track.id, collectionID: nil,
                                                     quality: Self.playbackQuality(for: track.audioTraits), background: true)
                    try Task.checkCancellation()
                    let after = position > index
                    guard await player.appendCachedAppleMusicTrack(file, relativeTo: after ? tail : head,
                                                                  after: after) else { return }
                    let key = file.standardizedFileURL
                    if after { tail = key } else { head = key }
                    queuedOrigins[key] = PlaybackOrigin(trackID: track.id, collectionID: track.collectionID,
                                                        trackURL: track.url, albumURL: track.url,
                                                        title: track.title, artist: track.artist,
                                                        artworkURL: track.artworkURL, audioTraits: track.audioTraits)
                    player.portraitArtwork[key] = track.portrait
                    await loadPlaybackArtwork(track.artworkURL, file: key, player: player)
                    guard !Task.isCancelled, player.files.contains(key) else { return }
                    if let motion = PlaybackMetadataReader.adjacentAnimatedArtwork(for: file) ?? track.animatedArtworkURL {
                        player.setAnimatedArtwork(motion, for: file)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    continue
                }
            }
        }
    }

    /// 全屏页「前往专辑」：切到下载器页并打开该专辑。
    func goToAlbum() {
        guard let origin, let albumID = origin.albumID else {
            failureMessage = "这首歌曲没有关联的专辑信息"
            return
        }
        navigation?.page = .appleMusicDownload
        downloader?.openAlbum(collectionID: albumID,
                              fallbackName: origin.artist ?? origin.title,
                              fallbackArtist: origin.artist,
                              artworkURL: origin.artworkURL)
    }

    /// 全屏页「下载歌词」：只走歌词，不重复下载音频。
    func downloadCurrent(kind: MusicDownloadJob.Kind) {
        guard let origin else {
            failureMessage = "还没有播放过 Apple Music 曲目"
            return
        }
        let isLyrics = kind == .lyricsPlain || kind == .lyricsLine || kind == .lyricsWord
        let target = isLyrics ? origin.trackURL : (origin.albumID.map { albumLink(id: $0) } ?? origin.trackURL)
        let title = isLyrics ? origin.title : (origin.albumID.flatMap { _ in origin.artist } ?? origin.title)
        downloader?.enqueue(title: title, artist: origin.artist,
                            artworkURL: origin.artworkURL, url: target,
                            kind: kind, includeLyrics: false, lyricsTrackID: isLyrics ? origin.trackID : nil)
        navigation?.page = .appleMusicDownload
    }

    private func albumLink(id: String) -> String {
        let storefront = downloader?.configValue("storefront") ?? "us"
        return "https://music.apple.com/\(storefront)/album/\(id)"
    }

    func dismissFailure() { failureMessage = nil }

    func cleanPlaybackCache() {
        cancel()
        queuedOrigins.removeAll()
        resolvedCache.removeAll()
        try? FileManager.default.removeItem(at: playbackCache)
    }

    func cancel() {
        queueLyricsTask?.cancel()
        queueLyricsTask = nil
        queueTask?.cancel()
        queueTask = nil
        task?.cancel()
        task = nil
        preparingID = nil
        stage = nil
        playingTrackID = nil
        player?.endBuffering()
    }

    nonisolated static func webPlaybackManifest(id: String?, server: String? = nil, enhanced: Bool = false) async throws -> URL {
        struct Response: Decodable {
            struct Payload: Decodable { let m3u8: URL }
            let data: Payload
        }
        let base = server.flatMap { URL(string: $0) } ?? URL(string: "http://127.0.0.1:12340")!
        guard let id, var endpoint = URLComponents(url: base.appendingPathComponent(enhanced ? "m3u8" : "webplayback"),
                                                   resolvingAgainstBaseURL: false) else { throw BridgeError.noOutput }
        endpoint.queryItems = [URLQueryItem(name: "adamId", value: id)]
        guard let url = endpoint.url else { throw BridgeError.noOutput }
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 10))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw BridgeError.noOutput }
        return try JSONDecoder().decode(Response.self, from: data).data.m3u8
    }

    func detectMusicVideo(id: String?, server: String?) async throws -> (video: [Int: String], audio: [String]) {
        let manifest = try await Self.webPlaybackManifest(id: id, server: server)
        let (playlist, playlistResponse) = try await URLSession.shared.data(for: URLRequest(url: manifest, timeoutInterval: 10))
        guard (playlistResponse as? HTTPURLResponse)?.statusCode == 200,
              let master = String(data: playlist, encoding: .utf8) else { throw BridgeError.noOutput }

        let lines = master.split(whereSeparator: \.isNewline)
        var video: [Int: String] = [:]
        for line in lines where line.hasPrefix("#EXT-X-STREAM-INF:") {
            guard let match = line.firstMatch(of: #/RESOLUTION=([0-9]+)x([0-9]+)/#),
                  let height = Int(match.2) else { continue }
            let range = line.firstMatch(of: #/VIDEO-RANGE=([A-Z0-9]+)/#).map { " · " + String($0.1) } ?? ""
            if video[height] == nil { video[height] = "\(match.1) × \(match.2)\(range)" }
        }
        let groups = lines.filter { $0.hasPrefix("#EXT-X-MEDIA:") && $0.contains("TYPE=AUDIO") }
            .compactMap { $0.firstMatch(of: #/GROUP-ID="([^"]+)"/#).map { String($0.1) } }
        let audio = ["atmos", "ac3", "aac"].filter { type in
            groups.contains { group in
                type == "aac" ? group.hasPrefix("audio-stereo-") || group.hasPrefix("audio-HE-stereo-")
                    || group.hasPrefix("audio-HE2-stereo-") : group == "audio-" + type
            }
        }
        guard !video.isEmpty, !audio.isEmpty else { throw BridgeError.noOutput }
        return (video, audio)
    }

    func prepareMusicVideo(id: String?, url: String) async throws -> URL {
        guard let coreURL, !url.isEmpty else { throw BridgeError.noOutput }
        let key = "mv|\(id ?? url)"
        if let cached = resolvedCache[key], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        let file = try await runAmdl(coreURL: coreURL, url: url, quality: "mv")
        try Task.checkCancellation()
        let asset = AVURLAsset(url: file)
        guard try await asset.loadTracks(withMediaType: .video).first != nil,
              try await asset.load(.isPlayable) else { throw BridgeError.noOutput }
        rememberResolvedFile(file, key: key)
        return file
    }

    func pauseAudioForVideo() {
        cancel()
        if let player, !player.paused { player.pause() }
    }

    // MARK: - 音源

    private enum BridgeError: LocalizedError {
        case noOutput
        case lyricsGateway
        case processFailed(String)
        var errorDescription: String? {
            switch self {
            case .lyricsGateway: "歌词服务 /lyrics 返回 502，暂时无法加载歌词。"
            case .noOutput: "未取得可播放的音源文件。"
            case let .processFailed(detail): detail.isEmpty ? "amdl 解析失败" : detail
            }
        }
    }

    /// 解析音源：直接跑 amdl。按所选音质请求音源。
    private func resolveFile(coreURL: URL, url: String,
                             songID: String?, collectionID: String?,
                             quality: String, background: Bool = false) async throws -> URL {
        let key = "\(songID ?? collectionID ?? url)|\(quality)"
        // 同一首重复点击直接复用上次解析结果，避免重复跑进程。
        if let cached = resolvedCache[key], FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }

        // 专辑链接补上 i= 参数，否则 amdl 会把整张专辑全下下来。
        let target = Self.singleTrackURL(url, songID: songID)

        try Task.checkCancellation()
        let format = quality == "atmos" ? "杜比全景声" : quality.uppercased()
        if !background { stage = .downloading(format: format, percent: nil) }
        let file = try await runAmdl(coreURL: coreURL, url: target, quality: quality,
                                     format: background ? nil : format)
        rememberResolvedFile(file, key: key)
        return file
    }

    private func rememberResolvedFile(_ file: URL, key: String) {
        if resolvedCache.count >= 256, resolvedCache[key] == nil, let evicted = resolvedCache.keys.first {
            resolvedCache.removeValue(forKey: evicted)
        }
        resolvedCache[key] = file
    }

    private func runAmdl(coreURL: URL, url: String, quality: String, format: String? = nil) async throws -> URL {
        let directory = playbackCache.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var keepFiles = false
        defer { if !keepFiles { try? FileManager.default.removeItem(at: directory) } }
        let configPath = try makeRuntimeConfig(in: directory)
        defer { try? FileManager.default.removeItem(at: configPath) }
        var args = ["--config", configPath.path, "--json"]
        switch quality {
        case "atmos": args.append("--atmos")
        case "aac": args += ["--aac", "--aac-type", "aac-lc"]
        default: break
        }
        args.append(url)

        let result = try await runProcess(coreURL, args, directory: directory, format: format)
        try Task.checkCancellation()
        let path = result.readyPath ?? Self.parseTrackPath(from: result.stdout)
        if (result.status != 0 || path == nil),
           (result.stdout + result.stderr).contains("lite-server /key returned 502") {
            throw BridgeError.processFailed("无法播放。音源密钥服务 /key 返回 502，请稍后重试。")
        }
        guard result.status == 0 else {
            throw BridgeError.processFailed(Self.lastMeaningfulLine(result.stderr.isEmpty ? result.stdout : result.stderr))
        }
        guard let path else { throw BridgeError.noOutput }
        let file = URL(fileURLWithPath: path, relativeTo: directory).standardizedFileURL
        guard file.resolvingSymlinksInPath().path.hasPrefix(directory.resolvingSymlinksInPath().path + "/"),
              FileManager.default.fileExists(atPath: file.path) else { throw BridgeError.noOutput }
        keepFiles = true
        return file
    }

    /// 为「播放」生成运行时配置。
    /// 关键提速点：注入已缓存的 token，amdl 就会跳过抓取 music.apple.com 的两轮网络请求（约 3 秒）。
    /// 只关掉播放确实用不到的步骤；封面与动态封面必须保留，否则曲库和播放条都没有图。
    private func makeRuntimeConfig(in directory: URL) throws -> URL {
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        let base = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        var values = AMDLConfigCodec.decodeValues(from: base)
        values.exitOnError = true
        values.pathAlac = directory.appendingPathComponent("ALAC").path
        values.pathAtmos = directory.appendingPathComponent("Atmos").path
        values.pathAac = directory.appendingPathComponent("AAC").path
        values.pathMv = directory.appendingPathComponent("MV").path
        if let token = cachedDevToken(), !token.isEmpty {
            values.authorizationToken = token
        }
        // 保留封面与动态封面，但封面不必取 5000×5000 原图——
        // 播放条与播放器只需要中小图，降尺寸能省下明显的下载与解码时间。
        values.artworkEmbed = true
        values.artworkSize = "1400x1400"
        values.artworkSaveAnimated = true
        values.artworkDlForPlaylist = false
        // 歌词由 wrapper-lite 逐字接口单独取，不必让 amdl 再落盘一份。
        values.lyricsSaveFile = false
        values.lyricsEmbed = false
        // 播放不需要转码与修补。
        values.convertAfterDownload = false
        values.alacFix = false

        let source = base.isEmpty ? minimalTemplate() : base
        let encoded = AMDLConfigCodec.encode(values, into: source)
        let tempURL = directory.appendingPathComponent("playback.yaml")
        try encoded.write(to: tempURL, atomically: true, encoding: .utf8)
        return tempURL
    }

    /// wrapper-lite 登录后缓存的开发 token；存在且未过期就能省掉 amdl 的抓取。
    private func cachedDevToken() -> String? {
        let cache = wrapperData.appendingPathComponent("token_cache.json")
        if let data = try? Data(contentsOf: cache),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let token = object["dev_token"] as? String,
           !token.isEmpty,
           Self.isTokenFresh(token) {
            return token
        }
        let plain = wrapperData.appendingPathComponent("DEV_TOKEN")
        if let text = try? String(contentsOf: plain, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, Self.isTokenFresh(trimmed) { return trimmed }
        }
        return nil
    }

    /// 只在 token 明确未过期时才注入；否则留给 amdl 自己抓取，避免 401。
    private static func isTokenFresh(_ token: String) -> Bool {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return false }
        var payload = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let exp = object["exp"] as? TimeInterval else { return false }
        // 留 60 秒余量，避免刚好卡在过期边界。
        return Date().timeIntervalSince1970 < exp - 60
    }

    private func minimalTemplate() -> String {
        if let template = Bundle.main.url(forResource: "config.yaml.example", withExtension: nil, subdirectory: "AppleMusic"),
           let text = try? String(contentsOf: template, encoding: .utf8) { return text }
        return "general:\n  exit-on-error: true\n"
    }

    private static func parseTrackPath(from stdout: String) -> String? {
        struct Track: Decodable { let path: String? }
        for line in stdout.split(whereSeparator: \.isNewline).reversed() {
            let text = line.trimmingCharacters(in: .whitespaces)
            guard text.hasPrefix("["), let data = text.data(using: .utf8) else { continue }
            guard let tracks = try? JSONDecoder().decode([Track].self, from: data) else { continue }
            if let path = tracks.compactMap(\.path).first { return path }
        }
        return nil
    }

    private static func lastMeaningfulLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty } ?? ""
    }

    // MARK: - 逐字歌词

    /// 专辑结果没有 trackId，用 iTunes lookup 反查第一首单曲的 adamId。
    private func firstSongID(collectionID: String?) async -> String? {
        guard let collectionID, !collectionID.isEmpty else { return nil }
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [
            URLQueryItem(name: "id", value: collectionID),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "200"),
        ]
        guard let url = components.url,
              let (data, _) = try? await MusicCatalogRequests.shared.data(for: URLRequest(url: url, timeoutInterval: 10)) else { return nil }
        struct Response: Decodable {
            struct Item: Decodable { let wrapperType: String?; let trackId: Int? }
            let results: [Item]
        }
        guard let decoded = try? JSONDecoder().decode(Response.self, from: data) else { return nil }
        return decoded.results.first { $0.wrapperType == "track" }?.trackId.map(String.init)
    }

    /// 专辑 URL 没有 `i=` 参数时，amdl 会把整张专辑全部下载。
    /// 这里改写成带 `i=` 的单曲 URL，让它只抓这一首。
    private static func singleTrackURL(_ url: String, songID: String?) -> String {
        guard let songID, !songID.isEmpty else { return url }
        // 已经有 i= 就是单曲链接，不必改写。
        if URLComponents(string: url)?.queryItems?.contains(where: { $0.name == "i" }) == true {
            return url
        }
        guard var components = URLComponents(string: url) else { return url }
        var items = components.queryItems ?? []
        items.removeAll { $0.name == "i" }
        items.append(URLQueryItem(name: "i", value: songID))
        components.queryItems = items
        return components.string ?? url
    }

    func lyricsForLocalFile(_ file: URL, metadata: PlaybackTrackMetadata) async -> String? {
        guard queuedOrigins[file.standardizedFileURL] == nil,
              !directlyRequestedLyrics.contains(file.standardizedFileURL),
              file.isFileURL,
              !metadata.title.isEmpty, !metadata.artist.isEmpty,
              let matches = try? await localCatalogMatches(metadata), matches.count == 1 else { return nil }

        for match in matches.prefix(3) {
            guard !Task.isCancelled else { return nil }
            guard let id = match.trackId else { continue }
            if let lyrics = await fetchSyllableLyrics(songID: String(id), url: "") { return lyrics }
        }
        return nil
    }

    private func localCatalogMatches(_ metadata: PlaybackTrackMetadata) async throws -> [MusicSearchResult] {
        let storefront = downloader?.configValue("storefront") ?? "us"
        var components = URLComponents(string: "https://itunes.apple.com/search")!
        components.queryItems = [
            URLQueryItem(name: "term", value: "\(metadata.title) \(metadata.artist)"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "25"),
            URLQueryItem(name: "country", value: storefront),
        ]
        // Search decodes query values as form data, where a bare + means a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = components.url else { throw URLError(.badURL) }
        let (data, response) = try await MusicCatalogRequests.shared.data(for: URLRequest(url: url, timeoutInterval: 8))
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }
        try Task.checkCancellation()

        func normalized(_ value: String?) -> String {
            (value ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
        }

        let title = normalized(metadata.title)
        let artist = normalized(metadata.artist)
        let album = normalized(metadata.album)
        var seen: Set<Int> = []
        let matches = try JSONDecoder().decode(MusicSearchResponse.self, from: data).results.filter {
            guard let id = $0.trackId, normalized($0.trackName) == title,
                  normalized($0.artistName) == artist else { return false }
            return seen.insert(id).inserted
        }
        let exact = matches.filter { !album.isEmpty && normalized($0.collectionName) == album }
        if !exact.isEmpty { return exact }
        // Ignore edition suffixes while retaining the underlying album name.
        func albumName(_ value: String) -> String {
            value.replacingOccurrences(
                of: #"\s*(?:\((?:deluxe(?: edition)?|expanded edition|explicit)\)|-\s*(?:deluxe(?: edition)?|expanded edition|explicit))$"#,
                with: "", options: .regularExpression)
        }
        let sameAlbum = matches.filter { !album.isEmpty && albumName(normalized($0.collectionName)) == albumName(album) }
        return sameAlbum.isEmpty ? matches : sameAlbum
    }

    enum PresentationSyncResult {
        case message(String)
        case chooseVersion([MusicSearchResult])
    }

    func syncPlaybackPresentation(for file: URL, player: PlaybackModel,
                                  version: MusicSearchResult? = nil) async -> PresentationSyncResult {
        let key = file.standardizedFileURL
        let metadata = player.metadata[file]
        var source = queuedOrigins[key] ?? (originFile == key ? origin : nil)
        if source == nil {
            guard let metadata, !metadata.title.isEmpty, !metadata.artist.isEmpty else {
                return .message("缺少歌名或艺人，无法匹配曲目")
            }
            let match: MusicSearchResult
            if let version {
                match = version
            } else {
                let matches: [MusicSearchResult]
                do {
                    matches = try await localCatalogMatches(metadata)
                } catch {
                    return .message(Task.isCancelled ? "" : "Apple Music 曲目搜索失败，请稍后重试")
                }
                guard let first = matches.first else { return .message("Apple Music 未找到同名同艺人的曲目") }
                guard matches.count == 1 else { return .chooseVersion(matches) }
                match = first
            }
            source = PlaybackOrigin(trackID: match.trackId.map(String.init),
                                    collectionID: match.collectionId.map(String.init),
                                    trackURL: match.trackViewUrl ?? "", albumURL: match.collectionViewUrl,
                                    title: match.collectionName ?? metadata.album, artist: metadata.artist,
                                    artworkURL: match.artworkURL, audioTraits: [])
        }
        guard let source, !Task.isCancelled, player.file == file else { return .message("") }

        async let lyrics = fetchPlaybackLyrics(songID: source.trackID, url: source.trackURL)
        async let artwork = refreshPlaybackAlbum(source: source, metadata: metadata)
        let result = await lyrics
        let detail = await artwork
        guard !Task.isCancelled, player.file == file else { return .message("") }

        var updates: [String] = []
        if let text = result.text {
            let incoming = PlaybackLyricsDocument(text)
            let incomingAnnotations = PlaybackLyricsAnnotations(document: incoming)
            let incomingTimed = incoming.cues.contains { !$0.words.isEmpty }
            var existing = player.syncedLyrics[key]
            if existing == nil { existing = try? await PlaybackLyricsReader.readSidecar(file) }
            if existing == nil { existing = player.downloadedLyrics[key] }
            if existing == nil { existing = try? await PlaybackLyricsReader.readFallback(file) }
            guard !Task.isCancelled, player.file == file else { return .message("") }
            let previous = existing.map(PlaybackLyricsDocument.init)
            let previousAnnotations = PlaybackLyricsAnnotations(document: previous)
            if (!(previous?.cues.contains { !$0.words.isEmpty } ?? false) || incomingTimed),
               (!previousAnnotations.translation || incomingAnnotations.translation),
               (!previousAnnotations.pronunciation || incomingAnnotations.pronunciation),
               (previous?.cues.isEmpty != false || !incoming.cues.isEmpty) {
                player.syncedLyrics[key] = text
                player.appleMusicLyricsErrorFile = nil
                updates.append(incomingTimed ? "逐字歌词" : "歌词")
                if incomingAnnotations.translation { updates.append("翻译") }
            }
        }
        if let detail {
            let video = detail.animatedTallURL ?? detail.animatedVideoURL
            if detail.tallPosterURL != nil || video != nil {
                let previous = player.portraitArtwork[key]
                player.portraitArtwork[key] = .init(poster: detail.tallPosterURL ?? previous?.poster,
                                                    video: video ?? previous?.video)
            }
            if let square = detail.animatedVideoURL {
                player.setAnimatedArtwork(square, for: file)
            }
            if video != nil { updates.append("动态封面") }
        }
        if updates.isEmpty {
            return .message(result.gatewayFailed ? "歌词服务暂不可用" : "未找到可用的歌词或封面更新")
        }
        return .message("已同步" + updates.joined(separator: "、"))
    }

    private func refreshPlaybackAlbum(source: PlaybackOrigin, metadata: PlaybackTrackMetadata?) async -> MusicAlbumDetail? {
        guard let albumID = source.albumID else { return nil }
        return await downloader?.albumForPlayback(id: albumID, title: metadata?.album ?? source.title,
                                                 artist: source.artist, artworkURL: source.artworkURL, refresh: true)
    }

    private func fetchSyllableLyrics(songID: String?, url: String) async -> String? {
        await fetchPlaybackLyrics(songID: songID, url: url).text
    }

    private func fetchPlaybackLyrics(songID: String?, url: String) async -> (text: String?, gatewayFailed: Bool) {
        let linkedID = Self.adamID(from: url)
        var gatewayFailed = false
        var fallback: (text: String, rank: Int)?
        for adamID in [songID, linkedID == songID ? nil : linkedID].compactMap({ $0 }) {
            for syllable in [true, false] {
                guard !Task.isCancelled else { return (nil, false) }
                let text: String
                do {
                    text = try await Self.requestLyrics(adamID: adamID, syllable: syllable,
                                                        language: "zh-Hans", server: downloader?.configValue("lite-server"))
                } catch BridgeError.lyricsGateway {
                    gatewayFailed = true
                    continue
                } catch {
                    continue
                }
                let document = PlaybackLyricsDocument(text)
                if document.cues.contains(where: { !$0.words.isEmpty }) { return (text, false) }
                let rank = !document.cues.isEmpty ? 2 : (!document.plainLines.isEmpty ? 1 : 0)
                if rank > (fallback?.rank ?? 0) { fallback = (text, rank) }
            }
        }
        return (fallback?.text, gatewayFailed)
    }

    nonisolated static func requestLyrics(adamID: String, syllable: Bool, language: String,
                                           server: String? = nil) async throws -> String {
        let base = server.flatMap { URL(string: $0) } ?? URL(string: "http://127.0.0.1:12340")!
        guard !adamID.isEmpty,
              var components = URLComponents(url: base.appendingPathComponent("lyrics"),
                                             resolvingAgainstBaseURL: false) else { throw BridgeError.noOutput }
        components.queryItems = [
            URLQueryItem(name: "adamId", value: adamID),
            URLQueryItem(name: "language", value: language),
            URLQueryItem(name: "syllable", value: syllable ? "1" : "0"),
        ]
        guard let url = components.url else { throw BridgeError.noOutput }

        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12))
        let status = (response as? HTTPURLResponse)?.statusCode
        if status == 502 { throw BridgeError.lyricsGateway }
        guard status == 200 else { throw BridgeError.noOutput }

        struct Envelope: Decodable {
            let code: Int?
            let data: Payload?
            struct Payload: Decodable { let lyrics: String? }
        }
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        guard (envelope.code ?? 0) == 0,
              let lyrics = envelope.data?.lyrics?.trimmingCharacters(in: .whitespacesAndNewlines),
              !lyrics.isEmpty else { throw BridgeError.noOutput }
        return lyrics
    }

    nonisolated static func lyricCandidates(for file: URL) -> [URL] {
        let base = file.deletingPathExtension()
        let extensions = ["word.ttml", "ttml", "lrc"]
        var candidates = extensions.map { base.appendingPathExtension($0) }
        if base != file { candidates.append(base) }
        let title = base.lastPathComponent
        if let suffix = title.range(of: #"\s*[(（][^()（）]+[)）]$"#, options: .regularExpression),
           suffix.lowerBound > title.startIndex {
            let short = base.deletingLastPathComponent().appendingPathComponent(String(title[..<suffix.lowerBound]))
            candidates += extensions.map { short.appendingPathExtension($0) }
        }
        return candidates
    }

    nonisolated static func readSiblingLyrics(for file: URL) -> String? {
        guard file.isFileURL else { return nil }
        let base = file.deletingPathExtension()
        for candidate in lyricCandidates(for: file) {
            guard let info = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  info.isRegularFile == true, let size = info.fileSize, size > 0,
                  candidate != base || size <= 8 * 1024 * 1024,
                  let data = try? Data(contentsOf: candidate) else { continue }
            let utf16 = data.starts(with: [0xff, 0xfe]) || data.starts(with: [0xfe, 0xff])
            guard let text = String(data: data, encoding: utf16 ? .utf16 : .utf8),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            if candidate == base || candidate.pathExtension.lowercased() == "ttml" {
                let xml = text.range(of: #"<\s*(?:[\w.-]+:)?tt(?:\s|>)"#, options: .regularExpression) != nil
                guard xml || candidate == base else { continue }
                let document = PlaybackLyricsDocument(text)
                guard !document.cues.isEmpty || (xml && !document.plainLines.isEmpty) else { continue }
            }
            return text
        }
        return nil
    }

    private static func adamID(from url: String) -> String? {
        URLComponents(string: url)?.queryItems?.first { $0.name == "i" }?.value
    }

    // MARK: - 交给播放器

    /// 把文件加入播放队列并立即切到它播放。
    /// PlaybackModel.select 在 metadata 为空时会走异步分类，而 addFiles 在空闲时也会
    /// 自动 select 一次；两次 select 会互相作废 classificationID，导致界面卡在加载。
    /// 因此：已自动选中就直接返回，否则等元数据就绪再 select。
    // MARK: - 进程（流式读取进度）

    private struct ProcessResult {
        let status: Int32
        let stdout: String
        let stderr: String
        var readyPath: String? = nil
    }

    private func runProcess(_ executable: URL, _ arguments: [String],
                            directory: URL, format: String?) async throws -> ProcessResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var env = ProcessInfo.processInfo.environment
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("AppleMusic", isDirectory: true).path ?? ""
        env["PATH"] = "\(bundled):/opt/homebrew/bin:/usr/local/bin:\(env["PATH"] ?? "/usr/bin:/bin")"
        env["SPATIAL_AUDIO_PLAYBACK_READY"] = format == nil ? nil : "1"
        process.environment = env

        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        // amdl 在出错重试等路径会 fmt.Scanln() 等 stdin。GUI 进程的 stdin
        // 永远不会有人写，子进程会挂死并把调用方一起卡住，所以直接给 /dev/null。
        process.standardInput = FileHandle.nullDevice

        let box = OutputBox()
        return try await withCheckedThrowingContinuation { continuation in
            // terminationHandler 与超时都可能结束这次调用，只允许一个赢家。
            let resumed = OSAllocatedUnfairLock(initialState: false)
            let progress = OSAllocatedUnfairLock(initialState: (
                percent: 0, updated: ContinuousClock.now, timeout: Optional<String>.none
            ))
            @Sendable func finish(_ result: Result<ProcessResult, Error>) {
                let already = resumed.withLock { done -> Bool in
                    if done { return true }
                    done = true
                    return false
                }
                guard !already else { return }
                continuation.resume(with: result)
            }

            let outputDrained = DispatchGroup()
            outputDrained.enter()
            outputDrained.enter()

            // amdl 的进度用 \r 原地刷新，必须边读边解析才能看到百分比。
            out.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    outputDrained.leave()
                    return
                }
                box.append(data)
                if format != nil, let path = box.playbackReadyPath {
                    let file = URL(fileURLWithPath: path, relativeTo: directory).resolvingSymlinksInPath()
                    if file.path.hasPrefix(directory.resolvingSymlinksInPath().path + "/"),
                       FileManager.default.fileExists(atPath: file.path) {
                        finish(.success(ProcessResult(status: 0, stdout: "", stderr: "", readyPath: path)))
                        return
                    }
                }
                guard let format, !resumed.withLock({ $0 }),
                      let percent = OutputBox.lastPercent(in: data) else { return }
                progress.withLock {
                    if percent > $0.percent {
                        $0.percent = percent
                        $0.updated = .now
                    }
                }
                Task { @MainActor [weak self] in
                    guard !resumed.withLock({ $0 }),
                          case let .downloading(activeFormat, current) = self?.stage,
                          activeFormat == format, percent >= (current ?? 0) else { return }
                    self?.stage = .downloading(format: format, percent: percent)
                }
            }
            err.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    outputDrained.leave()
                    return
                }
                box.appendError(data)
            }

            @Sendable func clearHandlers() {
                out.fileHandleForReading.readabilityHandler = nil
                err.fileHandleForReading.readabilityHandler = nil
            }

            process.terminationHandler = { [weak self] finished in
                let status = finished.terminationStatus
                outputDrained.notify(queue: .global(qos: .utility)) {
                    if let timeout = progress.withLock({ $0.timeout }) {
                        finish(.failure(BridgeError.processFailed(timeout)))
                    } else {
                        let readyPath = box.playbackReadyPath
                        finish(.success(ProcessResult(status: status, stdout: box.stdout, stderr: box.stderr, readyPath: readyPath)))
                        if format != nil, let readyPath {
                            let file = URL(fileURLWithPath: readyPath, relativeTo: directory).standardizedFileURL
                            Task { @MainActor [weak self] in
                                guard let player = self?.player, player.files.contains(file),
                                      let motionURL = PlaybackMetadataReader.adjacentAnimatedArtwork(for: file) else { return }
                                player.setAnimatedArtwork(motionURL, for: file)
                            }
                        }
                    }
                }
            }
            do {
                try process.run()
            } catch {
                clearHandlers()
                finish(.failure(error))
                return
            }

            let started = ContinuousClock.now
            Task {
                while process.isRunning {
                    try? await Task.sleep(for: .seconds(1))
                    let now = ContinuousClock.now
                    let deadlineReached = now - started >= .seconds(180)
                    let stop = progress.withLock { state -> Bool in
                        if deadlineReached {
                            state.timeout = "音源处理超时（180 秒）。"
                        } else if let format, !resumed.withLock({ $0 }),
                                  now - state.updated >= .seconds(25) {
                            state.timeout = state.percent == 0
                                ? "\(format) 音源在 25 秒内未返回缓冲进度。"
                                : "\(format) 缓冲在 \(state.percent)% 停滞超过 25 秒。"
                        }
                        return state.timeout != nil
                    }
                    guard stop else { continue }
                    if process.isRunning { process.terminate() }
                    try? await Task.sleep(for: .seconds(3))
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    break
                }
            }
        }
    }
}

/// 线程安全的进程输出收集器，同时从进度流里抠百分比。
private final class OutputBox: @unchecked Sendable {
    private let lock = NSLock()
    private var outData = Data()
    private var errData = Data()

    var stdout: String { lock.withLock { String(decoding: outData, as: UTF8.self) } }
    var stderr: String { lock.withLock { String(decoding: errData, as: UTF8.self) } }

    func append(_ data: Data) { lock.withLock { Self.append(data, to: &outData) } }
    func appendError(_ data: Data) { lock.withLock { Self.append(data, to: &errData) } }

    private static func append(_ data: Data, to buffer: inout Data) {
        buffer.append(data)
        if buffer.count > 1024 * 1024 {
            buffer = Data(buffer.suffix(512 * 1024))
        }
    }

    var playbackReadyPath: String? {
        lock.withLock {
            guard let marker = outData.range(of: Data("SPATIAL_AUDIO_READY ".utf8), options: .backwards),
                  let newline = outData[marker.upperBound...].firstIndex(of: 0x0A) else { return nil }
            return try? JSONDecoder().decode(String.self, from: outData[marker.upperBound..<newline])
        }
    }

    static func lastPercent(in data: Data) -> Int? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        var found: Int?
        guard let regex = try? NSRegularExpression(pattern: #"(\d{1,3})%"#) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for match in regex.matches(in: text, range: range) {
            guard let r = Range(match.range(at: 1), in: text), let value = Int(text[r]), value <= 100 else { continue }
            found = value
        }
        return found
    }


}

/// 把拿到的逐字歌词挂到音频文件上，供歌词面板读取。
enum MusicLyricsCache {
    // NSCache synchronizes its own reads and writes.
    nonisolated(unsafe) private static let storage: NSCache<NSURL, NSString> = {
        let cache = NSCache<NSURL, NSString>()
        cache.countLimit = 160
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    static func store(_ text: String, for file: URL) {
        storage.setObject(text as NSString, forKey: file.standardizedFileURL as NSURL, cost: text.utf8.count)
    }

    static func text(for file: URL) -> String? {
        storage.object(forKey: file.standardizedFileURL as NSURL) as String?
    }
}
