import Foundation

/// GUI 可编辑的 amdl 配置值。字段与 config.yaml 一一对应，改动后由 codec 写回原文件。
struct AMDLConfigValues: Equatable {
    // general
    var liteServer = "http://127.0.0.1:12340"
    var mediaUserToken = ""
    var language = ""
    var maxMemoryLimit = 256
    var proxy = ""
    var storefront = "us"
    var authorizationToken = ""
    var exitOnError = false

    // media
    var getM3u8Mode = "hires"
    var alacMax = 192000
    var atmosMax = 2768
    var aacType = "aac-lc"
    var alacFix = true
    var mvAudioType = "atmos"
    var mvMax = 2160

    // paths
    var pathAlac = "AM-Lossless"
    var pathAtmos = "AM-Atmos"
    var pathAac = "AM-AAC"
    var pathMv = "AM-MV"
    var albumFolder = "{AlbumName}"
    var playlistFolder = "{PlaylistName}"
    var artistFolder = "{UrlArtistName}"
    var songFile = "{SongNumer}. {SongName}"
    var limitMax = 200
    var explicitTag = "[E]"
    var cleanTag = "[C]"
    var appleMasterTag = "[M]"

    // metadata.lyrics
    var lyricsSaveFile = false
    var lyricsEmbed = true
    var lyricsType = "lyrics"
    var lyricsFormat = "lrc"
    var lyricsExtra = ""

    // metadata.artwork
    var artworkEmbed = true
    var artworkSize = "5000x5000"
    var artworkFormat = "jpg"
    var artworkSaveArtist = false
    var artworkSaveAnimated = false
    var artworkEmbyAnimated = false
    var artworkDlForPlaylist = false

    // metadata.tags
    var tagsSortOrder = true
    var tagsItunesId = true
    var tagsUseSonginfoForPlaylist = false

    // convert
    var convertAfterDownload = false
    var convertFormat = "flac"
    var convertKeepOriginal = false
    var convertSkipIfSourceMatches = true
    var convertFfmpegPath = "ffmpeg"
    var convertExtraArgs = ""
    var convertWithMetadata = true
    var convertWarnLossyToLossless = true
    var convertSkipLossyToLossless = true
    var convertCheckBadAlac = false
    var convertDeleteBadAlac = false
}

/// 解析 config.yaml 并在保留注释/空行的前提下就地更新值。
enum AMDLConfigCodec {
    // key 路径 -> 字段，按类型分组，decode/encode 共享同一份映射。
    private nonisolated(unsafe) static let stringFields: [(WritableKeyPath<AMDLConfigValues, String>, [String])] = [
        (\AMDLConfigValues.liteServer, ["general", "lite-server"]),
        (\AMDLConfigValues.mediaUserToken, ["general", "media-user-token"]),
        (\AMDLConfigValues.language, ["general", "language"]),
        (\AMDLConfigValues.proxy, ["general", "proxy"]),
        (\AMDLConfigValues.storefront, ["general", "storefront"]),
        (\AMDLConfigValues.authorizationToken, ["general", "authorization-token"]),
        (\AMDLConfigValues.getM3u8Mode, ["media", "get-m3u8-mode"]),
        (\AMDLConfigValues.aacType, ["media", "aac-type"]),
        (\AMDLConfigValues.mvAudioType, ["media", "mv", "audio-type"]),
        (\AMDLConfigValues.pathAlac, ["paths", "alac"]),
        (\AMDLConfigValues.pathAtmos, ["paths", "atmos"]),
        (\AMDLConfigValues.pathAac, ["paths", "aac"]),
        (\AMDLConfigValues.pathMv, ["paths", "mv"]),
        (\AMDLConfigValues.albumFolder, ["paths", "album-folder"]),
        (\AMDLConfigValues.playlistFolder, ["paths", "playlist-folder"]),
        (\AMDLConfigValues.artistFolder, ["paths", "artist-folder"]),
        (\AMDLConfigValues.songFile, ["paths", "song-file"]),
        (\AMDLConfigValues.explicitTag, ["paths", "explicit"]),
        (\AMDLConfigValues.cleanTag, ["paths", "clean"]),
        (\AMDLConfigValues.appleMasterTag, ["paths", "apple-master"]),
        (\AMDLConfigValues.lyricsType, ["metadata", "lyrics", "type"]),
        (\AMDLConfigValues.lyricsFormat, ["metadata", "lyrics", "format"]),
        (\AMDLConfigValues.lyricsExtra, ["metadata", "lyrics", "extra"]),
        (\AMDLConfigValues.artworkSize, ["metadata", "artwork", "size"]),
        (\AMDLConfigValues.artworkFormat, ["metadata", "artwork", "format"]),
        (\AMDLConfigValues.convertFormat, ["convert", "format"]),
        (\AMDLConfigValues.convertFfmpegPath, ["convert", "ffmpeg-path"]),
        (\AMDLConfigValues.convertExtraArgs, ["convert", "extra-args"]),
    ]

