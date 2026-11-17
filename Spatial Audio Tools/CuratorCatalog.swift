import SwiftUI

/// 编辑推荐页的一个分区（如 Playlists、Hot Tracks、Videos）。
/// 数据取自 music.apple.com 的 curator 页面服务端渲染内容，
/// amp-api 没有对应端点，所以把结构固化在这里，打开页面零请求、即时显示。
struct CuratorSection: Identifiable {
    let id: String
    let title: String
    let items: [CuratorItem]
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
    /// 是否属于顶部「新品推荐」大横幅（flowcaseLockup）。这类封面是宽幅图。
    var isHero: Bool = false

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

    /// 艺人卡片用圆形；其余方形。
    var isCircular: Bool { kind == .artist }
}

enum CuratorCatalog {
    /// K-Pop 编辑推荐页（对应 music.apple.com/us/curator/apple-music-k-pop/988658197）。
    static let kpop: [CuratorSection] = [
        CuratorSection(id: "__new_in__", title: "新品推荐", items: [
            CuratorItem(kind: .playlist, title: "New in K-Pop", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/new-in-k-pop/pl.a784f95d4f504d579647523ff95433be", itemID: "pl.a784f95d4f504d579647523ff95433be", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/cd/44/8b/cd448b19-93cf-0252-9fda-75911f6e8b87/31612b70-6adb-419d-a37a-a0820c3c1f6d.png"),
        ]),
        CuratorSection(id: "NEW MINI ALBUM", title: "最新迷你专辑", items: [
            CuratorItem(kind: .album, title: "PERFECT STORM - EP", subtitle: "TOMORROW X TOGETHER", url: "https://music.apple.com/us/album/perfect-storm-ep/6815062084", itemID: "6815062084", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/1a/59/1b/1a591be9-368b-232f-4d77-697985fa75d2/8a444360-1c3b-462f-b41c-5e52a6a7a695.png", isHero: true),
            CuratorItem(kind: .album, title: "GOLDEN HOUR : Part.6 - EP", subtitle: "ATEEZ", url: "https://music.apple.com/us/album/golden-hour-part-6-ep/6819932396", itemID: "6819932396", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/75/57/02/75570286-2aa3-e2c4-e319-dd9b7a4aae46/19cbd19c-f255-469f-b42f-908fdb3a154c.png", isHero: true),
            CuratorItem(kind: .playlist, title: "KPOPWRLD: Best of 2026", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/kpopwrld-best-of-2026/pl.df64d6dd79a842aebabdd2d20ec85b9e", itemID: "pl.df64d6dd79a842aebabdd2d20ec85b9e", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/e1/a8/e3/e1a8e305-eb16-7ab4-5df1-299c83d8347d/ae5728b1-8590-4737-88df-ad10df457bc0.png", isHero: true),
            CuratorItem(kind: .playlist, title: "KPOPWRLD", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/kpopwrld/pl.48229b41bbfc47d7af39dae8e8b5276e", itemID: "pl.48229b41bbfc47d7af39dae8e8b5276e", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/dd/dd/10/dddd1054-6966-5651-3289-724c08178ed7/daf2ae39-a903-4314-9021-a59d124fb073.png", isHero: true),
            CuratorItem(kind: .album, title: "S.W.I.S.H. - EP", subtitle: "LNGSHOT", url: "https://music.apple.com/us/album/s-w-i-s-h-ep/6821155823", itemID: "6821155823", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/90/01/db/9001dbf2-c3e2-6ce3-ef4d-0f539fa43dbd/70af5131-d733-494d-bad7-a9883a5297ce.png", isHero: true),
            CuratorItem(kind: .album, title: "DREAM AFTER DREAM", subtitle: "NCT DREAM", url: "https://music.apple.com/us/album/dream-after-dream/6827483714", itemID: "6827483714", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/46/8f/12/468f1221-c3b9-a23e-7adf-f25774b4cfa2/ae9ef320-3f2a-481d-b545-813d1b2a1bf8.png", isHero: true),
            CuratorItem(kind: .album, title: "SUPERSTAR - EP", subtitle: "A2O & A2O SOUL", url: "https://music.apple.com/us/album/superstar-ep/6830057356", itemID: "6830057356", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/f9/98/ea/f998eaf5-e34b-a6a8-f009-47c62c930260/0eaf7b22-255f-4841-ac32-8837ccc5b9d9.png", isHero: true),
            CuratorItem(kind: .album, title: "Lovesick - EP", subtitle: "CHAERYEONG", url: "https://music.apple.com/us/album/lovesick-ep/6823501137", itemID: "6823501137", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/f1/20/38/f1203866-f536-c92d-a3c1-0005d1a54bb3/3922daef-7e06-42bb-a7c9-26e5b5fa30a2.png", isHero: true),
            CuratorItem(kind: .album, title: "Looks Can Kill - EP", subtitle: "IVE", url: "https://music.apple.com/us/album/looks-can-kill-ep/6822422926", itemID: "6822422926", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/81/a6/0c/81a60c37-6de2-d9b0-342c-78adf41720e3/2e7c9a62-7e62-4880-867f-585200d3ada2.png", isHero: true),
            CuratorItem(kind: .album, title: "Strange Muse - EP", subtitle: "NMIXX", url: "https://music.apple.com/us/album/strange-muse-ep/6812956002", itemID: "6812956002", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/56/f6/3b/56f63b45-2eaa-cbeb-8964-191624941691/53c5c15a-21fd-4713-9353-51df26e34eca.png", isHero: true),
            CuratorItem(kind: .album, title: "CRASH - EP", subtitle: "ALLDAY PROJECT", url: "https://music.apple.com/us/album/crash-ep/6812155961", itemID: "6812155961", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/30/b0/e2/30b0e2bd-ab09-e35c-8550-01fa4148172f/688577f8-f1aa-470a-8fd6-96d10250e2e5.png", isHero: true),
            CuratorItem(kind: .playlist, title: "Sing: K-Pop", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/sing-k-pop/pl.eedcf6c827634111bc74c594a9611035", itemID: "pl.eedcf6c827634111bc74c594a9611035", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/a1/25/64/a1256439-7135-6ef4-5bf2-35bfbc8fb3d9/0432b688-a33a-431c-b1ba-7eb598b887d1.png", isHero: true),
            CuratorItem(kind: .playlist, title: "K-Pop in Spatial Audio", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/k-pop-in-spatial-audio/pl.4d2dbe3d55064021870291c2eb29bc72", itemID: "pl.4d2dbe3d55064021870291c2eb29bc72", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/b6/9c/f8/b69cf87c-f1a7-ad62-351e-89cc6b0d9f71/80eabe95-1925-46fa-adb2-d6b68472d921.png", isHero: true),
        ]),
        CuratorSection(id: "Playlists", title: "歌单", items: [
            CuratorItem(kind: .playlist, title: "New in K-Pop", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/new-in-k-pop/pl.a784f95d4f504d579647523ff95433be", itemID: "pl.a784f95d4f504d579647523ff95433be", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/95/ed/bc/95edbc85-6994-6fc2-851f-5e62b2d720ec/2818a03f-9b9d-4747-8545-862deb5b14eb.png"),
            CuratorItem(kind: .playlist, title: "KPOPWRLD", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/kpopwrld/pl.48229b41bbfc47d7af39dae8e8b5276e", itemID: "pl.48229b41bbfc47d7af39dae8e8b5276e", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/c4/4e/5c/c44e5c5e-b974-8b9d-496e-3fc77ec48b85/cabe1ff0-524a-4f8e-861b-a5f4f08c1c9f.png"),
            CuratorItem(kind: .playlist, title: "KPOPWRLD: Best of 2026", subtitle: "Best of 2026", url: "https://music.apple.com/us/playlist/kpopwrld-best-of-2026/pl.df64d6dd79a842aebabdd2d20ec85b9e", itemID: "pl.df64d6dd79a842aebabdd2d20ec85b9e", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/a7/e4/7a/a7e47ad7-5703-7144-3149-0dc5c667f6fe/81857f77-b0f6-48f8-a932-422f2384c671.png"),
            CuratorItem(kind: .playlist, title: "Weekend K-Pop", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/weekend-k-pop/pl.d838905f50af4200a2ebbc614922dee9", itemID: "pl.d838905f50af4200a2ebbc614922dee9", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/7c/1d/bf/7c1dbf56-026c-106a-41f7-8d3cf33f5a45/773365f8-e6e7-431f-b2da-95d1e46f1177.png"),
            CuratorItem(kind: .playlist, title: "Viral K-Pop", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/viral-k-pop/pl.5b7698bbcd01407a92b8457f650bebaf", itemID: "pl.5b7698bbcd01407a92b8457f650bebaf", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/3c/dd/06/3cdd06ac-3eb2-1376-14aa-1f1467985b04/603bbdf0-6a21-4361-aaaf-4bcf46a5a957.png"),
            CuratorItem(kind: .playlist, title: "K-Pop in Spatial Audio", subtitle: "Listen in Spatial Audio", url: "https://music.apple.com/us/playlist/k-pop-in-spatial-audio/pl.4d2dbe3d55064021870291c2eb29bc72", itemID: "pl.4d2dbe3d55064021870291c2eb29bc72", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/68/83/81/688381e5-4168-cd45-b6f8-79973f07e05d/54afaae8-e84b-45f1-8261-ff55d6cccc0b.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Chill", subtitle: "Songs We’re Loving", url: "https://music.apple.com/us/playlist/k-pop-chill/pl.79aa62c2cd4d46e5bdaaa5346e909625", itemID: "pl.79aa62c2cd4d46e5bdaaa5346e909625", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features125/v4/72/5d/d6/725dd639-02bb-7632-374a-ddcf9252245a/U0MtTVMtV1ctSy1Qb3BfQ2hpbGwtQURBTV9JRD0xMzYxNTIxMDcwLnBuZw.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Workout", subtitle: "Apple Music Fitness", url: "https://music.apple.com/us/playlist/k-pop-workout/pl.aef136be308444b1a3305c4bede4dc06", itemID: "pl.aef136be308444b1a3305c4bede4dc06", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features125/v4/dc/7e/e5/dc7ee519-930e-30c4-7bb2-2bbb66fc0cd4/U0MtTVMtV1ctSy1Qb3BfV29ya291dC1BREFNX0lEPTEyMDM1MzgyNTYucG5n.png"),
            CuratorItem(kind: .playlist, title: "KPOPWRLD Videos", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/kpopwrld-videos/pl.9aa6cbb888ca45febda7ef3799da96c4", itemID: "pl.9aa6cbb888ca45febda7ef3799da96c4", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/f8/07/f3/f807f3f1-3cd3-0ca9-f424-b7ccdf1b30ec/38c30ffe-ae8e-4ab6-80e4-341c1620ddb6.png"),
            CuratorItem(kind: .playlist, title: "Sing: K-Pop", subtitle: "Recommended Playlist", url: "https://music.apple.com/us/playlist/sing-k-pop/pl.eedcf6c827634111bc74c594a9611035", itemID: "pl.eedcf6c827634111bc74c594a9611035", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/65/85/8c/65858c42-a934-77c7-afa7-e64067686755/c6f19a1f-7ef3-4b84-8360-b5194d844c7c.png"),
            CuratorItem(kind: .playlist, title: "+82-NEO-POP", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/82-neo-pop/pl.18079ba0e64044c0912bced40dc4d706", itemID: "pl.18079ba0e64044c0912bced40dc4d706", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features115/v4/5a/9b/7b/5a9b7bfd-b98f-2e0e-d14d-a3ea23f078f5/U0MtTVMtV1ctKzgyLU5FTy1QT1AucG5n.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Rewind", subtitle: "Recommended Playlist", url: "https://music.apple.com/us/playlist/k-pop-rewind/pl.fa1e4b518c7244a086390d49aeb65d1e", itemID: "pl.fa1e4b518c7244a086390d49aeb65d1e", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/2d/5d/e2/2d5de2e3-3ef4-8d7d-b173-40dbb42ac755/c1ebeea3-c95c-4081-87b8-408aa82c5592.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Throwback", subtitle: "Recommended Playlist", url: "https://music.apple.com/us/playlist/k-pop-throwback/pl.c43266de1cc742f39c91d6b1f7c9fd88", itemID: "pl.c43266de1cc742f39c91d6b1f7c9fd88", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features115/v4/65/a7/ea/65a7ea35-4c90-389d-27d6-1b3f6937cee4/U0MtTVMtV1ctSy1Qb3BfVGhyb3diYWNrLUFEQU1fSUQ9MTM3MjQxMTUyNC5wbmc.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2025", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2025/pl.161503b34ff7441a949c81bd19525b35", itemID: "pl.161503b34ff7441a949c81bd19525b35", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/7a/36/54/7a3654dc-df98-25ff-db27-1edb21f7818b/4c0d09cf-4a0a-43fa-bf93-fd55bdb2866f.png"),
            CuratorItem(kind: .playlist, title: "Korean TV Drama Hits: 2025", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/korean-tv-drama-hits-2025/pl.26095b22220e4031bb9da62f0971b9a3", itemID: "pl.26095b22220e4031bb9da62f0971b9a3", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/ae/72/1d/ae721d5a-349c-629b-20ff-c8817ffbab64/3671d8d6-ebf0-4e5a-aa65-e84d6fc5da73.png"),
            CuratorItem(kind: .playlist, title: "Korean Ballads", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/korean-ballads/pl.6089d82f985347c6ad34a0e3bf4c3bbc", itemID: "pl.6089d82f985347c6ad34a0e3bf4c3bbc", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features116/v4/49/03/6b/49036bcb-1e09-d252-6200-1da217893e27/128c30be-5851-46ca-9c43-132dcf2df67e.png"),
            CuratorItem(kind: .playlist, title: "KRNB", subtitle: "Apple Music R&B", url: "https://music.apple.com/us/playlist/krnb/pl.cdf9ad3b3181463090fc35231c94505f", itemID: "pl.cdf9ad3b3181463090fc35231c94505f", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features126/v4/3a/c1/b3/3ac1b3ef-a0cf-d524-21d8-f34aa1054dfc/fb475c0f-ccb5-4ea0-8d18-7994d15c9fb7.png"),
            CuratorItem(kind: .playlist, title: "The New Seoul", subtitle: "Apple Music Hip-Hop", url: "https://music.apple.com/us/playlist/the-new-seoul/pl.f114335d7896474590f6a0b678d00e8b", itemID: "pl.f114335d7896474590f6a0b678d00e8b", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features126/v4/e1/46/ec/e146ecac-3709-1baa-4e01-a1fc63b2fc34/1a3503bb-8d92-44f0-b7a5-fd84281c4cb8.png"),
            CuratorItem(kind: .playlist, title: "Korean Hip-Hop Now", subtitle: "Apple Music Hip-Hop", url: "https://music.apple.com/us/playlist/korean-hip-hop-now/pl.7bbc04417c3e4876a9a260e81f9a2c6c", itemID: "pl.7bbc04417c3e4876a9a260e81f9a2c6c", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features115/v4/80/85/15/8085159c-42f6-b048-88f0-02778ce4174f/U0MtTVMtV1ctS29yZWFuX0hpcC1Ib3BfTm93LUFEQU1fSUQ9MTI1ODAzMzY5Ny5wbmc.png"),
            CuratorItem(kind: .playlist, title: "Kool Indie", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/kool-indie/pl.8df10a3246544d35bf15a6589291b142", itemID: "pl.8df10a3246544d35bf15a6589291b142", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features126/v4/3b/e1/d0/3be1d0a5-2ddc-2e54-2631-39c8174b355b/79135a61-be78-495c-af72-52f5fe07559a.png"),
        ]),
        CuratorSection(id: "K-Pop in Spatial Audio", title: "空间音频：K-Pop", items: [
            CuratorItem(kind: .album, title: "GOLDEN HOUR : Part.6 - EP", subtitle: "ATEEZ", url: "https://music.apple.com/us/album/golden-hour-part-6-ep/6819932396", itemID: "6819932396", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/1d/4c/8e/1d4c8e84-ac53-90ed-1dbe-615fdef5b8f1/196874852668.jpg"),
            CuratorItem(kind: .album, title: "PERFECT STORM - EP", subtitle: "TOMORROW X TOGETHER", url: "https://music.apple.com/us/album/perfect-storm-ep/6815062084", itemID: "6815062084", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/a7/8b/7c/a78b7c36-7152-5541-6f0f-5f3182eb7bc1/823375408819_Cover.jpg"),
            CuratorItem(kind: .album, title: "PATHFINDER", subtitle: "AMPERS&ONE", url: "https://music.apple.com/us/album/pathfinder/6832808258", itemID: "6832808258", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/cc/62/36/cc62368c-937b-cdeb-9ae3-4e76b0127c03/8800388628115_cover.jpg"),
            CuratorItem(kind: .album, title: "DREAM AFTER DREAM", subtitle: "NCT DREAM", url: "https://music.apple.com/us/album/dream-after-dream/6827483714", itemID: "6827483714", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/9a/12/b9/9a12b999-8abc-b0c2-ba6e-7729562eaab6/888735957383.png"),
            CuratorItem(kind: .album, title: "SUPERSTAR - EP", subtitle: "A2O & A2O SOUL", url: "https://music.apple.com/us/album/superstar-ep/6830057356", itemID: "6830057356", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/3b/18/ab/3b18ab34-7d32-d62c-a1d5-c15352e3d6ab/888272192056_Cover.jpg"),
            CuratorItem(kind: .album, title: "Lovesick - EP", subtitle: "CHAERYEONG", url: "https://music.apple.com/us/album/lovesick-ep/6823501137", itemID: "6823501137", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/8a/62/74/8a627444-d2e0-7437-9c09-b109cbc06219/8809928956626_Cover.jpg"),
            CuratorItem(kind: .album, title: "S.W.I.S.H. - EP", subtitle: "LNGSHOT", url: "https://music.apple.com/us/album/s-w-i-s-h-ep/6821155823", itemID: "6821155823", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/f4/db/96/f4db96a4-7283-d95b-18dd-56dccc927855/8804775413131.jpg"),
            CuratorItem(kind: .album, title: "2ND EP [NA-GARI] - EP", subtitle: "KEYVITUP", url: "https://music.apple.com/us/album/2nd-ep-na-gari-ep/6826123146", itemID: "6826123146", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/6c/b7/ab/6cb7ab7f-27ed-9238-998d-54780ec238a8/196874911082.jpg"),
            CuratorItem(kind: .album, title: "BREAK EVEN - EP", subtitle: "ILLIT", url: "https://music.apple.com/us/album/break-even-ep/6818511623", itemID: "6818511623", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/b9/40/bf/b940bf84-9f10-15e6-423f-3cdca2bbdd21/823375411949_Cover.jpg"),
            CuratorItem(kind: .album, title: "Looks Can Kill - EP", subtitle: "IVE", url: "https://music.apple.com/us/album/looks-can-kill-ep/6822422926", itemID: "6822422926", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/8d/f3/af/8df3af22-a151-7450-254f-83f9078d9b9c/885288844306.jpg"),
            CuratorItem(kind: .album, title: "Sequence 02: Attraction - EP", subtitle: "AND2BLE", url: "https://music.apple.com/us/album/sequence-02-attraction-ep/6820387055", itemID: "6820387055", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/7b/92/88/7b9288c1-7ee7-6dc7-0fee-0fb9ac8b25e8/FrontCoverImage_1.jpg"),
            CuratorItem(kind: .album, title: "i=!", subtitle: "XLOV", url: "https://music.apple.com/us/album/i/6820808669", itemID: "6820808669", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/f2/be/13/f2be1332-0427-678c-c396-27859c867662/885288870879.jpg"),
            CuratorItem(kind: .album, title: "Strange Muse - EP", subtitle: "NMIXX", url: "https://music.apple.com/us/album/strange-muse-ep/6812956002", itemID: "6812956002", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/48/f1/ab/48f1abb9-adb8-1880-f829-1657fff3e7f3/8809928956848_Cover.jpg"),
            CuratorItem(kind: .album, title: "DREAMSCAPE", subtitle: "JEONGHAN & JOSHUA", url: "https://music.apple.com/us/album/dreamscape/6818441016", itemID: "6818441016", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/17/fa/10/17fa102c-b868-5caa-3647-90356f44485b/823375384984_Cover.jpg"),
            CuratorItem(kind: .album, title: "All Of My Life - The 3rd Mini Album - EP", subtitle: "MAX CHANGMIN", url: "https://music.apple.com/us/album/all-of-my-life-the-3rd-mini-album-ep/6819916816", itemID: "6819916816", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/a3/a9/3f/a3a93f8b-251c-2a4c-9a23-b6421391421f/888735957246.png"),
        ]),
        CuratorSection(id: "New Releases", title: "最新发行", items: [
            CuratorItem(kind: .album, title: "DREAM AFTER DREAM", subtitle: "NCT DREAM", url: "https://music.apple.com/us/album/dream-after-dream/6827483714", itemID: "6827483714", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/9a/12/b9/9a12b999-8abc-b0c2-ba6e-7729562eaab6/888735957383.png"),
            CuratorItem(kind: .album, title: "Lovesick - EP", subtitle: "CHAERYEONG", url: "https://music.apple.com/us/album/lovesick-ep/6823501137", itemID: "6823501137", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/8a/62/74/8a627444-d2e0-7437-9c09-b109cbc06219/8809928956626_Cover.jpg"),
            CuratorItem(kind: .album, title: "BREAK EVEN - EP", subtitle: "ILLIT", url: "https://music.apple.com/us/album/break-even-ep/6818511623", itemID: "6818511623", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/b9/40/bf/b940bf84-9f10-15e6-423f-3cdca2bbdd21/823375411949_Cover.jpg"),
            CuratorItem(kind: .album, title: "Looks Can Kill - EP", subtitle: "IVE", url: "https://music.apple.com/us/album/looks-can-kill-ep/6822422926", itemID: "6822422926", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/8d/f3/af/8df3af22-a151-7450-254f-83f9078d9b9c/885288844306.jpg"),
            CuratorItem(kind: .album, title: "Insomnia - Single", subtitle: "RIIZE", url: "https://music.apple.com/us/album/insomnia-single/6825007529", itemID: "6825007529", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/1d/f4/c8/1df4c8fc-c737-0794-0d5a-e052d4bf1fb9/888735956874.jpg"),
            CuratorItem(kind: .album, title: "Drip - Single", subtitle: "ATEEZ", url: "https://music.apple.com/us/album/drip-single/6819587309", itemID: "6819587309", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/c3/c5/84/c3c5844d-602e-e7b7-1efa-2b6bdddc9141/196874851814.jpg"),
            CuratorItem(kind: .album, title: "DESERVE - Single", subtitle: "BABYMONSTER", url: "https://music.apple.com/us/album/deserve-single/6823611519", itemID: "6823611519", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/e5/57/b5/e557b507-2668-752b-4260-34af04ea0d7b/8809519881528_cover.jpg"),
            CuratorItem(kind: .album, title: "Strange Muse - EP", subtitle: "NMIXX", url: "https://music.apple.com/us/album/strange-muse-ep/6812956002", itemID: "6812956002", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/48/f1/ab/48f1abb9-adb8-1880-f829-1657fff3e7f3/8809928956848_Cover.jpg"),
            CuratorItem(kind: .album, title: "All Of My Life - The 3rd Mini Album - EP", subtitle: "MAX CHANGMIN", url: "https://music.apple.com/us/album/all-of-my-life-the-3rd-mini-album-ep/6819916816", itemID: "6819916816", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/a3/a9/3f/a3a93f8b-251c-2a4c-9a23-b6421391421f/888735957246.png"),
            CuratorItem(kind: .album, title: "I SPY - The 4th Mini Album - EP", subtitle: "NCT WISH", url: "https://music.apple.com/us/album/i-spy-the-4th-mini-album-ep/6816842802", itemID: "6816842802", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/4c/f3/e8/4cf3e846-90a3-a703-b73a-433e82f9ffa5/888735957147.png"),
            CuratorItem(kind: .album, title: "KICK OFF THE WALL Pt. 1", subtitle: "KickFlip", url: "https://music.apple.com/us/album/kick-off-the-wall-pt-1/6815829085", itemID: "6815829085", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/b2/30/9e/b2309eed-9bfe-4047-7240-4d74e6e3b1e8/8809928956572_Cover.jpg"),
            CuratorItem(kind: .album, title: "CRASH - EP", subtitle: "ALLDAY PROJECT", url: "https://music.apple.com/us/album/crash-ep/6812155961", itemID: "6812155961", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/d9/2d/00/d92d00ef-252d-2c80-546f-fabe48bc051d/8800388635953.jpg"),
            CuratorItem(kind: .album, title: "Sour Grapes - EP", subtitle: "NiziU", url: "https://music.apple.com/us/album/sour-grapes-ep/6808478776", itemID: "6808478776", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/7a/09/ae/7a09aeb3-53e7-447f-e1bf-151b46d0d8f1/8809928956732_Cover.jpg"),
        ]),
        CuratorSection(id: "Hot Tracks", title: "热门歌曲", items: [
            CuratorItem(kind: .song, title: "UP", subtitle: "ATEEZ", url: "https://music.apple.com/us/album/up/6819932396?i=6819932404", itemID: "6819932396", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/1d/4c/8e/1d4c8e84-ac53-90ed-1dbe-615fdef5b8f1/196874852668.jpg"),
            CuratorItem(kind: .song, title: "Angel Bite", subtitle: "TOMORROW X TOGETHER", url: "https://music.apple.com/us/album/angel-bite/6815062084?i=6815062086", itemID: "6815062084", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/a7/8b/7c/a78b7c36-7152-5541-6f0f-5f3182eb7bc1/823375408819_Cover.jpg"),
            CuratorItem(kind: .song, title: "NEON", subtitle: "A2O & A2O LITE", url: "https://music.apple.com/us/album/neon/6820428726?i=6820428730", itemID: "6820428726", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/47/9c/af/479caf36-9941-3b8e-51f5-98e761463502/888272190403_Cover.jpg"),
            CuratorItem(kind: .song, title: "ADDICTED", subtitle: "JISOO", url: "https://music.apple.com/us/album/addicted/6827293080?i=6827293082", itemID: "6827293080", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/6e/7d/c6/6e7dc611-3961-7a16-58d6-68c567745703/054391222435.jpg"),
            CuratorItem(kind: .song, title: "You’re Under Arrest", subtitle: "ILLIT", url: "https://music.apple.com/us/album/youre-under-arrest/6818511623?i=6818511627", itemID: "6818511623", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/b9/40/bf/b940bf84-9f10-15e6-423f-3cdca2bbdd21/823375411949_Cover.jpg"),
            CuratorItem(kind: .song, title: "DESERVE", subtitle: "BABYMONSTER", url: "https://music.apple.com/us/album/deserve/6823611519?i=6823611520", itemID: "6823611519", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/e5/57/b5/e557b507-2668-752b-4260-34af04ea0d7b/8809519881528_cover.jpg"),
            CuratorItem(kind: .song, title: "Looks Can Kill", subtitle: "IVE", url: "https://music.apple.com/us/album/looks-can-kill/6822369065?i=6822369089", itemID: "6822369065", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/01/2f/77/012f77a7-f38e-6799-5e8b-16d0756df44d/885288585919.jpg"),
            CuratorItem(kind: .song, title: "Birthday Wish", subtitle: "NMIXX", url: "https://music.apple.com/us/album/birthday-wish/6812956002?i=6812956004", itemID: "6812956002", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/48/f1/ab/48f1abb9-adb8-1880-f829-1657fff3e7f3/8809928956848_Cover.jpg"),
            CuratorItem(kind: .song, title: "GO HARD", subtitle: "MEOVV", url: "https://music.apple.com/us/album/go-hard/6817645174?i=6817645175", itemID: "6817645174", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/0b/bc/7a/0bbc7a76-9441-bc53-21f3-87bf1660c828/8800388636530_Cover.jpg"),
            CuratorItem(kind: .song, title: "ANIMAL", subtitle: "BOYNEXTDOOR", url: "https://music.apple.com/us/album/animal/6806965442?i=6806965445", itemID: "6806965442", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/18/e9/7c/18e97c93-27e9-59f0-7ed5-b2834fc435f4/823375401643_Cover.jpg"),
            CuratorItem(kind: .song, title: "CRASH", subtitle: "ALLDAY PROJECT", url: "https://music.apple.com/us/album/crash/6812155961?i=6812155967", itemID: "6812155961", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music221/v4/d9/2d/00/d92d00ef-252d-2c80-546f-fabe48bc051d/8800388635953.jpg"),
            CuratorItem(kind: .song, title: "FALLEN ANGEL", subtitle: "JENNIE", url: "https://music.apple.com/us/album/fallen-angel/6804046952?i=6804046959", itemID: "6804046952", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music211/v4/27/b0/ed/27b0edf5-ec5e-fb16-0193-298a679e7a50/196874698273.jpg"),
        ]),
        CuratorSection(id: "Artist Playlists", title: "明星曲目单", items: [
            CuratorItem(kind: .playlist, title: "IVE Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/ive-essentials/pl.05437658341b49f3b8e3a4711489cdbe", itemID: "pl.05437658341b49f3b8e3a4711489cdbe", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/04/76/85/047685bd-d197-9bd5-42bc-6e95fc6cca35/ami_U003aidentity_U003a69240dba41883ac416d4effab06e1b2c-2026-10-12T01-22-02.107Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "NMIXX Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/nmixx-essentials/pl.a2e13fc7e2404b6594c2990c59132bf1", itemID: "pl.a2e13fc7e2404b6594c2990c59132bf1", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/5c/90/f6/5c90f641-f908-fe5c-b3b1-71bab3883b34/ami_U003aidentity_U003a84981263043a445cb066935dc2b1cfdc-2026-10-01T14-12-40.156Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "BOYNEXTDOOR Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/boynextdoor-essentials/pl.a7ad306c880a4798822f690336a828cf", itemID: "pl.a7ad306c880a4798822f690336a828cf", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/fa/69/10/fa6910f6-847b-9bbe-3314-51fb1586e9be/ami_U003aidentity_U003a27af73f4eed421c505e1bad9bb8699b8-2026-09-15T03-01-52.891Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "ENHYPEN Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/enhypen-essentials/pl.79a32f7c1f794a7aa2cf287520d1b962", itemID: "pl.79a32f7c1f794a7aa2cf287520d1b962", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/03/2c/bf/032cbfac-3f0d-0cd9-80ae-5d1212830aba/ami_U003aidentity_U003a10c95aa20d0d81e6ef92de6dc4c9bbb6-2026-11-12T08-29-56.099Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "Stray Kids Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/stray-kids-essentials/pl.02ab440bdd554b5589f155ef6e938090", itemID: "pl.02ab440bdd554b5589f155ef6e938090", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/51/7e/08/517e0829-6c2b-67c3-9fb0-ed9a67025bd8/ami-identity-ae24761de3608ee52087a99d0cd83d87-2026-07-16T13-58-09.733Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "Stray Kids 'RUN IT Tour' Set List", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/stray-kids-run-it-tour-set-list/pl.9e5c3cbca2ad46dc9e0f68297564feab", itemID: "pl.9e5c3cbca2ad46dc9e0f68297564feab", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/51/7e/08/517e0829-6c2b-67c3-9fb0-ed9a67025bd8/ami-identity-ae24761de3608ee52087a99d0cd83d87-2026-07-16T13-58-09.733Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "aespa Essentials", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/aespa-essentials/pl.81471eb9f1174950b426105063eee13f", itemID: "pl.81471eb9f1174950b426105063eee13f", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/63/19/22/63192259-ddf7-fad7-02d1-c0efdeb91b7f/ami-identity-a7ba7a1dcf176f3a97d5a241459fcb51-2026-05-27T01-12-33.373Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "ATEEZ Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/ateez-essentials/pl.a0c1795885a0402882d43d5dcff60581", itemID: "pl.a0c1795885a0402882d43d5dcff60581", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/df/2e/e4/df2ee404-c5c7-ca61-db2c-47dd78136701/mzl.jeaxkdik.jpg"),
            CuratorItem(kind: .playlist, title: "LE SSERAFIM Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/le-sserafim-essentials/pl.fe9df85999da4de1a6977099067611f0", itemID: "pl.fe9df85999da4de1a6977099067611f0", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/bc/ac/dd/bcacdd00-d64e-f022-7f73-0623baf2541d/ami-identity-287a577e8436fb5d4109090a2ba96ce7-2026-09-02T15-03-12.500Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "BTS Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/bts-essentials/pl.e5a782b2b5424d1bbd6b5b9ac04d09a0", itemID: "pl.e5a782b2b5424d1bbd6b5b9ac04d09a0", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/3c/8d/87/3c8d8721-24fa-0250-7e00-3f1990ccc0c0/ami-identity-5644914dae79e9896405d9b5b7ac9e89-2026-03-20T04-09-55.932Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "BTS World Tour ARIRANG Set List", subtitle: "Set List: BTS", url: "https://music.apple.com/us/playlist/bts-world-tour-arirang-set-list/pl.93a821b81c0d4e1c91afca23a8ee3b08", itemID: "pl.93a821b81c0d4e1c91afca23a8ee3b08", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/3c/8d/87/3c8d8721-24fa-0250-7e00-3f1990ccc0c0/ami-identity-5644914dae79e9896405d9b5b7ac9e89-2026-03-20T04-09-55.932Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "BTS Video Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/bts-video-essentials/pl.52b9128aef014164a045a56c507f6a3b", itemID: "pl.52b9128aef014164a045a56c507f6a3b", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/3c/8d/87/3c8d8721-24fa-0250-7e00-3f1990ccc0c0/ami-identity-5644914dae79e9896405d9b5b7ac9e89-2026-03-20T04-09-55.932Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "RIIZE Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/riize-essentials/pl.a158f1959d964d0b921d443577928995", itemID: "pl.a158f1959d964d0b921d443577928995", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/95/cf/7d/95cf7df9-5b96-90b6-12b4-55556e3a5b9a/ami_U003aidentity_U003a71a5a9f1b170c509d420e807f0643620-2026-10-25T15-13-41.994Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "BLACKPINK Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/blackpink-essentials/pl.c8eeb58d79ff4900af69c72315c7de61", itemID: "pl.c8eeb58d79ff4900af69c72315c7de61", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/72/0c/7d/720c7d75-dff0-97ac-ec79-6639c616412c/ami-identity-2d9111efdb30d9928ef6b549bcef0daf-2026-02-27T04-58-11.825Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "KISS OF LIFE Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/kiss-of-life-essentials/pl.7b00831b8e8a479990feab8fa7b41bf2", itemID: "pl.7b00831b8e8a479990feab8fa7b41bf2", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/a3/a6/7a/a3a67af7-ad59-201a-7b07-c6e488bb8958/mzl.cjdfbivg.jpg"),
            CuratorItem(kind: .playlist, title: "TWICE Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/twice-essentials/pl.ec3314b481db4e3aa5ca954da387dc42", itemID: "pl.ec3314b481db4e3aa5ca954da387dc42", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/28/ae/dd/28aedd23-e6b2-a098-7de9-0bb61d39c1e9/ami-identity-cd0f1d20c8c852a423f4fcf92fac6ef7-2025-10-01T01-27-03.056Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "NCT DREAM Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/nct-dream-essentials/pl.6846c8de7157488399d429b60c09fc5a", itemID: "pl.6846c8de7157488399d429b60c09fc5a", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/b7/96/fe/b796feba-6201-a30e-9dd3-931c97271a1b/ami_U003aidentity_U003a4aa15572d79c4e920f9ca25e883000b4-2026-11-02T03-28-23.196Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "SEVENTEEN Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/seventeen-essentials/pl.1f9725b9ade44c51802ee14ddcd975dc", itemID: "pl.1f9725b9ade44c51802ee14ddcd975dc", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/d2/cd/37/d2cd376a-21cd-21ec-1103-94ff2b72e209/ami-identity-5829cedb9e5c37a8d52c3c45fed51941-2025-09-18T05-40-28.920Z_cropped.png"),
            CuratorItem(kind: .playlist, title: "ITZY Essentials", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/itzy-essentials/pl.2d51a3cbb48e4f2a9d6462984eff3da7", itemID: "pl.2d51a3cbb48e4f2a9d6462984eff3da7", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/87/d6/06/87d606ab-aaf4-c300-40fa-087e4cb3ecbf/file_cropped.png"),
            CuratorItem(kind: .playlist, title: "TAEYEON Essentials", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/taeyeon-essentials/pl.dbb8056a500b41f7a213daa806f6124c", itemID: "pl.dbb8056a500b41f7a213daa806f6124c", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/d1/5f/e2/d15fe267-24c7-9c64-0511-31c2331bf496/ami-identity-fd696571638a8434db5153af25490f51-2025-11-20T06-04-42.274Z_cropped.png"),
        ]),
        CuratorSection(id: "Videos", title: "音乐视频", items: [
            CuratorItem(kind: .musicVideo, title: "WATCH ME", subtitle: "K/DA, League of Legends Music, Mimi Webb & Sophie Powers", url: "https://music.apple.com/us/music-video/watch-me/6826452328", itemID: "6826452328", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video221/v4/af/24/39/af24395f-66e8-21d0-472b-b6c2a099446e/Joba0f318c5-cc89-47be-856c-ddafdd9c7938-250305849-PreviewImage_preview_image_124066_video_sdr-Time1792809816568.png"),
            CuratorItem(kind: .musicVideo, title: "TRICKY GRLS", subtitle: "UNCHILD", url: "https://music.apple.com/us/music-video/tricky-grls/6830125252", itemID: "6830125252", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video211/v4/a0/cf/93/a0cf93ac-b7ba-b3ec-5c6a-03c941e1d0b1/8804775413896_KRA382691441.jpg"),
            CuratorItem(kind: .musicVideo, title: "Boogie Woogie", subtitle: "NCT DREAM", url: "https://music.apple.com/us/music-video/boogie-woogie/6832473988", itemID: "6832473988", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video221/v4/8a/3b/c2/8a3bc21d-217b-4716-f64e-c3a59f35ab06/KRZ262600361.jpg"),
            CuratorItem(kind: .musicVideo, title: "Birthday Wish", subtitle: "NMIXX", url: "https://music.apple.com/us/music-video/birthday-wish/6825796418", itemID: "6825796418", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video221/v4/7c/9b/62/7c9b6276-d7dc-f526-ab60-7f7c5ae5b82f/8809928956152.jpg"),
            CuratorItem(kind: .musicVideo, title: "CRASH", subtitle: "ALLDAY PROJECT", url: "https://music.apple.com/us/music-video/crash/6816890124", itemID: "6816890124", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video211/v4/23/55/d3/2355d38f-3c58-2262-8048-61aff8a22714/ticket.gicpzsvw.jpg"),
            CuratorItem(kind: .musicVideo, title: "Kick Off The Wall (feat. iann dior)", subtitle: "KickFlip", url: "https://music.apple.com/us/music-video/kick-off-the-wall-feat-iann-dior/6819725196", itemID: "6819725196", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video211/v4/ca/f8/cf/caf8cf27-d3b4-aefd-70c0-1afdc6fd6461/8809928956534.jpg"),
            CuratorItem(kind: .musicVideo, title: "TALK", subtitle: "ALLDAY PROJECT", url: "https://music.apple.com/us/music-video/talk/6814390734", itemID: "6814390734", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video221/v4/3e/03/da/3e03daed-d235-6715-33a8-e7e87bede769/ticket.itokxccd.jpg"),
            CuratorItem(kind: .musicVideo, title: "DO IT LIKE THIS", subtitle: "ALLDAY PROJECT", url: "https://music.apple.com/us/music-video/do-it-like-this/6815494917", itemID: "6815494917", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video221/v4/45/4c/9e/454c9e4e-8c6a-c322-18e1-e2f3798ce452/ticket.cznsoyvu.jpg"),
            CuratorItem(kind: .musicVideo, title: "Puzzle Piece", subtitle: "KickFlip", url: "https://music.apple.com/us/music-video/puzzle-piece/6815554994", itemID: "6815554994", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video221/v4/06/ae/5b/06ae5b8c-d75b-6d96-ca10-660f41c4acce/8809928956541.jpg"),
            CuratorItem(kind: .musicVideo, title: "wyd?", subtitle: "82MAJOR", url: "https://music.apple.com/us/music-video/wyd/6813034536", itemID: "6813034536", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video221/v4/b9/7a/2c/b97a2c88-dd3d-5822-cc51-e06731e8cd38/8804775411748_KRA382691269.jpg"),
            CuratorItem(kind: .musicVideo, title: "FALLEN ANGEL", subtitle: "JENNIE", url: "https://music.apple.com/us/music-video/fallen-angel/6806066238", itemID: "6806066238", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video211/v4/0d/a0/8d/0da08d26-2232-1507-4a58-dc9ce40daabd/1968747351520101.jpg"),
            CuratorItem(kind: .musicVideo, title: "GRLS", subtitle: "TUIDE", url: "https://music.apple.com/us/music-video/grls/6798833486", itemID: "6798833486", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video211/v4/e9/da/f2/e9daf25e-cfb5-aa23-f16f-9fcae0e6ed2e/Job0ddfa46c-5cfb-4dd5-8cca-0a3effaa5ae2-238333358-PreviewImage_preview_image_14133_video_sdr-Time1786055343367.png"),
            CuratorItem(kind: .musicVideo, title: "Pop Off Pop Off", subtitle: "KiiiKiii", url: "https://music.apple.com/us/music-video/pop-off-pop-off/6799894411", itemID: "6799894411", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Video211/v4/95/33/1a/95331ab1-97db-2ab9-3c7b-9076e8b45f7e/Job471263df-f316-44ca-818c-7faacf58916e-238767906-PreviewImage_preview_image_9000_video_sdr-Time1786357309674.png"),
        ]),
        CuratorSection(id: "Hits by Year", title: "年度热门作品", items: [
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2025", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2025/pl.161503b34ff7441a949c81bd19525b35", itemID: "pl.161503b34ff7441a949c81bd19525b35", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/7a/36/54/7a3654dc-df98-25ff-db27-1edb21f7818b/4c0d09cf-4a0a-43fa-bf93-fd55bdb2866f.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2024", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2024/pl.b3c079fea5704332baed562d8f90d3a8", itemID: "pl.b3c079fea5704332baed562d8f90d3a8", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/00/a0/e1/00a0e1d4-d71b-3773-e2fe-4e7199ec288a/008229ea-53cb-40fa-8f2a-dda012421db2.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2023", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2023/pl.27ef9ad4441e411685fb4a1780554242", itemID: "pl.27ef9ad4441e411685fb4a1780554242", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/c1/54/d4/c154d41f-d98f-a9a5-860a-2664240106ca/21f8c7b4-db07-4f8e-b85b-5708276b1fd2.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2022", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/k-pop-hits-2022/pl.af114658b52544f2a9aa4c6920e16352", itemID: "pl.af114658b52544f2a9aa4c6920e16352", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/8d/d9/9b/8dd99b78-ed36-b51c-2864-809cec78cac7/e48c31fe-59f5-46ed-985a-c6a959f6621c.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2021", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2021/pl.bfabe2bda0d649f087c145fc6cf8f3df", itemID: "pl.bfabe2bda0d649f087c145fc6cf8f3df", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/9c/06/2c/9c062c74-2d42-688e-d77d-9a52b78c6d3e/67794b5d-304b-4f30-9b71-1ce2eb363168.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2020 ", subtitle: "Apple Music", url: "https://music.apple.com/us/playlist/k-pop-hits-2020/pl.66efe4994b0043dca749fe93a6b4d354", itemID: "pl.66efe4994b0043dca749fe93a6b4d354", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/b3/6a/e7/b36ae7bb-77ab-fcb0-eafb-c49eb3ab6a6b/5e416966-bb95-4313-a045-e113bf647d7c.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2019", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2019/pl.2b6a604f99504e7abca0d0e9e967c2ed", itemID: "pl.2b6a604f99504e7abca0d0e9e967c2ed", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/a1/f2/9e/a1f29e92-7155-92d9-94e2-2451999b8862/8f55935b-fe04-44ec-ade6-b96f97bb087e.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2018", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2018/pl.70ffac3c74584226a85c0635d8e495a1", itemID: "pl.70ffac3c74584226a85c0635d8e495a1", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features112/v4/06/26/02/0626028d-b3b3-797e-72de-ff439e30ec34/97b4733a-2261-45c5-9969-4fd293705211.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2017", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2017/pl.db349869c368476bb18bf4e0489bf0f5", itemID: "pl.db349869c368476bb18bf4e0489bf0f5", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/7d/13/fd/7d13fdf2-c314-be5f-d03e-f1a088911a42/afc7caa0-6c6c-4b1b-9df6-a3350744882c.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2016", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2016/pl.f173cf0a920f43e29e4f687bb6b44cf6", itemID: "pl.f173cf0a920f43e29e4f687bb6b44cf6", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/84/43/da/8443dadd-66aa-4118-feb5-e53d2ee0aba9/3f3810b2-7090-4a7c-ac3f-909f6ae6419e.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2015", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2015/pl.56000fe2b49c4111bed5d2df996f78c1", itemID: "pl.56000fe2b49c4111bed5d2df996f78c1", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features112/v4/86/85/6d/86856df4-c37e-4d7f-d8c1-bd89720fff61/503d5c1f-f7fb-42ed-b9ac-e88cc2b3d048.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits 2014", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2014/pl.9a701229441a489baf4c7656a0da8135", itemID: "pl.9a701229441a489baf4c7656a0da8135", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features112/v4/d5/7c/1e/d57c1e16-05f6-10bd-0151-074ae374a87d/5ced59ab-8b22-42a0-b7ef-7f89ecbd8c9a.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2013", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2013/pl.a1f8c1df78ef433aaf503f804eb7fdf1", itemID: "pl.a1f8c1df78ef433aaf503f804eb7fdf1", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/e5/c7/43/e5c74342-751b-f9e2-860a-68d9e59477bc/50cf5211-4274-4724-b3c7-44e713315c7f.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2012", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2012/pl.dab62c11c9a7412b880dd60a440884ef", itemID: "pl.dab62c11c9a7412b880dd60a440884ef", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/b5/c2/7c/b5c27c5c-07c9-a861-724a-8deb118276e3/88e0df78-6d29-4a23-a0f8-44ae76f8f94e.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2011", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2011/pl.2f241a6b03d14afb9a65d7ef6be4e473", itemID: "pl.2f241a6b03d14afb9a65d7ef6be4e473", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features112/v4/50/30/a4/5030a47d-7666-0255-5f28-2cc81cbdd839/e5054a28-d1be-4642-b595-034eb1f1816f.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2010", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2010/pl.2f7aaa8307ba4a0e892fa2e3b68255cf", itemID: "pl.2f7aaa8307ba4a0e892fa2e3b68255cf", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features112/v4/83/78/5b/83785bc6-43cc-d482-c276-5b595ddcb7c8/cfe8fd97-8e43-4b53-84a0-ff6ec90f4d58.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2009", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2009/pl.a11b2499453a49209daf4ba27932539a", itemID: "pl.a11b2499453a49209daf4ba27932539a", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features112/v4/db/5c/30/db5c30d6-7602-b75f-0c0a-e781fc547555/2ce571a4-8f71-4dad-8e36-5cfdc484f8b1.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2008", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2008/pl.42a45aa3967a43948de90193aac74848", itemID: "pl.42a45aa3967a43948de90193aac74848", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features112/v4/ad/b1/3d/adb13d62-0cdb-de33-c7e5-d7380efbea2c/007b85fd-e0d0-4bbf-ab40-7a198e63628e.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2007", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2007/pl.142ca3873af84d06ba5bd6701ecc8b04", itemID: "pl.142ca3873af84d06ba5bd6701ecc8b04", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/bb/59/97/bb5997e6-ad07-64c4-8c86-19577b293aaa/fb024701-5866-4617-88da-2bdc1cfd6ebc.png"),
            CuratorItem(kind: .playlist, title: "K-Pop Hits: 2006", subtitle: "Apple Music K-Pop", url: "https://music.apple.com/us/playlist/k-pop-hits-2006/pl.8d73531cf25b4bb68e673d54e0c28c27", itemID: "pl.8d73531cf25b4bb68e673d54e0c28c27", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features122/v4/7f/7a/b6/7f7ab6ef-1cdc-4cae-dd25-bcbbe859764d/29c79588-b6d4-43bf-a238-0ec334ef00cf.png"),
        ]),
        CuratorSection(id: "Essential Albums", title: "经典专辑", items: [
            CuratorItem(kind: .album, title: "Love Yourself 結 'Answer'", subtitle: "BTS", url: "https://music.apple.com/us/album/love-yourself-%E7%B5%90-answer/1598730614", itemID: "1598730614", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music126/v4/ff/00/2c/ff002c29-6da9-1a26-16b3-282a73180366/192562871591_Cover.jpg"),
            CuratorItem(kind: .album, title: "THE ALBUM", subtitle: "BLACKPINK", url: "https://music.apple.com/us/album/the-album/1533894050", itemID: "1533894050", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music125/v4/c3/64/46/c364465f-6271-8aae-93a8-b9979d2befe5/20UMGIM82075.rgb.jpg"),
            CuratorItem(kind: .album, title: "Palette", subtitle: "IU", url: "https://music.apple.com/us/album/palette/1229073300", itemID: "1229073300", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music123/v4/94/ec/24/94ec2442-5add-d1ca-5eba-37f1298abfbc/cover_KM0005225_1.jpg"),
            CuratorItem(kind: .album, title: "MAP OF THE SOUL : 7", subtitle: "BTS", url: "https://music.apple.com/us/album/map-of-the-soul-7/1599362484", itemID: "1599362484", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music116/v4/bd/68/9b/bd689bf2-ef25-4973-7ecd-7eb4965019c5/195081034713_Cover.jpg"),
            CuratorItem(kind: .album, title: "The 1st Album 'XOXO' (Repackage)", subtitle: "EXO", url: "https://music.apple.com/us/album/the-1st-album-xoxo-repackage/854908236", itemID: "854908236", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/3a/10/77/3a1077bc-cfb4-dc63-eb69-bf8bc7d7245e/asset.jpg"),
            CuratorItem(kind: .album, title: "Page Two - EP", subtitle: "TWICE", url: "https://music.apple.com/us/album/page-two-ep/1555389971", itemID: "1555389971", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/7d/46/66/7d4666f3-1dec-c3ae-e81c-1efef0ae5d6b/00602508870033_Cover.jpg"),
            CuratorItem(kind: .album, title: "Perfect Man - The 5th Album", subtitle: "SHINHWA", url: "https://music.apple.com/us/album/perfect-man-the-5th-album/1060500298", itemID: "1060500298", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/d8/f5/d8/d8f5d84e-32f9-c6c7-2d64-6dbd15c47f8f/shinhwa_5th.jpg"),
            CuratorItem(kind: .album, title: "NewJeans 1st EP 'New Jeans'", subtitle: "NewJeans", url: "https://music.apple.com/us/album/newjeans-1st-ep-new-jeans/1635469682", itemID: "1635469682", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music112/v4/4e/64/34/4e64344b-3ac6-c503-2c41-257a15401416/192641873096_Cover.jpg"),
            CuratorItem(kind: .album, title: "I've IVE", subtitle: "IVE", url: "https://music.apple.com/us/album/ive-ive/1680047093", itemID: "1680047093", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music116/v4/3a/23/b7/3a23b7f4-0b43-df9d-b7e4-14f992443324/197188335663.jpg"),
            CuratorItem(kind: .album, title: "Alone", subtitle: "SISTAR", url: "https://music.apple.com/us/album/alone/518563970", itemID: "518563970", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music/v4/9e/48/36/9e4836e3-3a91-fcdb-a2a5-bf2b4d6526ad/KM0001479-_Sistar_ALONE_-0412.jpg"),
            CuratorItem(kind: .album, title: "CHAT-SHIRE", subtitle: "IU", url: "https://music.apple.com/us/album/chat-shire/1051977837", itemID: "1051977837", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/f8/75/d2/f875d2e2-1317-7f5a-2025-7ca9513dbb3d/COVER-.jpg"),
            CuratorItem(kind: .album, title: "Melting", subtitle: "MAMAMOO", url: "https://music.apple.com/us/album/melting/1579991271", itemID: "1579991271", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music125/v4/77/11/49/77114954-6631-3c4e-1ae5-7308ad65be21/20023279.jpg"),
            CuratorItem(kind: .album, title: "Jinusean", subtitle: "JINUSEAN", url: "https://music.apple.com/us/album/jinusean/1342475366", itemID: "1342475366", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music115/v4/4c/19/9c/4c199ce9-84a4-8af1-cb99-22e3abc69de8/8806197904471.jpg"),
            CuratorItem(kind: .album, title: "MIROTIC - The 4th Album Special Edition", subtitle: "TVXQ!", url: "https://music.apple.com/us/album/mirotic-the-4th-album-special-edition/1062468818", itemID: "1062468818", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music5/v4/94/4e/10/944e107b-e37d-9fa3-bec1-d5c430f0c70a/170161.jpg"),
            CuratorItem(kind: .album, title: "Sea & Eugene & Shoo - The 2nd Album", subtitle: "S.E.S.", url: "https://music.apple.com/us/album/sea-eugene-shoo-the-2nd-album/1060484503", itemID: "1060484503", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Music124/v4/08/02/57/08025725-a6bb-2692-a6bc-6d12f6f20698/mzm.zdiivoem.jpg"),
        ]),
        CuratorSection(id: "Artists We Love", title: "我们喜欢的艺人", items: [
            CuratorItem(kind: .artist, title: "CORTIS", subtitle: "", url: "https://music.apple.com/us/artist/cortis/1831651635", itemID: "1831651635", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/eb/71/df/eb71df98-7c62-9826-a69c-36023c55258d/ami_U003aidentity_U003a0d84d3c3e9806017af59a5b75a59ce0e-2026-09-21T08-08-05.873Z_cropped.png"),
            CuratorItem(kind: .artist, title: "A2O LITE", subtitle: "", url: "https://music.apple.com/us/artist/a2o-lite/6820428729", itemID: "6820428729", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/77/eb/4f/77eb4fcc-c6a4-4ca2-f0a2-169f1c9cfb57/mzl.esjrtanz.jpg"),
            CuratorItem(kind: .artist, title: "Hearts2Hearts", subtitle: "", url: "https://music.apple.com/us/artist/hearts2hearts/1793698498", itemID: "1793698498", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/25/9c/8b/259c8b69-2a4d-238e-e6a5-b29a94439bdc/ami-identity-04a903f68576367348771e6afe5a9f5d-2026-06-15T05-36-48.712Z_cropped.png"),
            CuratorItem(kind: .artist, title: "ALLDAY PROJECT", subtitle: "", url: "https://music.apple.com/us/artist/allday-project/1819675764", itemID: "1819675764", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/b8/52/5b/b8525b50-8a2b-315f-e879-a8a2ec5982bb/ami_U003aidentity_U003a4327295aac550a4f4294284704368d95-2026-09-23T00-18-54.333Z_cropped.png"),
            CuratorItem(kind: .artist, title: "TUIDE", subtitle: "", url: "https://music.apple.com/us/artist/tuide/6795782852", itemID: "6795782852", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/ef/a9/e8/efa9e8d7-4f7f-4f74-9599-59f77c278a94/ami-identity-b9e49b1508aa1c59d06ae061ecd97c1a-2026-08-13T13-02-41.332Z_cropped.png"),
            CuratorItem(kind: .artist, title: "AtHeart", subtitle: "", url: "https://music.apple.com/us/artist/atheart/1811647421", itemID: "1811647421", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/e5/61/30/e5613034-1932-24f9-cc13-46a809938520/ami-identity-6ae08695fe0de62355ad8da9f321cfec-2026-08-18T04-06-31.520Z_cropped.png"),
            CuratorItem(kind: .artist, title: "ILLIT", subtitle: "", url: "https://music.apple.com/us/artist/illit/1734551937", itemID: "1734551937", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/45/96/39/45963968-ad18-e5fc-5127-3cddaccb45cf/ami_U003aidentity_U003a9853bc1fbd8535d1ca08d437b0b31bd8-2026-10-03T12-11-42.603Z_cropped.png"),
            CuratorItem(kind: .artist, title: "MEOVV", subtitle: "", url: "https://music.apple.com/us/artist/meovv/1765256889", itemID: "1765256889", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/43/f7/c3/43f7c328-6ff5-5a2b-0b57-3caecc2c5053/ami_U003aidentity_U003a8b2a44d9e8e49447f0384558e4155713-2026-10-11T13-37-57.644Z_cropped.png"),
            CuratorItem(kind: .artist, title: "KATSEYE", subtitle: "", url: "https://music.apple.com/us/artist/katseye/1754284416", itemID: "1754284416", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/6e/e8/df/6ee8df82-0ab7-ee4d-2463-f32095f72d8d/ami-identity-3f4ea41ee2bcba03c46a8945e723db04-2026-08-13T01-30-22.360Z_cropped.png"),
            CuratorItem(kind: .artist, title: "KiiiKiii", subtitle: "", url: "https://music.apple.com/us/artist/kiiikiii/1795471746", itemID: "1795471746", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/5f/3b/e3/5f3be3e5-9810-68d2-5bce-ffdb0c7f0a43/ami-identity-f61c452aaedba0cc658b66685dbfca7c-2026-08-06T02-19-22.861Z_cropped.png"),
            CuratorItem(kind: .artist, title: "KISS OF LIFE", subtitle: "", url: "https://music.apple.com/us/artist/kiss-of-life/1694672936", itemID: "1694672936", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/a3/a6/7a/a3a67af7-ad59-201a-7b07-c6e488bb8958/mzl.cjdfbivg.jpg"),
            CuratorItem(kind: .artist, title: "TWS", subtitle: "", url: "https://music.apple.com/us/artist/tws/1721226191", itemID: "1721226191", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/c2/68/82/c26882ca-1401-d1fc-f36e-00b24707b7f3/ami_U003aidentity_U003a77a8762b077367e1af60dbea9ea480f3-2026-10-15T02-57-57.166Z_cropped.png"),
            CuratorItem(kind: .artist, title: "KickFlip", subtitle: "", url: "https://music.apple.com/us/artist/kickflip/1780698712", itemID: "1780698712", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages211/v4/46/51/f9/4651f9d9-e5e1-4949-5a97-7a8cf6d8fee6/ami_U003aidentity_U003abd7f492e6964551f9886834dd8111601-2026-10-06T06-06-35.425Z_cropped.png"),
            CuratorItem(kind: .artist, title: "BABYMONSTER", subtitle: "", url: "https://music.apple.com/us/artist/babymonster/1715981813", itemID: "1715981813", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/11/7d/e1/117de1f8-652e-b6ed-f5f6-1813ce0427ab/ami_U003aidentity_U003acd7dc5b03565847a05230bf4cd106338-2026-10-23T03-53-33.446Z_cropped.png"),
            CuratorItem(kind: .artist, title: "FIFTY FIFTY", subtitle: "", url: "https://music.apple.com/us/artist/fifty-fifty/1654860606", itemID: "1654860606", artwork: "https://is1-ssl.mzstatic.com/image/thumb/AMCArtistImages221/v4/ff/1d/53/ff1d53b8-cc0e-1fda-acf1-fa23fca18776/ami-identity-64bc6925ec853309c09739a4115b89e8-2026-06-02T18-38-01.560Z_cropped.png"),
        ]),    ]
}

// MARK: - 运行时抓取

/// 从 music.apple.com 的 curator 页面解析分区数据。
///
/// amp-api 没有 curator 端点（`curators/`、`groupings/`、`rooms/` 全部 400/404），
/// 但页面把完整数据以 JSON 内嵌在服务端渲染的 HTML 里，直接抓页面再配平括号取
/// `"sections":[...]` 即可拿到全部分区，不需要登录 token。
enum CuratorScraper {
    /// 抓取并解析一个 curator 页面；失败返回 nil，由调用方回退。
    static func fetch(pageURL: String) async -> [CuratorSection]? {
        guard let url = URL(string: pageURL) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 "
            + "(KHTML, like Gecko) Version/18.5 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { return nil }

        return parse(html: html)
    }

    /// 从页面 HTML 里取出 sections 并转换为展示模型。
    static func parse(html: String) -> [CuratorSection]? {
        guard let json = extractSectionsJSON(html),
              let raw = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]] else {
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

            sections.append(CuratorSection(id: title, title: title, items: cards))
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
            return "新品推荐"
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

        // 封面模板：去掉已有的尺寸后缀，保留到 .png/.jpg 之前的部分。
        var artwork = ""
        if let art = item["artwork"] as? [String: Any],
           let dict = art["dictionary"] as? [String: Any],
           let template = dict["url"] as? String {
            artwork = template
        }

        // id：播放列表取 pl.xxx，其余取 url 末段数字。
        var itemID = ""
        if kind == .playlist {
            if let range = urlString.range(of: #"pl\.[a-f0-9]+"#, options: .regularExpression) {
                itemID = String(urlString[range])
            }
        } else if let range = urlString.range(of: #"/\d{5,}(?:\?|$)"#, options: .regularExpression) {
            itemID = urlString[range].trimmingCharacters(in: CharacterSet(charactersIn: "/?"))
        }

        return CuratorItem(kind: kind, title: title, subtitle: subtitle,
                           url: urlString, itemID: itemID, artwork: artwork,
                           isHero: isHero)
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
