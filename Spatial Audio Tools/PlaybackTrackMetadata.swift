import AVFoundation
import Foundation

enum PlaybackFormatLogo {
    static func resolve(_ format: String?) -> (asset: String, label: String)? {
        guard let format else { return nil }
        let key = format.lowercased().filter { $0.isLetter || $0.isNumber }
        switch key {
        case "flac", "alac", "applelossless":
            return ("SidebarLossless", "无损 · \(format)")
        case "eac3", "eac3joc", "dolbyatmos", "truehd", "dolbytruehd",
             "truehdwithdolbyatmos", "dolbytruehdwithdolbyatmos", "admbwf",
             "ac4", "ac4ims", "ac4l3", "ac4l4":
            return ("SidebarAtmos", "Dolby · \(format)")
        case "mpegh3d":
            return ("Sidebar360RA", "360 Reality Audio")
        case "audiovivid", "av3a":
            return ("SidebarAudioVivid", "Audio Vivid · av3a")
        default:
            return nil
        }
    }
}

struct PlaybackTrackMetadata: Sendable {
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let artworkData: Data?
    let audioFormat: String?
    var ac4MinimalCompatibilityLevel: Int?
    var productionCredits: [String] = []
    var audioVividInfo: AudioVividDecoder.Info?
    var channelAudioInfo: ChannelAudioInfo?
    var animatedArtworkURL: URL?

    var lyricCredits: [String] {
        var names: [String] = []
        for credit in productionCredits {
            guard let separator = credit.range(of: "  ") else { continue }
            let value = String(credit[separator.upperBound...])
            if !names.contains(value) { names.append(value) }
        }
        return names.isEmpty ? [] : ["创作者：" + names.joined(separator: "，")]
    }

    var durationText: String {
        guard duration.isFinite, duration > 0 else { return "--:--" }
        let seconds = Int(duration)
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60) }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

enum PlaybackMetadataReader {
    static func read(_ url: URL, resources: URL? = Bundle.main.resourceURL) async -> PlaybackTrackMetadata {
        async let probe = Task.detached(priority: .utility) {
            let result = probeFile(url, resources: resources)
            let level = result?.streams?.first?.displayName == "AC-4" ? inspectAC4(url, resources: resources) : nil
            return (result, ADMBWFInput.containsADM(url), level)
        }.value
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
        let (result, isADM, ac4Level) = await probe
        let vivid = await Task.detached(priority: .utility) {
            AudioVividDecoder.isCandidate(url) ? AudioVividDecoder.probe(url) : nil
        }.value
        let seconds: Double
        if let vivid {
            seconds = vivid.duration
        } else if let value = result?.format?.duration.flatMap(Double.init), value.isFinite, value > 0 {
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
            audioFormat: isADM ? "ADM BWF" : AudioVividDecoder.isCandidate(url) ? "Audio Vivid" : hasMHASSync(url) ? "MPEG-H 3D" : result?.streams?.first?.displayName,
            ac4MinimalCompatibilityLevel: ac4Level,
            productionCredits: productionCredits(from: tags), audioVividInfo: vivid,
            channelAudioInfo: isADM ? nil : result?.streams?.first?.channelAudioInfo,
            animatedArtworkURL: adjacentAnimatedArtwork(for: url)
        )
    }

    static func isAnimatedArtwork(_ url: URL) -> Bool {
        AudioImportFiles.isArtworkVideo(url)
    }

