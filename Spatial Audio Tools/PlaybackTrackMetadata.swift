import AVFoundation
import Foundation

enum PlaybackFormatLogo {
    static func displayTitle(_ format: String?) -> String? {
        switch format {
        case "Dolby TrueHD": return "TrueHD"
        case TrueHDInput.atmosFormat, TrueHDInput.cbiFormat: return "TrueHD with Atmos"
        case "AC-4 声道型", "AC-4 Channel-Based", "AC-4 音乐与音效 + 对白": return "AC-4 CB"
        default: return format
        }
    }

    static func resolve(_ format: String?) -> (asset: String, label: String)? {
        guard let format else { return nil }
        let key = format.lowercased().filter { $0.isLetter || $0.isNumber }
        switch key {
        case "flac", "alac", "applelossless":
            return ("SidebarLossless", "无损 · \(format)")
        case "ac3", "eac3", "eac3joc", "dolbyatmos", "truehd", "dolbytruehd",
             "dolbytruehdatmoscbi", "truehdwithatmos", "truehdwithdolbyatmos", "dolbytruehdwithdolbyatmos", "admbwf",
             "ac4", "ac4cb", "ac4pbde", "ac4ims", "ac4l3", "ac4l4":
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
    var explicit360RA = false
    var ac4MinimalCompatibilityLevel: Int?
    var ac4PresentationLabels: [String] = []
    var ac4DialogueOutput: String?
    var ac4ChannelLayout: String? = nil
    var productionCredits: [String] = []
    var audioVividInfo: AudioVividDecoder.Info?
    var channelAudioInfo: ChannelAudioInfo?
    var animatedArtworkURL: URL?
    var audioTrackIndex = 0

    var playbackDisplayFormat: String? {
        guard audioFormat == "AC-4" else { return PlaybackFormatLogo.displayTitle(audioFormat) }
        if ac4PresentationLabels.count > 1 { return "AC-4 PBDE" }
        let route = AC4PresentationRoute(minimalCompatibilityLevel: ac4MinimalCompatibilityLevel,
                                         hasDialogue: ac4DialogueOutput != nil)
        return PlaybackFormatLogo.displayTitle(route.formatTitle)
    }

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

enum EB3Burst {
    static let headerSize = 16
    static let size = 4_624

    static func hasValidHeader(_ data: Data) -> Bool {
        data.count >= headerSize + 2 && data.starts(with: [0x01, 0x10, 0, 1])
            && data[headerSize] == 0x0b && data[headerSize + 1] == 0x77
    }

    static func decoderInput(_ source: URL, in directory: URL) throws -> URL {
        guard PlaybackMetadataReader.eb3Duration(source) != nil else { return source }
        let destination = directory.appendingPathComponent("eb3-input.ec3")
        try unwrap(source, to: destination)
        return destination
    }

    static func unwrap(_ source: URL, to destination: URL, bursts: Range<Int>? = nil) throws {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        try Data().write(to: destination)
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        if let bursts { try input.seek(toOffset: UInt64(bursts.lowerBound * size)) }
        var remaining = bursts?.count ?? Int.max
        while remaining > 0, let burst = try input.read(upToCount: size), !burst.isEmpty {
            remaining -= 1
            guard burst.count == size, hasValidHeader(burst) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            try output.write(contentsOf: burst.dropFirst(headerSize))
        }
    }
}

enum PlaybackMetadataReader {
    // This EB3 burst format carries one 32 ms E-AC-3 access unit per burst.
    static func eb3Duration(_ url: URL) -> Double? {
        guard url.pathExtension.lowercased() == "eb3",
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        let stride = UInt64(EB3Burst.size)
        do {
            let size = try file.seekToEnd()
            guard size >= stride, size.isMultiple(of: stride) else { return nil }
            for offset in Set([UInt64(0), min(stride, size - stride), size - stride]) {
                try file.seek(toOffset: offset)
                guard let header = try file.read(upToCount: EB3Burst.headerSize + 2),
                      EB3Burst.hasValidHeader(header) else { return nil }
            }
            return Double(size / stride) * 0.032
        } catch { return nil }
    }

    static func read(_ url: URL, resources: URL? = Bundle.main.resourceURL) async -> PlaybackTrackMetadata {
        async let probe = Task.detached(priority: .utility) {
            let result = probeFile(url, resources: resources)
            let level = result?.preferredAudioStream?.displayName == "AC-4" ? inspectAC4(url, resources: resources) : nil
            return (result, ADMBWFInput.containsADM(url), level, playbackFormat(result, url: url, resources: resources))
        }.value
        async let durationScan = Task.detached(priority: .userInitiated) {
            TrueHDInput.rawDuration(url)
        }.value
        let (result, isADM, ac4Level, detectedFormat) = await probe
        let rawTrueHD = result?.preferredAudioStream?.codec_name == "truehd"
            && TrueHDInput.rawExtensions.contains(url.pathExtension.lowercased())
        let rawDuration = await durationScan
        let asset = AVURLAsset(url: url)
        let common = rawTrueHD ? [] : (try? await asset.load(.commonMetadata)) ?? []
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
        let vivid = await Task.detached(priority: .utility) {
            AudioVividDecoder.isCandidate(url) ? AudioVividDecoder.probe(url) : nil
        }.value
        let seconds: Double
        if let vivid {
            seconds = vivid.duration
        } else if let eb3Duration = eb3Duration(url) {
            seconds = eb3Duration
        } else if let rawDuration {
            seconds = rawDuration
        } else if let stream = result?.preferredAudioStream, stream.codec_name == "truehd",
                  let value = stream.duration.flatMap(Double.init), value.isFinite, value > 0 {
            seconds = value
        } else if let value = result?.format?.duration.flatMap(Double.init), value.isFinite, value > 0 {
            seconds = value
        } else if let value = ac4Level?.duration {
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
            audioFormat: isADM ? "ADM BWF" : AudioVividDecoder.isCandidate(url) ? "Audio Vivid" : hasMHASSync(url) ? "MPEG-H 3D" : detectedFormat,
            explicit360RA: (Array(tags.values) + Array((result?.preferredAudioStream?.tags ?? [:]).values)).contains {
                ["360ra", "360 reality audio", "sony 360 reality audio"].contains($0.lowercased().trimmingCharacters(in: .whitespaces))
            },
            ac4MinimalCompatibilityLevel: ac4Level?.level,
            ac4PresentationLabels: ac4Level?.labels ?? [], ac4DialogueOutput: ac4Level?.dialogueOutput, ac4ChannelLayout: ac4Level?.channelLayout,
            productionCredits: productionCredits(from: tags), audioVividInfo: vivid,
            channelAudioInfo: isADM ? nil : result?.preferredAudioStream?.channelAudioInfo,
            animatedArtworkURL: adjacentAnimatedArtwork(for: url),
            audioTrackIndex: result?.preferredAudioTrackIndex ?? 0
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
            let tags: [String:String]?
            let codec_name: String?
            let profile: String?
            let codec_tag_string: String?
            let channels: Int?
            let sample_rate: String?
            let duration: String?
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
                if codec == "truehd" { return TrueHDInput.formatTitle(profile: profile) }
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

        var preferredAudioTrackIndex: Int {
            guard let streams else { return 0 }
            if streams.first?.codec_name == "ac3", let hd = streams.firstIndex(where: { $0.codec_name == "truehd" }) {
                return hd
            }
            guard ["aac", "ac3", "eac3", "alac", "mp3"].contains(streams.first?.codec_name ?? "") else { return 0 }
            return streams.firstIndex { $0.displayName == "E-AC-3 JOC" } ?? 0
        }

        var preferredAudioStream: Stream? {
            streams?.dropFirst(preferredAudioTrackIndex).first
        }
    }

    private static func probeFile(_ url: URL, resources: URL?) -> Probe? {
        let task = Process(), output = Pipe()
        task.executableURL = resources?.appendingPathComponent("OpenJOC/ffprobe")
        task.arguments = ["-v", "error", "-select_streams", "a", "-show_entries",
                          "format=duration:format_tags:stream=codec_name,profile,codec_tag_string,channels,sample_rate,channel_layout,duration:stream_tags", "-of", "json"] + TrueHDInput.rawDemuxerArguments(for: url) + [url.path]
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
    static func audioInput(_ url: URL, ac4PresentationIndex: Int = 0, defaultPBDE: Bool = false,
                           resources: URL? = Bundle.main.resourceURL) -> (format: String?, channels: ChannelAudioInfo?, ac4MinimalCompatibilityLevel: Int?, ac4PresentationLabels: [String], ac4DialogueOutput: String?, ac4ChannelLayout: String?, audioTrackIndex: Int) {
        let probe = probeFile(url, resources: resources)
        let stream = probe?.preferredAudioStream
        let level = stream?.displayName == "AC-4" ? inspectAC4(url, presentationIndex: ac4PresentationIndex, defaultPBDE: defaultPBDE, resources: resources) : nil
        return (playbackFormat(probe, url: url, resources: resources), stream?.channelAudioInfo, level?.level, level?.labels ?? [], level?.dialogueOutput, level?.channelLayout, probe?.preferredAudioTrackIndex ?? 0)
    }

    private static func playbackFormat(_ probe: Probe?, url: URL, resources: URL?) -> String? {
        let format = probe?.preferredAudioStream?.displayName
        if format == TrueHDInput.atmosFormat,
           TrueHDInput.isCBI(url, track: probe?.preferredAudioTrackIndex ?? 0, resources: resources) {
            return TrueHDInput.cbiFormat
        }
        return format
    }

    private static func readAC4(_ arguments: [String], url: URL, resources: URL?) -> [String: Any]? {
        guard let executable = resources?.appendingPathComponent("MacinDecodeAC4/macinac4") else { return nil }
        let task = Process(), output = Pipe()
        task.executableURL = executable
        task.arguments = arguments + [url.path]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            task.waitUntilExit()
            guard task.terminationStatus == 0,
                  let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return root["result"] as? [String: Any]
        } catch { return nil }
    }

    struct AC4TreeNode: Identifiable, Sendable {
        let id: Int
        let title: String
        var children: [AC4TreeNode]? = nil
    }

    static func ac4Trees(_ url: URL, resources: URL?) -> [Int: [AC4TreeNode]] {
        let result = readAC4(["trace"], url: url, resources: resources)
        let validation = result?["validation"] as? [String: Any]
        let topology = validation?["topology"] as? [String: Any]
        let observations = topology?["observations"] as? [String: Any]
        let frame = observations?["first_frame"] as? [String: Any]
        let groups = frame?["substream_groups"] as? [[String: Any]] ?? []
        let presentations = frame?["presentations"] as? [[String: Any]] ?? []
        var trees: [Int: [AC4TreeNode]] = [:]
        for presentation in presentations {
            guard let index = presentation["index"] as? Int,
                  let references = presentation["group_indices"] as? [Int] else { continue }
            let config = presentation["config"] as? [String: Any]
            let hasDialogue = config?["role"] as? String == "music_and_effects+dialogue"
            trees[index] = references.enumerated().map { position, reference in
                let group = groups.first { $0["index"] as? Int == reference }
                let substreams = group?["substreams"] as? [[String: Any]] ?? []
                let children = substreams.enumerated().map { offset, stream in
                    let number = stream["substream_index"] as? Int
                    let kind = stream["kind"] as? String
                    let details: String?
                    switch kind {
                    case "ajoc": details = "A-JOC"
                    case "direct_object": details = (stream["objects"] as? Int).map { "\($0) 个对象" } ?? "音频对象"
                    default: details = stream["channel_mode"] as? String
                    }
                    let title = number.map { "子流 \($0)" } ?? "子流 #\(offset + 1)"
                    return AC4TreeNode(id: offset, title: [title, details].compactMap { $0 }.joined(separator: " · "))
                }
                let role = hasDialogue ? (position == 0 ? "音乐与音效" : "对白") : nil
                let title = ["分组 #\(reference + 1)", role].compactMap { $0 }.joined(separator: " · ")
                return AC4TreeNode(id: position, title: title, children: children.isEmpty ? nil : children)
            }
        }
        return trees
    }

    /// mdcompat is presentation syntax; ffprobe's generic AC-4 profile string
    /// does not distinguish the channel-based IMS and A-JOC routes.
    struct PresentationInfo {
        let language: String?
        let format: String
    }

    static func mediaInfoLanguages(_ url: URL) -> [Int: String] {
        mediaInfoPresentations(url).compactMapValues(\.language)
    }

    static func mediaInfoPresentations(_ url: URL) -> [Int: PresentationInfo] {
        guard let path = ["/opt/homebrew/bin/mediainfo", "/usr/local/bin/mediainfo"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { return [:] }
        let task = Process(), output = Pipe()
        task.executableURL = URL(fileURLWithPath: path)
        task.arguments = ["--Full", "--Output=JSON", url.path]
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return [:] }
        let timeout = DispatchWorkItem { if task.isRunning { task.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        defer { timeout.cancel() }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0,
              let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let media = root["media"] as? [String: Any],
              let tracks = media["track"] as? [[String: Any]],
              let audio = tracks.first(where: { $0["@type"] as? String == "Audio" && $0["Format"] as? String == "AC-4" }),
              let extra = audio["extra"] as? [String: Any],
              let presentations = extra["Presentation"] as? [[String: Any]] else { return [:] }
        typealias Entry = [String: Any]
        func positions(_ value: Any?) -> [Int] {
            if let number = value as? Int { return [number] }
            return (value as? String ?? "").split(separator: "+").compactMap {
                Int($0.trimmingCharacters(in: .whitespaces))
            }
        }
        func indexed(_ key: String) -> [Int: Entry] {
            let entries = extra[key] as? [Entry] ?? (extra[key] as? Entry).map { [$0] } ?? []
            var result: [Int: Entry] = [:]
            for (offset, entry) in entries.enumerated() {
                result[positions(entry["Pos"]).first ?? offset] = entry
            }
            return result
        }
        let groups = indexed("Group")
        let streams = indexed("Substream")
        var result: [Int: PresentationInfo] = [:]
        for (offset, entry) in presentations.enumerated() {
            let index = positions(entry["Pos"]).first ?? offset
            var modes: [String] = []
            var objects = 0
            var seen = Set<Int>()
            for groupID in positions(entry["LinkedTo_Group_Pos"]) {
                guard let group = groups[groupID] else { continue }
                let count = positions(group["NumberOfObjects"]).first
                objects += count ?? 0
                for id in positions(group["LinkedTo_Substream_Pos"]) where seen.insert(id).inserted {
                    guard let stream = streams[id] else { continue }
                    if count == nil { objects += positions(stream["NumberOfObjects"]).first ?? 0 }
                    guard let raw = stream["ChannelMode"] as? String,
                          !raw.lowercased().hasSuffix("objects"), !raw.lowercased().hasSuffix("object") else { continue }
                    let mode = raw.components(separatedBy: " (")[0].replacingOccurrences(of: "A-JOC", with: "AJOC")
                    if !mode.isEmpty { modes.append(mode == "Stereo" ? "2.0" : mode) }
                }
            }
            if objects > 0 { modes.append("\(objects) objects") }
            result[index] = PresentationInfo(language: entry["Language"] as? String,
                                             format: modes.joined(separator: " + "))
        }
        return result
    }

    static func languageName(_ code: String?) -> String? {
        guard let tag = code?.trimmingCharacters(in: .whitespacesAndNewlines),
              let base = tag.split(whereSeparator: { $0 == "-" || $0 == "_" }).first,
              !["und", "zxx"].contains(base.lowercased()) else { return nil }
        return Locale(identifier: "zh-Hans").localizedString(forLanguageCode: base.lowercased()) ?? tag
    }

    private static func inspectAC4(_ url: URL, presentationIndex: Int = 0, defaultPBDE: Bool = false, resources: URL?)
        -> (level: Int?, duration: Double?, labels: [String], dialogueOutput: String?, channelLayout: String?)? {
        func readResult(_ arguments: [String]) -> [String: Any]? {
            readAC4(arguments, url: url, resources: resources)
        }

        func authoredName(at index: Int, in trace: [String: Any]?) -> String? {
            let source = trace?["source"] as? [String: Any]
            let configuration = source?["dac4"] as? [String: Any]
            let namedPresentations = configuration?["presentations"] as? [[String: Any]] ?? []
            let entry = namedPresentations.first { $0["index"] as? Int == index }
            let details = entry?["details"] as? [String: Any]
            let alternative = details?["alternative"] as? [String: Any]
            let name = alternative?["presentation_name"] as? [String: Any]
            let value = (name?["utf8"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value.flatMap { $0.isEmpty ? nil : $0 }
        }

        func tocPresentations(in trace: [String: Any]?) -> [[String: Any]]? {
            let validation = trace?["validation"] as? [String: Any]
            let topology = validation?["topology"] as? [String: Any]
            let observations = topology?["observations"] as? [String: Any]
            let frame = observations?["first_frame"] as? [String: Any]
            return frame?["presentations"] as? [[String: Any]]
        }

        func groupLabel(_ entry: [String: Any]?, language: String?) -> String? {
            let config = entry?["config"] as? [String: Any]
            if config?["role"] as? String == "music_and_effects+dialogue" {
                return "音乐与音效 + 对白" + (language.map { "（\($0)）" } ?? "")
            }
            guard let groups = entry?["group_indices"] as? [Int], !groups.isEmpty else { return nil }
            return groups.map { "组 \($0)" }.joined(separator: " + ")
        }

        if let inspection = readResult(["inspect", "--format", "json"])?["inspectResult"] as? [String: Any],
           let presentations = inspection["presentations"] as? [[String: Any]], !presentations.isEmpty {
            let firstSummary = (presentations[0]["summary"] as? [String: Any])?["value"] as? String
            let useFirst = defaultPBDE && firstSummary?.contains("music_and_effects+dialogue") == true
            let presentation = presentations[!useFirst && presentations.indices.contains(presentationIndex) ? presentationIndex : 0]
            let compatibility = presentation["minimal_compatibility_level"] as? [String: Any]
            let summary = (presentation["summary"] as? [String: Any])?["value"] as? String
            let source = inspection["source"] as? [String: Any]
            let seconds = (source?["duration"] as? [String: Any])?["value"] as? Double
            // A single presentation needs only inspect. Trace scans the full stream.
            let trace = presentations.count > 1 ? readResult(["trace"]) : nil
            let traceEntries = tocPresentations(in: trace) ?? []
            let languages = traceEntries.isEmpty ? [:] : mediaInfoLanguages(url)
            let labels = presentations.enumerated().map { index, entry in
                if let name = authoredName(at: index, in: trace) { return name }
                let code = (entry["language"] as? [String: Any])?["value"] as? String
                let language = languageName(code ?? languages[index])
                let type = (entry["presentation_type"] as? [String: Any])?["value"] as? String
                let category = type == "Main" ? "主音轨" : type
                let traceEntry = traceEntries.first { $0["index"] as? Int == index }
                let group = groupLabel(traceEntry, language: language)
                if let group, group.hasPrefix("音乐与音效") { return "呈现 #\(index + 1) · \(group)" }
                return (["呈现 #\(index + 1)"] + [group, language, category].compactMap { $0 }).joined(separator: " · ")
            }
            return (compatibility?["value"] as? Int, seconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
                        ?? QueueAudioInspection.inspectAC4Catalogue(url, resources: resources).duration,
                    labels, summary?.contains("music_and_effects+dialogue") == true ? "5.1" : nil,
                    summary?.split(separator: " ").first.map(String.init))
        }

        // Inspect can fail on audio payload syntax even when the TOC is readable.
        guard let trace = readResult(["trace"]),
              let validation = trace["validation"] as? [String: Any],
              let topology = validation["topology"] as? [String: Any],
              let observations = topology["observations"] as? [String: Any],
              let frame = observations["first_frame"] as? [String: Any],
              let presentations = frame["presentations"] as? [[String: Any]], !presentations.isEmpty else { return nil }
        let firstRole = (presentations[0]["config"] as? [String: Any])?["role"] as? String
        let useFirst = defaultPBDE && firstRole == "music_and_effects+dialogue"
        let presentation = presentations[!useFirst && presentations.indices.contains(presentationIndex) ? presentationIndex : 0]
        guard (presentation["config"] as? [String: Any])?["role"] as? String == "music_and_effects+dialogue" else { return nil }
        let groups = frame["substream_groups"] as? [[String: Any]] ?? []
        let bedIndex = (presentation["group_indices"] as? [Int])?.first
        let bed = groups.first { ($0["index"] as? Int) == bedIndex }
        let substreams = bed?["substreams"] as? [[String: Any]]
        let layout = (substreams?.count == 1 && substreams?.first?["channel_mode"] as? String == "stereo") ? "2.0" : "5.1"
        let languages = mediaInfoLanguages(url)
        let labels = presentations.enumerated().map { index, entry in
            authoredName(at: index, in: trace) ?? ["呈现 #\(index + 1)", groupLabel(entry, language: languageName(languages[index]))].compactMap { $0 }.joined(separator: " · ")
        }
        return (presentation["md_compat"] as? Int,
                QueueAudioInspection.inspectAC4Catalogue(url, resources: resources).duration, labels, layout, nil)
    }

    static func hasMHASSync(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return handle.readData(ofLength: 3).starts(with: [0xC0, 0x01, 0xA5])
    }
}

nonisolated enum JOCTrackInput {
    static func extract(_ file: URL, ordinal: Int, resources: URL, work: URL) throws -> URL {
        let url = work.appendingPathComponent("selected-\(ordinal).ec3")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let temp = work.appendingPathComponent(UUID().uuidString + ".ec3")
        defer { try? FileManager.default.removeItem(at: temp) }
        let child = Process()
        child.executableURL = resources.appendingPathComponent("OpenJOC/ffmpeg")
        child.arguments = ["-nostdin", "-v", "error", "-i", file.path, "-map", "0:a:\(ordinal)",
                           "-c:a", "copy", "-f", "eac3", temp.path]
        child.standardOutput = FileHandle.nullDevice
        child.standardError = FileHandle.nullDevice
        try child.run()
        child.waitUntilExit()
        guard child.terminationStatus == 0, (try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else {
            throw NSError(domain: "JOCTrackInput", code: 1, userInfo: [NSLocalizedDescriptionKey: "无法读取所选 Atmos 音轨"])
        }
        try FileManager.default.moveItem(at: temp, to: url)
        return url
    }
}