    private nonisolated(unsafe) static let intFields: [(WritableKeyPath<AMDLConfigValues, Int>, [String])] = [
        (\AMDLConfigValues.maxMemoryLimit, ["general", "max-memory-limit"]),
        (\AMDLConfigValues.alacMax, ["media", "alac-max"]),
        (\AMDLConfigValues.atmosMax, ["media", "atmos-max"]),
        (\AMDLConfigValues.mvMax, ["media", "mv", "max"]),
        (\AMDLConfigValues.limitMax, ["paths", "limit-max"]),
    ]

    private nonisolated(unsafe) static let boolFields: [(WritableKeyPath<AMDLConfigValues, Bool>, [String])] = [
        (\AMDLConfigValues.exitOnError, ["general", "exit-on-error"]),
        (\AMDLConfigValues.alacFix, ["media", "alac-fix"]),
        (\AMDLConfigValues.lyricsSaveFile, ["metadata", "lyrics", "save-file"]),
        (\AMDLConfigValues.lyricsEmbed, ["metadata", "lyrics", "embed"]),
        (\AMDLConfigValues.artworkEmbed, ["metadata", "artwork", "embed"]),
        (\AMDLConfigValues.artworkSaveArtist, ["metadata", "artwork", "save-artist"]),
        (\AMDLConfigValues.artworkSaveAnimated, ["metadata", "artwork", "save-animated"]),
        (\AMDLConfigValues.artworkEmbyAnimated, ["metadata", "artwork", "emby-animated"]),
        (\AMDLConfigValues.artworkDlForPlaylist, ["metadata", "artwork", "dl-for-playlist"]),
        (\AMDLConfigValues.tagsSortOrder, ["metadata", "tags", "sort-order"]),
        (\AMDLConfigValues.tagsItunesId, ["metadata", "tags", "itunes-id"]),
        (\AMDLConfigValues.tagsUseSonginfoForPlaylist, ["metadata", "tags", "use-songinfo-for-playlist"]),
        (\AMDLConfigValues.convertAfterDownload, ["convert", "after-download"]),
        (\AMDLConfigValues.convertKeepOriginal, ["convert", "keep-original"]),
        (\AMDLConfigValues.convertSkipIfSourceMatches, ["convert", "skip-if-source-matches"]),
        (\AMDLConfigValues.convertWithMetadata, ["convert", "with-metadata"]),
        (\AMDLConfigValues.convertWarnLossyToLossless, ["convert", "warn-lossy-to-lossless"]),
        (\AMDLConfigValues.convertSkipLossyToLossless, ["convert", "skip-lossy-to-lossless"]),
        (\AMDLConfigValues.convertCheckBadAlac, ["convert", "check-bad-alac"]),
        (\AMDLConfigValues.convertDeleteBadAlac, ["convert", "delete-bad-alac"]),
    ]

    struct Entry {
        let keyPath: String
        let line: Int
        let prefix: String   // 行首到值之前（含缩进、key、冒号与前导空格）
        let suffix: String   // 值之后到行尾（注释段，可能为空）
        let valueRaw: String // 原始值文本（可能含引号）
    }

    static func decodeValues(from text: String) -> AMDLConfigValues {
        var values = AMDLConfigValues()
        let map = rawValueMap(from: text)
        for (keyPath, path) in stringFields {
            if let raw = map[path.joined(separator: ".")] { values[keyPath: keyPath] = stringValue(raw) }
        }
        for (keyPath, path) in intFields {
            if let raw = map[path.joined(separator: ".")] { values[keyPath: keyPath] = intValue(raw) }
        }
        for (keyPath, path) in boolFields {
            if let raw = map[path.joined(separator: ".")] { values[keyPath: keyPath] = boolValue(raw) }
        }
        return values
    }