    static func adjacentAnimatedArtwork(for audio: URL) -> URL? {
        let candidate = audio.deletingLastPathComponent().appendingPathComponent("square_animated_artwork.mp4")
        guard let values = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isReadableKey]),
              values.isRegularFile == true, values.isReadable == true else { return nil }
        return candidate
    }

    static func productionCredits(from tags: [String: String]) -> [String] {
        let normalized = tags.reduce(into: [String: String]()) { values, entry in
            values[entry.key.lowercased().replacingOccurrences(of: "_", with: "")
                .replacingOccurrences(of: "-", with: "").replacingOccurrences(of: " ", with: "")] = entry.value
        }
        let roles = [("制作人", ["producer", "producedby"]), ("作曲", ["composer"]),
                     ("作词", ["lyricist", "writer"]), ("编曲", ["arranger"]),
                     ("混音", ["mixer", "mixengineer"])]
        return roles.compactMap { title, keys in
            guard let value = keys.compactMap({ normalized[$0]?.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !$0.isEmpty }) else { return nil }
            return "\(title)  \(value)"
        }
    }

    private struct Probe: Decodable, Sendable {
        struct Stream: Decodable, Sendable {
            let codec_name: String?
            let profile: String?
            let codec_tag_string: String?
            let channels: Int?
            let sample_rate: String?
            let channel_layout: String?

            var channelAudioInfo: ChannelAudioInfo? {
                // Atmos must retain its object decoder, rather than playing
                // only the backwards-compatible core. ADM is checked by the player.
                let description = profile?.lowercased() ?? ""
                guard codec_name != nil, codec_name != "ac4", !description.contains("atmos"), !description.contains("joc"),
                      !["MPEG-H 3D", "Audio Vivid"].contains(displayName ?? ""),
                      let channels, (1...64).contains(channels),
                      let rate = sample_rate.flatMap(Int.init), (8000...768000).contains(rate) else { return nil }
                return ChannelAudioInfo(sampleRate: rate, channels: channels, sourceLayout: channel_layout)
            }

            var displayName: String? {
                if ["mha1", "mhm1", "mha2", "mhm2"].contains(codec_tag_string ?? "") || codec_name?.contains("mpegh") == true { return "MPEG-H 3D" }
                if ["av3a", "avs3"].contains(codec_name ?? "") || codec_tag_string == "av3a" { return "Audio Vivid" }
                guard let codec = codec_name else { return nil }
                if codec == "eac3" {
                    let description = profile?.lowercased() ?? ""
                    return description.contains("atmos") || description.contains("joc") ? "E-AC-3 JOC" : "E-AC-3"
                }
                if codec == "ac4" { return "AC-4" }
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

    private static func probeFile(_ url: URL, resources: URL?) -> Probe? {
        let task = Process(), output = Pipe()
        task.executableURL = resources?.appendingPathComponent("OpenJOC/ffprobe")
        task.arguments = ["-v", "error", "-select_streams", "a:0", "-show_entries",
                          "format=duration:format_tags:stream=codec_name,profile,codec_tag_string,channels,sample_rate,channel_layout", "-of", "json", url.path]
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

    /// Fast classification independent of cover artwork and common tags.
    static func audioInput(_ url: URL, ac4PresentationIndex: Int = 0,
                           resources: URL? = Bundle.main.resourceURL) -> (format: String?, channels: ChannelAudioInfo?, ac4MinimalCompatibilityLevel: Int?) {
        let stream = probeFile(url, resources: resources)?.streams?.first
        let level = stream?.displayName == "AC-4" ? inspectAC4(url, presentationIndex: ac4PresentationIndex, resources: resources) : nil
        return (stream?.displayName, stream?.channelAudioInfo, level)
    }

    /// mdcompat is presentation syntax; ffprobe's generic AC-4 profile string
    /// does not distinguish the channel-based IMS and A-JOC routes.
    private static func inspectAC4(_ url: URL, presentationIndex: Int = 0, resources: URL?) -> Int? {
        guard let executable = resources?.appendingPathComponent("MacinDecodeAC4/macinac4") else { return nil }
        let task = Process(), output = Pipe()
        task.executableURL = executable
        task.arguments = ["inspect", "--format", "json", url.path]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let result = root["result"] as? [String: Any],
                  let inspection = result["inspectResult"] as? [String: Any],
                  let presentations = inspection["presentations"] as? [[String: Any]],
                  presentations.indices.contains(presentationIndex) else { return nil }
            let presentation = presentations[presentationIndex]
            guard let compatibility = presentation["minimal_compatibility_level"] as? [String: Any],
                  compatibility["status"] as? String == "present",
                  let level = compatibility["value"] as? Int else { return nil }
            return level
        } catch { return nil }
    }

    static func hasMHASSync(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return handle.readData(ofLength: 3).starts(with: [0xC0, 0x01, 0xA5])
    }
}
