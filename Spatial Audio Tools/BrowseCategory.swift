import SwiftUI

/// Apple Music 网页版搜索页的「浏览分类」卡片。
///
/// 封面地址使用 Apple Music 返回的尺寸模板。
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
    var originalArtwork: CatalogArtworkImage? = nil

    var id: String { curatorURL }
    var usesScrollingTitle: Bool { isFeatured || query == "K-Pop" }
    var isFeatured: Bool { query == "Essentials" || query == "精选" }

    var isCharts: Bool {
        query == "Charts" || query == "Top Charts"
            || URL(string: curatorURL)?.path.hasSuffix("/viewTop") == true
    }

    static let chartGenres: [(id: String, name: String)] = [
        ("34", "所有流派"), ("20", "另类"), ("1229", "Baile Funk"),
        ("2", "蓝调"), ("5", "古典"), ("17", "舞曲"), ("1221", "Bossa Nova"),
        ("4", "儿童音乐"), ("6", "乡村"), ("1223", "Forró"), ("7", "电子"),
        ("18", "嘻哈／说唱"), ("11", "爵士"), ("51", "K-Pop"), ("12", "拉丁"),
        ("1153", "金属"), ("1225", "MPB"), ("14", "流行"), ("15", "R&B／灵魂"),
        ("24", "雷鬼"), ("21", "摇滚"), ("1227", "Samba"), ("1228", "Sertanejo"),
        ("10", "唱作人"), ("16", "原声带"), ("19", "世界音乐"),
    ]

    /// 按目标尺寸生成封面地址；`scale` 为屏幕倍率。
    func artworkURL(width: CGFloat, scale: CGFloat = 2) -> URL? {
        let w = Int((width * scale).rounded())
        let h = Int((CGFloat(w) * 9 / 16).rounded())
        guard !artwork.isEmpty else { return nil }
        return URL(string: artwork
            .replacingOccurrences(of: "{w}", with: String(w))
            .replacingOccurrences(of: "{h}", with: String(h))
            .replacingOccurrences(of: "{c}", with: "sr")
            .replacingOccurrences(of: "{f}", with: "webp"))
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
    init?(appleItem: [String: Any]) {
        guard let title = appleItem["title"] as? String, !title.isEmpty,
              let descriptor = appleItem["contentDescriptor"] as? [String: Any],
              let address = descriptor["url"] as? String,
              let url = URL(string: address), url.scheme == "https",
              ["music.apple.com", "itunes.apple.com"].contains(url.host ?? "") else { return nil }
        let metadata = Self.labels[title]
        let artworkContainer = appleItem["artwork"] as? [String: Any]
        let image = artworkContainer?["dictionary"] as? [String: Any]
        name = metadata?.name ?? title
        query = title
        artwork = image?["url"] as? String ?? ""
        originalArtwork = CatalogArtworkImage(original: image, uncropped: true)
        tint = image?["bgColor"] as? String ?? ""
        genreID = metadata?.genre
        curatorURL = address
    }

    // 本地化名称与排行榜分类 ID。分类顺序、封面和跳转地址来自 Apple Music。
    private static let labels: [String: (name: String, genre: String?)] = [
        "Artist of the Year": ("年度艺人", nil),
        "Hits": ("热门歌曲", nil),
        "Pop": ("流行", "14"),
        "Hip-Hop": ("嘻哈", "18"),
        "Country": ("乡村", "6"),
        "Dance": ("舞曲", "17"),
        "Rock": ("摇滚", "21"),
        "R&B": ("R&B", "15"),
        "Holiday": ("节日", "8"),
        "Apple Music Live": ("Apple Music 现场", nil),
        "Apple Music Exclusives": ("Apple Music 独家", nil),
        "Concerts": ("演唱会", nil),
        "Apple Music Radio": ("Apple Music 电台", nil),
        "Latin": ("拉丁", "12"),
        "Urbano Latino": ("拉丁都市", nil),
        "Pop Latino": ("拉丁流行", nil),
        "K-Pop": ("K-Pop", "51"),
        "Classic Rock": ("经典摇滚", nil),
        "Hard Rock": ("硬摇滚", nil),
        "Punk": ("朋克", nil),
        "Metal": ("金属", "1153"),
        "Oldies": ("怀旧金曲", nil),
        "Americana": ("美式根源", nil),
        "Música Mexicana": ("墨西哥音乐", nil),
        "Charts": ("排行榜", nil),
        "Top Charts": ("排行榜", nil),
        "Alternative": ("另类", "20"),
        "Acoustic": ("原声", "10"),
        "Afrobeats": ("非洲节拍", nil),
        "Reggae": ("雷鬼", "24"),
        "Worldwide": ("世界音乐", "19"),
        "Kids": ("儿童", "4"),
        "Family": ("家庭", "4"),
        "Electronic": ("电子", "7"),
        "DJ Mixes": ("DJ 混音", nil),
        "Indie": ("独立", "10"),
        "Christian": ("基督教", "22"),
        "Gospel": ("福音", nil),
        "Jazz": ("爵士", "11"),
        "Blues": ("蓝调", "2"),
        "Music Videos": ("音乐视频", nil),
        "Soul/Funk": ("灵魂/放克", "15"),
        "Classical": ("古典", "5"),
        "Film, TV & Stage": ("影视与舞台", "16"),
        "Anime": ("动漫", nil),
        "Alpha Women": ("女性力量", nil),
        "Essentials": ("精选", nil),
        "Decades": ("年代", nil),
        "Behind the Songs": ("创作背后", nil),
        "Sports": ("体育", nil),
        "Fitness": ("健身", nil),
        "Chill": ("放松", nil),
    ]
}
