import AVFoundation
import Foundation

struct PlaybackTrackMetadata: Sendable {
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let artworkData: Data?
    let audioFormat: String?

    var durationText: String {
        guard duration.isFinite, duration > 0 else { return "--:--" }
        let seconds = Int(duration)
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

enum PlaybackMetadataReader {
    static func read(_ url: URL) async -> PlaybackTrackMetadata {
        async let probe = Task.detached(priority: .utility) { probeFile(url) }.value
        let asset = AVURLAsset(url: url)
        let common = (try? await asset.load(.commonMetadata)) ?? []
        var strings: [AVMetadataKey: String] = [:]
        var artwork: Data?
        for item in common {
            guard let key = item.commonKey else { continue }
            if key == .commonKeyArtwork {
                artwork = try? await item.load(.dataValue)
            } else if [.commonKeyTitle, .commonKeyArtist, .commonKeyAlbumName].contains(key),
                      let value = try? await item.load(.stringValue), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                strings[key] = value
            }
        }
        let result = await probe
        let seconds: Double
        if let value = result?.format?.duration.flatMap(Double.init), value.isFinite, value > 0 {
            seconds = value
        } else {
            let time = try? await asset.load(.duration)
            let value = time.map(CMTimeGetSeconds) ?? 0
            seconds = value.isFinite && value > 0 ? value : 0
        }
        let tags = (result?.format?.tags ?? [:]).reduce(into: [String: String]()) { $0[$1.key.lowercased()] = $1.value }
        func text(_ key: AVMetadataKey, tag: String, fallback: String) -> String {
            let value = (strings[key] ?? tags[tag] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return value.isEmpty ? fallback : value
        }
        return PlaybackTrackMetadata(
            title: text(.commonKeyTitle, tag: "title", fallback: url.deletingPathExtension().lastPathComponent),
            artist: text(.commonKeyArtist, tag: "artist", fallback: "未知歌手"),
            album: text(.commonKeyAlbumName, tag: "album", fallback: ""),
            duration: seconds, artworkData: artwork,
            audioFormat: hasMHASSync(url) ? "MPEG-H 3D" : result?.streams?.first?.displayName
        )
    }

    private struct Probe: Decodable, Sendable {
        struct Stream: Decodable, Sendable {
            let codec_name: String?
            let profile: String?
            let codec_tag_string: String?

            var displayName: String? {
                if ["mha1", "mhm1", "mha2", "mhm2"].contains(codec_tag_string ?? "") || codec_name?.contains("mpegh") == true { return "MPEG-H 3D" }
                guard let codec = codec_name else { return nil }
                if codec == "eac3" {
                    let description = profile?.lowercased() ?? ""
                    return description.contains("atmos") || description.contains("joc") ? "E-AC-3 JOC" : "E-AC-3"
                }
                return codec.hasPrefix("pcm_") ? "PCM" : codec.uppercased()
            }
        }
        struct Format: Decodable, Sendable {
            let duration: String?
            let tags: [String: String]?
        }
        let format: Format?
        let streams: [Stream]?
    }

    private static func probeFile(_ url: URL) -> Probe? {
        let task = Process(), output = Pipe()
        task.executableURL = Bundle.main.resourceURL?.appendingPathComponent("OpenJOC/ffprobe")
        task.arguments = ["-v", "error", "-select_streams", "a:0", "-show_entries",
                          "format=duration:format_tags=title,artist,album:stream=codec_name,profile,codec_tag_string", "-of", "json", url.path]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else { return nil }
            return try JSONDecoder().decode(Probe.self, from: data)
        } catch { return nil }
    }

    static func hasMHASSync(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return handle.readData(ofLength: 3).starts(with: [0xC0, 0x01, 0xA5])
    }
}