    static func encode(_ values: AMDLConfigValues, into text: String) -> String {
        let map = entries(in: text)
        var lines = text.components(separatedBy: "\n")
        var replacements: [(line: Int, content: String)] = []

        func apply(_ keyPath: String, _ raw: String) {
            guard let entry = map[keyPath] else { return }
            let separator = entry.prefix.hasSuffix(" ") ? "" : " "
            let commentPart: String
            if entry.suffix.isEmpty {
                commentPart = ""
            } else if entry.suffix.first == " " {
                commentPart = entry.suffix
            } else {
                commentPart = "  " + entry.suffix
            }
            replacements.append((entry.line, entry.prefix + separator + raw + commentPart))
        }

        for (keyPath, path) in stringFields { apply(path.joined(separator: "."), serialize(values[keyPath: keyPath])) }
        for (keyPath, path) in intFields { apply(path.joined(separator: "."), serialize(values[keyPath: keyPath])) }
        for (keyPath, path) in boolFields { apply(path.joined(separator: "."), serialize(values[keyPath: keyPath])) }

        for replacement in replacements {
            guard lines.indices.contains(replacement.line) else { continue }
            lines[replacement.line] = replacement.content
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 解析

    private static func rawValueMap(from text: String) -> [String: String] {
        entries(in: text).mapValues { stringValue($0.valueRaw) }
    }

    private static func entries(in text: String) -> [String: Entry] {
        var result: [String: Entry] = [:]
        var stack: [(indent: Int, name: String)] = []
        let lines = text.components(separatedBy: "\n")

        for (index, line) in lines.enumerated() {
            guard !line.isEmpty else { continue }
            let leading = line.prefix(while: { $0 == " " }).count
            let content = String(line.dropFirst(leading))
            guard !content.hasPrefix("#"), let colon = content.firstIndex(of: ":") else { continue }

            let key = content[..<colon].trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }

            let afterColon = content[content.index(after: colon)...]
            var cursor = afterColon.startIndex
            while cursor < afterColon.endIndex, afterColon[cursor] == " " {
                afterColon.formIndex(after: &cursor)
            }

            if cursor >= afterColon.endIndex {
                // 无值的 section 头，入栈
                while let top = stack.last, top.indent >= leading { stack.removeLast() }
                stack.append((indent: leading, name: key))
                continue
            }

            let valueStart = cursor
            var valueEnd = afterColon.endIndex
            var inQuote = false
            var runner = valueStart
            while runner < afterColon.endIndex {
                let character = afterColon[runner]
                if inQuote {
                    if character == "\"" { inQuote = false }
                } else {
                    if character == "\"" { inQuote = true }
                    else if character == "#" { valueEnd = runner; break }
                }
                afterColon.formIndex(after: &runner)
            }

            while let top = stack.last, top.indent >= leading { stack.removeLast() }
            let path = (stack.map(\.name) + [key]).joined(separator: ".")

            let colonOffset = content.distance(from: content.startIndex, to: colon)
            let afterColonOffset = colonOffset + 1
            let valueStartOffset = afterColon.distance(from: afterColon.startIndex, to: valueStart)
            let valueEndOffset = afterColon.distance(from: afterColon.startIndex, to: valueEnd)

            let prefixIndex = line.index(line.startIndex, offsetBy: leading + afterColonOffset + valueStartOffset)
            let endIndex = line.index(line.startIndex, offsetBy: leading + afterColonOffset + valueEndOffset)

            let prefix = String(line[..<prefixIndex])
            let suffix = String(line[endIndex...])
            let valueRaw = String(afterColon[valueStart..<valueEnd])

            result[path] = Entry(keyPath: path, line: index, prefix: prefix, suffix: suffix, valueRaw: valueRaw)
        }
        return result
    }

    // MARK: - 类型转换

    private static func stringValue(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.count >= 2, value.first == "\"", value.last == "\"" {
            value = String(value.dropFirst().dropLast())
        }
        return value
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\n", with: "\n")
    }

    private static func intValue(_ raw: String) -> Int {
        Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }

    private static func boolValue(_ raw: String) -> Bool {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
    }

    private static func serialize(_ value: String) -> String {
        "\"" + value.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    private static func serialize(_ value: Int) -> String { "\(value)" }
    private static func serialize(_ value: Bool) -> String { value ? "true" : "false" }
}