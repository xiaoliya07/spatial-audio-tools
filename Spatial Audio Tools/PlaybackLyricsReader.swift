import AVFoundation
import Foundation

/// Resolve local lyrics before cached and embedded lyrics.
enum PlaybackLyricsReader {
    static func sidecarStamp(_ file: URL) async -> [Date?] {
        await Task.detached(priority: .utility) {
            MusicPlaybackBridge.lyricCandidates(for: file).map {
                try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
        }.value
    }

    static func readSidecar(_ url: URL) async throws -> String? {
        try Task.checkCancellation()
        let text = await Task.detached(priority: .utility) {
            normalized(MusicPlaybackBridge.readSiblingLyrics(for: url))
        }.value
        try Task.checkCancellation()
        return text
    }

    static func read(_ url: URL) async throws -> String? {
        if let local = try await readSidecar(url) { return local }
        return try await readFallback(url)
    }

    static func readFallback(_ url: URL) async throws -> String? {
        try Task.checkCancellation()
        // 下载器解析播放时带回来的独立歌词文件优先，它通常是逐字 TTML。
        if let cached = MusicLyricsCache.text(for: url), let text = normalized(cached) {
            return text
        }
        let asset = AVURLAsset(url: url)
        let native = try? await asset.load(.lyrics)
        try Task.checkCancellation()
        if let text = normalized(native) { return text }

        // AVFoundation doesn't expose every container's lyric tags (e.g. Vorbis).
        let result = await Task.detached(priority: .utility) { probe(url) }.value
        try Task.checkCancellation()
        return result
    }

    private struct Tags: Decodable {
        struct Entry: Decodable { let tags: [String: String]? }
        let format: Entry?
        let streams: [Entry]?
    }

    private static func probe(_ url: URL) -> String? {
        guard let executable = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/ffprobe") else { return nil }
        let process = Process(), output = Pipe()
        process.executableURL = executable
        process.arguments = ["-v", "error", "-probesize", "1048576", "-analyzeduration", "1000000",
                             "-select_streams", "a:0", "-show_entries",
                             "format_tags:stream_tags", "-of", "json", url.path]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0, let tags = try? JSONDecoder().decode(Tags.self, from: data) else { return nil }
            for entry in [tags.format].compactMap({ $0 }) + (tags.streams ?? []) {
                for (key, value) in (entry.tags ?? [:]).sorted(by: { $0.key < $1.key }) {
                    let key = key.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "")
                    if key == "lyrics" || key == "unsyncedlyrics" || key == "syncedlyrics" || key.hasPrefix("lyrics") {
                        if let text = normalized(value) { return text }
                    }
                }
            }
        } catch { return nil }
        return nil
    }

    private static func normalized(_ text: String?) -> String? {
        guard let text else { return nil }
        let value = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\0", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}
