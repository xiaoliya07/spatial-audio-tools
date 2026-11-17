import SwiftUI

/// Apple Music 网页版搜索页的「浏览分类」卡片。
///
/// 数据取自 music.apple.com 搜索页空状态的真实分类墙；`artwork` 是不带尺寸后缀的
/// 封面模板前缀，渲染时按卡片实际像素补 `/{w}x{h}sr.{ext}`，避免拉大图。
struct BrowseCategory: Identifiable, Hashable {
    let name: String
    /// Apple Music 的原始英文分类名，也用作目录搜索关键词。
    let query: String
    let artwork: String
    let tint: String
    /// Apple Music genre id：有值时按该分类拉排行榜，结果比关键词搜索精确得多。
    /// 部分入口（年度艺人、Replay、Essentials 等编辑栏目）没有对应 genre，留空回退搜索。
    var genreID: String? = nil
    /// 该分类的 curator 页面地址。有值时运行时抓取页面内的分区数据，
    /// 复刻 music.apple.com 的编辑推荐页；没有则回退 genre 排行榜。
    var curatorURL: String = ""

    var id: String { name }

    /// 按目标尺寸生成封面地址；`scale` 为屏幕倍率。
    func artworkURL(width: CGFloat, scale: CGFloat = 2) -> URL? {
        let w = Int((width * scale).rounded())
        let h = Int((CGFloat(w) * 9 / 16).rounded())
        return URL(string: "\(artwork)/\(w)x\(h)sr.webp")
    }

    var backgroundColor: Color {
        Color(hex: tint) ?? Color(white: 0.22)
    }
}

extension Color {
    /// 解析 `#rrggbb`；非法输入返回 nil，由调用方兜底。
    init?(hex: String) {
        var value = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("#") { value.removeFirst() }
        guard value.count == 6, let rgb = UInt32(value, radix: 16) else { return nil }
        self.init(
            .sRGB,
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255,
            opacity: 1
        )
    }
}

