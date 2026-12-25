import Foundation

/// Native AVS3 source decoder. MP4 tracks are demuxed by bundled FFmpeg;
/// object-bearing files retain their decoded bed and object source channels.
enum AudioVividDecoder {
    struct Info: Decodable, Sendable {
        let sampleRate: Int
        let channels: Int
        let frames: Int
        let duration: Double
        let channelOrder: String
        var objectCount: Int? = nil

        var sourceChannelNames: [String] {
            let bed = channelOrder.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            return bed + (0..<(objectCount ?? 0)).map { "Object \($0 + 1)" }
        }

        var sourceChannelOrder: String { sourceChannelNames.joined(separator: ", ") }

        var bedLayout: RenderLayout {
            let names = Array(channelOrder.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.prefix(max(0, channels - (objectCount ?? 0))))
            let title = RASpeakerLayout.vividLayouts.first { $0.channelLabels == names }?.title ?? "AV3A \(names.count)ch"
            return RenderLayout(name: title, channels: names.count,
                                channelOrder: names.joined(separator: ", "), hasStandardWaveMask: false)
        }

        var rawSourceLayout: RenderLayout {
            let bedCount = channels - (objectCount ?? 0)
            let bedNames = Array(sourceChannelNames.prefix(max(0, bedCount)))
            let bedTitle = RASpeakerLayout.vividLayouts.first { $0.channelLabels == bedNames }?.title
                ?? "AV3A \(bedCount)ch"
            let objects = objectCount ?? 0
            return RenderLayout(name: "\(bedTitle) + \(objects) 对象（原始声道）",
                                channels: channels, channelOrder: sourceChannelOrder,
                                hasStandardWaveMask: false)
        }

        var playbackLayouts: [RenderLayout] {
            if (objectCount ?? 0) > 0 { return [rawSourceLayout] }
            return RASpeakerLayout.vividLayouts(for: [self]).map(\.vividPlaybackLayout)
        }

        func supports(_ speakers: [String]) -> Bool {
            // Object PCM is preserved as source channels; it is not rendered
            // into arbitrary target speakers by this decoder.
            if (objectCount ?? 0) > 0 { return speakers == sourceChannelNames }
            let source = Set(channelOrder.split(separator: ",").map(String.init))
            return speakers == ["C"] || (!speakers.isEmpty && Set(speakers).isSubset(of: source))
        }
    }

    static func executable(in resources: URL) -> URL {
        resources.appendingPathComponent("AudioVivid/vivid")
    }

    static func isCandidate(_ url: URL) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        var bytes = [UInt8](file.readData(ofLength: 612))
        if bytes.starts(with: [0xff, 0xf2]) { return true }
        if bytes.count >= 12, bytes[4..<8].elementsEqual(Array("ftyp".utf8)) {
            return hasMP4VividTrack(file)
        }
        let isTransport = [188, 192, 204].contains { size in
            let prefix = size == 192 ? 4 : 0
            return bytes.count > prefix + size * 2 && bytes[prefix] == 0x47 &&
                bytes[prefix + size] == 0x47 && bytes[prefix + size * 2] == 0x47
        }
        guard isTransport else { return false }
        bytes.append(contentsOf: file.readData(ofLength: 1_048_576 - bytes.count))
        // Recognize AV3A PES payloads in TS, M2TS and 204-byte transport streams.
        for size in [188, 192, 204] {
            let prefix = size == 192 ? 4 : 0
            guard bytes.count > prefix + size * 2, bytes[prefix] == 0x47,
                  bytes[prefix + size] == 0x47, bytes[prefix + size * 2] == 0x47 else { continue }
            for base in stride(from: prefix, through: bytes.count - 188, by: size) {
                guard bytes[base] == 0x47, bytes[base + 1] & 0x40 != 0, bytes[base + 3] & 0x10 != 0 else { continue }
                let start = base + 4 + (bytes[base + 3] & 0x20 != 0 ? 1 + Int(bytes[base + 4]) : 0)
                guard start + 9 <= base + 188, bytes[start...start + 2].elementsEqual([0, 0, 1]) else { continue }
                let payload = start + 9 + Int(bytes[start + 8])
                if payload + 2 <= base + 188, bytes[payload] == 0xff, bytes[payload + 1] == 0xf2 { return true }
            }
        }
        return false
    }

    /// Inspect sample descriptions, skipping mdat and artwork. A .m4a suffix
    /// alone must never classify AAC/ALAC files as Audio Vivid.
    private static func hasMP4VividTrack(_ file: FileHandle) -> Bool {
        do {
            let end = try file.seekToEnd()
            func word(_ bytes: [UInt8], _ offset: Int, _ count: Int) -> UInt64 {
                bytes[offset..<offset + count].reduce(0) { ($0 << 8) | UInt64($1) }
            }
            func scan(_ start: UInt64, _ limit: UInt64, _ depth: Int) throws -> Bool {
                guard depth < 8 else { return false }
                var position = start
                while position <= limit, limit - position >= 8 {
                    try file.seek(toOffset: position)
                    let header = [UInt8](try file.read(upToCount: 16) ?? Data())
                    guard header.count >= 8 else { return false }
                    var length = word(header, 0, 4)
                    let type = String(decoding: header[4..<8], as: UTF8.self)
                    var headerLength: UInt64 = 8
                    if length == 1 {
                        guard header.count >= 16 else { return false }
                        length = word(header, 8, 8); headerLength = 16
                    } else if length == 0 { length = limit - position }
                    guard length >= headerLength, length <= limit - position else { return false }
                    if type == "av3a", depth == 6 { return true }
                    if ["moov", "trak", "mdia", "minf", "stbl", "stsd"].contains(type) {
                        let prefix: UInt64 = type == "stsd" ? 8 : 0
                        if length >= headerLength + prefix,
                           try scan(position + headerLength + prefix, position + length, depth + 1) { return true }
                    }
                    position += length
                }
                return false
            }
            return try scan(0, end, 0)
        } catch { return false }
    }

    static func probe(_ input: URL, resources: URL? = Bundle.main.resourceURL) -> Info? {
        probeResult(input, resources: resources).info
    }

    /// Read one CRC-checked frame to select a layout before playback starts.
    static func inspect(_ input: URL, resources: URL? = Bundle.main.resourceURL) -> Info? {
        readInfo(input, command: "inspect", resources: resources).info
    }

    static func probeResult(_ input: URL, resources: URL? = Bundle.main.resourceURL) -> (info: Info?, error: String?) {
        readInfo(input, command: "probe", resources: resources)
    }

    private static func readInfo(_ input: URL, command: String, resources: URL?) -> (info: Info?, error: String?) {
        guard let resources else { return (nil, "无法定位 Audio Vivid 解码器") }
        let process = Process(), pipe = Pipe()
        process.executableURL = executable(in: resources)
        process.arguments = [command, input.path]
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let detail = String(decoding: data.suffix(2048), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                return (nil, detail.isEmpty ? "无法读取 Audio Vivid 音频结构" : detail)
            }
            return (try JSONDecoder().decode(Info.self, from: data), nil)
        } catch { return (nil, error.localizedDescription) }
    }
}