extension BrowseCategory {
    /// 顺序与 Apple Music 网页版一致，按色相从浅到深排列。
    /// `genreID` 取自 amp-api 的 genres 目录（genre 14=Pop、21=Rock、18=Hip-Hop/Rap 等）。
    static let all: [BrowseCategory] = [
        BrowseCategory(name: "年度艺人", query: "Artist of the Year", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/03/c6/f8/03c6f8fd-8c19-afd6-ff5e-72a60548f80f/1332d8da-1071-44c4-aa35-4e0f1a714b90.png", tint: "#b7c6cf"),
        BrowseCategory(name: "热门歌曲", query: "Hits", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/04/f5/85/04f58524-8d68-a681-f691-56a6065dbd58/c6ee3fd3-7190-4351-bcf9-30a8f90627b3.png", tint: "#ddb71e", curatorURL: "https://music.apple.com/us/curator/apple-music-hits/1526756058"),
        BrowseCategory(name: "流行", query: "Pop", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/90/81/be/9081be79-f78f-a99f-9613-4f674988f9ea/5d1ed1ba-ff9b-4d52-be24-2922037a3100.png", tint: "#e46689", genreID: "14", curatorURL: "https://music.apple.com/us/curator/apple-music-pop/976439548"),
        BrowseCategory(name: "嘻哈", query: "Hip-Hop", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/e8/84/b8/e884b83d-d081-24de-7e22-b2358e9f69b2/816bb44e-15c4-46df-9cb1-3681c43fb787.png", tint: "#618df0", genreID: "18", curatorURL: "https://music.apple.com/us/curator/apple-music-hip-hop/976439539"),
        BrowseCategory(name: "乡村", query: "Country", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/fc/22/88/fc228836-76c0-ccac-d0c8-dd7d50ec79db/5e9f0e2f-d413-4072-b7d5-fb5b97810372.png", tint: "#d18937", genreID: "6", curatorURL: "https://music.apple.com/us/curator/apple-music-country/976439534"),
        BrowseCategory(name: "舞曲", query: "Dance", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/e7/80/43/e78043a5-b2c9-0b24-9c85-dc30c283c140/a5b3bc8c-a461-4b51-887e-ec95ac05d69e.png", tint: "#3cbb7d", genreID: "17", curatorURL: "https://music.apple.com/us/curator/apple-music-dance/976439535"),
        BrowseCategory(name: "摇滚", query: "Rock", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/07/7a/c4/077ac4c1-1efa-143e-2e3b-3ab14a75704e/64119d29-119f-4a6f-97bc-b81370d8c1cc.png", tint: "#ec5c39", genreID: "21", curatorURL: "https://music.apple.com/us/curator/apple-music-rock/976439554"),
        BrowseCategory(name: "R&B", query: "R&B", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/6d/f7/99/6df79924-eea0-fbb5-1043-7eaab1c4262b/70d8b0f3-7231-407f-9412-ce191cd0f087.png", tint: "#8e75d8", genreID: "15", curatorURL: "https://music.apple.com/us/curator/apple-music-r-b/976439551"),
        BrowseCategory(name: "节日", query: "Holiday", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features126/v4/c6/27/d9/c627d9f8-08be-63a6-a88a-8887a77b395d/dee57843-8af5-4611-856c-d4b95319869c.png", tint: "#b00d2a", genreID: "8", curatorURL: "https://music.apple.com/us/curator/holiday/976439540"),
        BrowseCategory(name: "Apple Music 现场", query: "Apple Music Live", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/81/75/c4/8175c4a1-1020-ecc7-7a58-b14088825355/900868be-9763-4c25-91ed-f5772b847d75.png", tint: "#c1bfbf", curatorURL: "https://music.apple.com/us/curator/apple-music-live/1649426593"),
        BrowseCategory(name: "Apple Music 独家", query: "Apple Music Exclusives", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/a4/15/68/a4156866-583e-ee83-f804-8c4c0e334372/b7172bdf-0844-49fe-8531-90dc90f02615.png", tint: "#1d1a1b", curatorURL: "https://music.apple.com/us/curator/apple-music-exclusives/1897013951"),
        BrowseCategory(name: "演唱会", query: "Concerts", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/20/7a/cd/207acdb0-beaf-2a7b-81c0-643ae3c73bb7/a09e1918-cb88-4b25-9179-f38d15502d22.png", tint: "#2e0001"),
        BrowseCategory(name: "Apple Music 电台", query: "Apple Music Radio", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/0e/a5/cb/0ea5cb9a-bf85-33fd-c1b0-80048e67d467/7e98279e-51c0-4d31-8d4c-82e6f4d6295e.png", tint: "#fa3348", curatorURL: "https://music.apple.com/us/curator/apple-music-radio/1531543191"),
        BrowseCategory(name: "拉丁", query: "Latin", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/f6/ff/e0/f6ffe0a6-3d6a-c252-0819-ba8521f9f924/54faf905-1868-4e3c-831c-258b2fd7f9e6.png", tint: "#b02f60", genreID: "12", curatorURL: "https://music.apple.com/us/curator/apple-music-latin/1531542847"),
        BrowseCategory(name: "拉丁都市", query: "Urbano Latino", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/cd/f3/79/cdf379f4-f2c9-9a75-966b-0522fa0a2e68/d1db42d7-71d0-4e3c-bbc2-00cd325667b3.png", tint: "#db4880", curatorURL: "https://music.apple.com/us/curator/apple-music-urbano-latino/976439553"),
        BrowseCategory(name: "拉丁流行", query: "Pop Latino", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/0b/ac/cb/0baccbc2-fdf1-d7c5-ce5e-be9c37454452/f4ec1bef-5f76-4578-8086-12669adcd97e.png", tint: "#e26486", curatorURL: "https://music.apple.com/us/curator/apple-music-pop-latino/976439549"),
        BrowseCategory(name: "K-Pop", query: "K-Pop", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/7a/a4/62/7aa462ef-9caf-a68c-1a66-f0bccc02d771/cc941c13-c265-405a-b869-288fba15d9dc.png", tint: "#e46689", genreID: "51", curatorURL: "https://music.apple.com/us/curator/apple-music-k-pop/988658197"),
        BrowseCategory(name: "经典摇滚", query: "Classic Rock", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/ee/0f/04/ee0f04df-41fa-5a91-346d-677baf0703d0/aa4c4050-2b2a-475e-ab94-89f70c4c5a11.png", tint: "#dd6848", curatorURL: "https://music.apple.com/us/curator/apple-music-classic-rock/976439531"),
        BrowseCategory(name: "硬摇滚", query: "Hard Rock", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/79/d2/18/79d2181e-eb7d-f0ce-b02c-f591dbbcce03/161e14bd-ce16-4c43-90cb-d7b2951afc8f.png", tint: "#dd6848", curatorURL: "https://music.apple.com/us/curator/apple-music-hard-rock/979231690"),
        BrowseCategory(name: "朋克", query: "Punk", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features116/v4/ec/ce/18/ecce1830-cc21-91a6-6e40-39870932122e/3f1c951d-f927-490a-b485-6a665965316e.png", tint: "#da5c39", curatorURL: "https://music.apple.com/us/curator/apple-music-punk/976439550"),
        BrowseCategory(name: "金属", query: "Metal", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/fc/be/33/fcbe3397-3076-8392-2c64-da8457ec6a22/47a6d6b6-fb01-436f-88ec-9515462e54ab.png", tint: "#bf282d", genreID: "1153", curatorURL: "https://music.apple.com/us/curator/apple-music-metal/976439543"),
        BrowseCategory(name: "怀旧金曲", query: "Oldies", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/ce/96/70/ce967059-2c46-421f-00f6-1110fa17c0a4/95ed5239-47d3-40d6-bea9-1bad7b949fd0.png", tint: "#dda426", curatorURL: "https://music.apple.com/us/curator/apple-music-oldies/976439547"),
        BrowseCategory(name: "美式根源", query: "Americana", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/98/dd/36/98dd3619-0a30-139a-a2a1-b6ab91149d28/735e29bd-d9f0-43ef-a64c-3dd58420bdf4.png", tint: "#d18937", curatorURL: "https://music.apple.com/us/curator/apple-music-americana/976439527"),
        BrowseCategory(name: "墨西哥音乐", query: "Música Mexicana", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/0b/18/b6/0b18b6f3-6e43-94ad-360a-d2c46429fd2e/9f109fc2-1b04-436c-b1e8-2145e407c768.png", tint: "#c48820", curatorURL: "https://music.apple.com/us/curator/apple-music-m%C3%BAsica-mexicana/976439544"),
        BrowseCategory(name: "排行榜", query: "Charts", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/6c/2b/0f/6c2b0f4c-b3d2-5291-fa76-0cd9f8a08fe8/0b510f3e-136c-4fc4-9f37-ffa66ab2d3e3.png", tint: "#82812e"),
        BrowseCategory(name: "另类", query: "Alternative", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/01/2f/48/012f482d-e896-8f3c-69bf-d3352f440adb/8fc992e7-06ca-4e94-9155-3e6ba38da6bc.png", tint: "#c4bc1e", genreID: "20", curatorURL: "https://music.apple.com/us/curator/apple-music-alternative/976439526"),
        BrowseCategory(name: "原声", query: "Acoustic", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/d4/64/84/d4648452-f320-059e-307e-4baa643a667a/986ce134-12c9-49dd-baf9-aafc2f5d8408.png", tint: "#b3be23", genreID: "10", curatorURL: "https://music.apple.com/us/curator/apple-music-acoustic/979231701"),
        BrowseCategory(name: "非洲节拍", query: "Afrobeats", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/0d/0e/fb/0d0efb1d-fffb-6c53-952a-1e23995e47d9/fa3738e5-8ba1-4351-829e-2d4fb7136ebd.png", tint: "#98bd29", curatorURL: "https://music.apple.com/us/curator/apple-music-afrobeats/1747003654"),
        BrowseCategory(name: "雷鬼", query: "Reggae", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/7b/67/e2/7b67e206-cc05-a8f3-4b11-48dde0b93331/9249dd6d-092d-488f-b1db-9296d9708d2f.png", tint: "#7ab539", genreID: "24", curatorURL: "https://music.apple.com/us/curator/apple-music-reggae/976439552"),
        BrowseCategory(name: "世界音乐", query: "Worldwide", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features116/v4/d7/a0/11/d7a011c4-eac7-8660-17a4-8c995f160d42/03ae5886-1c46-446b-b18f-95b9fe189d2d.png", tint: "#3d9543", genreID: "19", curatorURL: "https://music.apple.com/us/curator/apple-music-worldwide/976439587"),
        BrowseCategory(name: "儿童", query: "Kids", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/d4/80/41/d48041f5-63ac-424f-6338-b661596eac10/ac4e623b-5d63-4ed9-bc7c-3a2dacc85a67.png", tint: "#20b747", genreID: "4", curatorURL: "https://music.apple.com/us/curator/apple-music-kids/976439538"),
        BrowseCategory(name: "家庭", query: "Family", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/71/b9/54/71b9546b-87c9-e74a-b5cb-92df8ea89d63/39fdb71d-650d-4763-b890-81f9079361ee.png", tint: "#58b556", genreID: "4", curatorURL: "https://music.apple.com/us/curator/apple-music-family/1555173397"),
        BrowseCategory(name: "电子", query: "Electronic", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/f9/33/8f/f9338f54-9f23-c8e1-f9be-948ad6ca2076/435bd29c-5867-434f-bb19-9a6df9515333.png", tint: "#3cbb7d", genreID: "7", curatorURL: "https://music.apple.com/us/curator/apple-music-electronic/976439536"),
        BrowseCategory(name: "DJ 混音", query: "DJ Mixes", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/e9/8b/fc/e98bfc58-7331-41c5-6a61-d0a2e25a797a/a40cb9b6-ddad-4b8f-8cb2-68b5868b8e0d.png", tint: "#3cbb7d", curatorURL: "https://music.apple.com/us/curator/apple-music-dj-mixes/1441811365"),
        BrowseCategory(name: "独立", query: "Indie", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/6e/16/c9/6e16c931-af84-24a3-e648-017de74a6bd8/437bbe95-54b3-4be5-9881-dfb0547d2922.png", tint: "#00ba98", genreID: "10", curatorURL: "https://music.apple.com/us/curator/apple-music-indie/976439541"),
        BrowseCategory(name: "基督教", query: "Christian", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/38/bd/e6/38bde6a2-50bd-c23b-09b2-8da999af17d1/93daed91-a8ab-4a74-8bd3-d59c740399cd.png", tint: "#00acb1", genreID: "22", curatorURL: "https://music.apple.com/us/curator/apple-music-christian/1482068485"),
        BrowseCategory(name: "福音", query: "Gospel", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/23/2e/82/232e822f-c6dd-b6a3-593f-a6b60fc99a01/5252f359-584f-4741-8046-0d88f78d8d37.png", tint: "#2caaaf", curatorURL: "https://music.apple.com/us/curator/apple-music-gospel/1482068827"),
        BrowseCategory(name: "爵士", query: "Jazz", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/e5/e6/ff/e5e6ff02-99fd-9a2a-ebd2-6938500a6b3d/adeea72c-d032-40ca-a97d-57dbbc77276d.png", tint: "#29a5c9", genreID: "11", curatorURL: "https://music.apple.com/us/curator/apple-music-jazz/976439542"),
        BrowseCategory(name: "蓝调", query: "Blues", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/9f/cb/28/9fcb28ce-d34a-c841-78ec-79dd2067e6e7/1ba54c60-a74e-4511-a925-f7cffb00f6a9.png", tint: "#4997d5", genreID: "2", curatorURL: "https://music.apple.com/us/curator/apple-music-blues/976439528"),
        BrowseCategory(name: "音乐视频", query: "Music Videos", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/7f/6a/a1/7f6aa1aa-d525-124b-3ce6-eb95508af20e/be066ad9-afda-4a44-9cac-94e116c9e695.png", tint: "#333db1"),
        BrowseCategory(name: "灵魂/放克", query: "Soul/Funk", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/b4/63/1b/b4631b83-b21d-113b-3a94-6c4389fb2629/8a0898cb-faa2-44c0-bed8-bdf1f4c76a32.png", tint: "#8280e7", genreID: "15", curatorURL: "https://music.apple.com/us/curator/apple-music-soul-funk/976439585"),
        BrowseCategory(name: "古典", query: "Classical", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/0f/36/82/0f36826b-a9fe-9563-f67b-2bde5800fa82/d4c702ea-8637-4811-888b-c7a6db91ca32.png", tint: "#aa68d1", genreID: "5", curatorURL: "https://music.apple.com/us/curator/apple-music-classical/976439532"),
        BrowseCategory(name: "影视与舞台", query: "Film, TV & Stage", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/d6/d7/81/d6d781b1-54c3-7bda-11b4-b6fa487965d9/45519f26-d79f-4b78-a3e6-3e829d2fc52e.png", tint: "#ac74eb", genreID: "16", curatorURL: "https://music.apple.com/us/curator/apple-music-film-tv-stage/976439586"),
        BrowseCategory(name: "动漫", query: "Anime", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/3e/2a/75/3e2a753a-492c-f34b-aa2d-4a66bd678f32/500aa611-84c4-49de-ac80-8dde30262fd1.png", tint: "#a376e4", curatorURL: "https://music.apple.com/us/curator/apple-anime/982302294"),
        BrowseCategory(name: "女性力量", query: "Alpha Women", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features/v4/8d/92/00/8d9200e3-21c4-b078-efcf-43312f3a90fe/b582d806-1e9d-4424-bd04-0e43fc9e5d82.png", tint: "#6c22a0", curatorURL: "https://music.apple.com/us/curator/alpha-women/1878215041"),
        BrowseCategory(name: "精选", query: "Essentials", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/04/8d/75/048d7540-670a-1442-105d-e0974966001c/bee6f85f-87e0-4478-8fa7-c2f52bc4c6f8.png", tint: "#783073", curatorURL: "https://music.apple.com/us/curator/apple-music-essentials/1558256771"),
        BrowseCategory(name: "年代", query: "Decades", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features211/v4/56/76/7d/56767d51-89b9-e6ce-2e7b-c8c3cf954f47/e23544e8-6aad-45e7-b555-5695fd5f883a.png", tint: "#755323", curatorURL: "https://music.apple.com/us/curator/apple-music-decades/1554938339"),
        BrowseCategory(name: "创作背后", query: "Behind the Songs", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/ad/69/1c/ad691cf0-f626-6050-3361-28e0995849bf/f964cbb9-d787-4faf-97b8-73958872c4c1.png", tint: "#363110", curatorURL: "https://music.apple.com/us/curator/apple-music-behind-the-songs/1554941247"),
        BrowseCategory(name: "体育", query: "Sports", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/0b/88/8b/0b888b3b-687f-cd56-2d1d-765603f6c878/bf4ece64-1fb8-474d-8524-a746c080f907.png", tint: "#161a09", curatorURL: "https://music.apple.com/us/curator/apple-music-sports/1555172867"),
        BrowseCategory(name: "健身", query: "Fitness", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/cf/2f/ef/cf2fef65-9f86-d368-eedc-d18ad4511069/301c121f-9f4a-4de4-8f2d-f3253ee7fb3a.png", tint: "#808a20", curatorURL: "https://music.apple.com/us/curator/apple-music-fitness/1558256909"),
        BrowseCategory(name: "放松", query: "Chill", artwork: "https://is1-ssl.mzstatic.com/image/thumb/Features221/v4/0f/17/d5/0f17d5a3-6774-1ae1-4530-2b694d8fb6bf/d7944211-2928-4ccc-b382-f0564bcf00b2.png", tint: "#28585e", curatorURL: "https://music.apple.com/us/curator/apple-music-chill/1558256251"),
    ]
}
