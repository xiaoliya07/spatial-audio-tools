import Foundation

/// Reads chunk headers without loading the PCM payload, including RF64/BW64.
struct ADMBWFInput {
    struct Chunk { let offset: UInt64; let size: UInt64 }
    struct Channel { let source: Int; let track: ADMObjectTrack; let object: Bool; let lfe: Bool }

    /// A prepared, random-access view of the interleaved PCM in an ADM BWF.
    /// Playback reads only the requested sample range; it never creates a
    /// second full-length PCM file.
    final class Prepared: @unchecked Sendable {
        let sampleRate: Int
        let channels: Int
        let frameCount: Int64
        let hasLFE: Bool
        let timeline: ADMObjectTimeline
        let beds: [ADMObjectTrack]
        private let pcm: Chunk
        private let stride: Int
        private let bits: Int
        private let codec: UInt16
        private let orderedChannels: [Channel]
        private let reader: FileHandle
        private let readerLock = NSLock()

        fileprivate init(url: URL, pcm: Chunk, sampleRate: Int, channels: Int, frameCount: Int64,
                         hasLFE: Bool, stride: Int, bits: Int, codec: UInt16,
                         orderedChannels: [Channel], timeline: ADMObjectTimeline, beds: [ADMObjectTrack]) throws {
            self.pcm = pcm; self.sampleRate = sampleRate; self.channels = channels
            self.frameCount = frameCount; self.hasLFE = hasLFE; self.stride = stride
            self.bits = bits; self.codec = codec; self.orderedChannels = orderedChannels
            self.timeline = timeline; self.beds = beds
            reader = try FileHandle(forReadingFrom: url)
        }

        deinit { try? reader.close() }

        func readFrames(startFrame: Int64, count: Int) throws -> [Float] {
            guard startFrame >= 0, count > 0, startFrame <= frameCount,
                  Int64(count) <= frameCount - startFrame else { throw ADMBWFInput.invalid("PCM 读取位置超出文件范围") }
            let byteCount = count * stride
            let offset = pcm.offset + UInt64(startFrame) * UInt64(stride)
            let raw = try readerLock.withLock { try ADMBWFInput.read(reader, at: offset, count: byteCount) }
            var result = Array(repeating: Float.zero, count: count * channels)
            raw.withUnsafeBytes { rawBytes in
                let bytes = rawBytes.baseAddress!.assumingMemoryBound(to: UInt8.self)
                result.withUnsafeMutableBufferPointer { output in
                    for frame in 0..<count {
                        for (index, channel) in orderedChannels.enumerated() {
                            let offset = frame * stride + channel.source * (bits / 8)
                            let value: Float
                            if codec == 3 { value = rawBytes.loadUnaligned(fromByteOffset: offset, as: Float.self) }
                            else if bits == 16 { value = Float(Int16(littleEndian: rawBytes.loadUnaligned(fromByteOffset: offset, as: Int16.self))) / 32768 }
                            else if bits == 24 {
                                let word = UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16
                                value = Float(Int32(bitPattern: word << 8) >> 8) / 8_388_608
                            } else { value = Float(Int32(littleEndian: rawBytes.loadUnaligned(fromByteOffset: offset, as: Int32.self))) / 2_147_483_648 }
                            output[frame * channels + index] = value.isFinite ? value : 0
                        }
                    }
                }
            }
            return result
        }
    }
    let url: URL
    let chunks: [String: Chunk]

    init?(url: URL) throws {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        let size = try reader.seekToEnd()
        guard size >= 12 else { return nil }
        let header = try Self.read(reader, at: 0, count: 12)
        guard ["RIFF", "RF64", "BW64"].contains(String(decoding: header.prefix(4), as: UTF8.self)),
              String(decoding: header.suffix(4), as: UTF8.self) == "WAVE" else { return nil }
        var offset: UInt64 = 12, dataSize: UInt64?
        var found: [String: Chunk] = [:]
        while offset <= size, size - offset >= 8 {
            let chunk = try Self.read(reader, at: offset, count: 8)
            let id = String(decoding: chunk.prefix(4), as: UTF8.self)
            var length = UInt64(Self.u32(chunk, 4))
            if id == "ds64" {
                guard length >= 28, length <= size - offset - 8 else { throw Self.invalid("ds64 长度无效") }
                dataSize = Self.u64(try Self.read(reader, at: offset + 8, count: 28), 8)
            }
            if length == UInt64(UInt32.max) {
                guard id == "data", let extended = dataSize else { throw Self.invalid("缺少 64 位数据长度") }
                length = extended
            }
            guard length <= size - offset - 8 else { throw Self.invalid("\(id) 数据块不完整") }
            if ["axml", "chna", "fmt ", "data", "ds64"].contains(id), found[id] != nil {
                throw Self.invalid("重复的 \(id) 数据块")
            }
            found[id] = Chunk(offset: offset + 8, size: length)
            offset += 8 + length + (length & 1)
        }
        guard found["axml"] != nil else { return nil }
        guard found["chna"] != nil, found["fmt "] != nil, found["data"] != nil else {
            throw Self.invalid("缺少 chna、fmt 或 PCM 数据")
        }
        self.url = url; chunks = found
    }

    static func containsADM(_ url: URL) -> Bool {
        guard ["wav", "bwf", "bw64", "rf64"].contains(url.pathExtension.lowercased()) else { return false }
        // Even malformed ADM must enter the ADM path and report its own error.
        do { return try ADMBWFInput(url: url) != nil } catch { return true }
    }

    func preparePlayback() throws -> Prepared {
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        func payload(_ id: String, limit: UInt64) throws -> Data {
            guard let chunk = chunks[id], chunk.size <= limit else { throw Self.invalid("\(id) 数据块过大") }
            return try Self.read(reader, at: chunk.offset, count: Int(chunk.size))
        }
        let format = try payload("fmt ", limit: 65_536)
        guard format.count >= 16 else { throw Self.invalid("PCM 格式不完整") }
        var codec = Self.u16(format, 0)
        let count = Int(Self.u16(format, 2)), rate = Self.u32(format, 4)
        let stride = Int(Self.u16(format, 12)), bits = Int(Self.u16(format, 14))
        if codec == 0xfffe {
            guard format.count >= 40, Self.u16(format, 16) >= 22 else { throw Self.invalid("扩展 PCM 格式不完整") }
            codec = Self.u16(format, 24)
        }
        guard (1...256).contains(count), (8000...192000).contains(rate),
              (codec == 1 && [16, 24, 32].contains(bits)) || (codec == 3 && bits == 32),
              stride == count * (bits / 8), let pcm = chunks["data"], pcm.size > 0,
              pcm.size % UInt64(stride) == 0 else { throw Self.invalid("不支持或损坏的 PCM 格式") }
        let frames = pcm.size / UInt64(stride)
        guard frames <= UInt64(Int64.max) else { throw Self.invalid("PCM 时长超出支持范围") }
        let seconds = Double(frames) / Double(rate)
        let xml = try payload("axml", limit: 512 * 1024 * 1024)
        let binding = ADMBWFBindings()
        // Resolve CHNA references and positions in one XML pass. Large BWFs
        // contain many thousands of blocks; a second parser delays first audio.
        let all = try ADMObjectTimeline.read(data: xml, includingSpeakers: true, observing: binding)
        let assignments = try payload("chna", limit: 65_536)
        guard assignments.count >= 4, Int(Self.u16(assignments, 0)) == count else { throw Self.invalid("CHNA 声道数量不匹配") }
        let entries = Int(Self.u16(assignments, 2))
        guard entries > 0, assignments.count == 4 + entries * 40 else { throw Self.invalid("CHNA 轨道绑定不完整") }
        var channels: [Channel] = [], used: Set<Int> = []
        var objectOrdinal = 0
        for i in 0..<entries {
            let start = 4 + i * 40, index = Int(Self.u16(assignments, start)) - 1
            let reference = Self.ascii(assignments, start + 14, 14)
            let uid = Self.ascii(assignments, start + 2, 12)
            guard (0..<count).contains(index), used.insert(index).inserted,
                  let channelID = binding.channel(for: reference) ?? binding.channel(for: uid),
                  var track = all.tracks.first(where: { $0.id == channelID }) else {
                throw Self.invalid("无法绑定第 \(index + 1) 条 ADM 音频轨道（\(reference)）")
            }
            if binding.objects.contains(channelID) {
                objectOrdinal += 1
                let sourceName = binding.names[uid] ?? track.name
                let normalizedName: String
                let lower = sourceName.lowercased()
                if lower.contains("ac-4") || lower.contains("full object") || lower == "object" {
                    normalizedName = "Object \(objectOrdinal)"
                } else {
                    normalizedName = sourceName
                }
                track = ADMObjectTrack(id: track.id, name: normalizedName, blocks: track.blocks)
            }
            for block in track.blocks.indices where !track.blocks[block].duration.isFinite {
                let end = block + 1 < track.blocks.count ? track.blocks[block + 1].start : seconds
                let old = track.blocks[block]
                guard end > old.start else { throw Self.invalid("对象时间超出音频范围") }
                track.blocks[block] = ADMObjectBlock(start: old.start, duration: end - old.start,
                                                     interpolation: 0, x: old.x, y: old.y, z: old.z, extent: old.extent)
            }
            channels.append(Channel(source: index, track: track, object: binding.objects.contains(channelID),
                                    lfe: binding.lfe.contains(channelID)))
        }
        guard used.count == count else { throw Self.invalid("存在未绑定的 PCM 轨道") }
        channels.sort { a, b in
            let rankA = a.lfe ? 2 : a.object ? 0 : 1, rankB = b.lfe ? 2 : b.object ? 0 : 1
            return rankA == rankB ? a.source < b.source : rankA < rankB
        }
        guard channels.filter({ $0.lfe }).count <= 1 else { throw Self.invalid("暂不支持多个 LFE 轨道") }
        let objects = channels.filter { $0.object && !$0.lfe }.map(\.track)
        let beds = channels.filter { !$0.object && !$0.lfe }.map(\.track)
        guard !objects.isEmpty || !beds.isEmpty else { throw Self.invalid("没有可播放的 ADM 轨道") }
        return try Prepared(url: url, pcm: pcm, sampleRate: Int(rate), channels: count, frameCount: Int64(frames),
                            hasLFE: channels.contains(where: \.lfe), stride: stride, bits: bits, codec: codec,
                            orderedChannels: channels,
                            timeline: ADMObjectTimeline(tracks: objects, availableUntil: seconds), beds: beds)
    }

    func load(cancelled: () -> Bool, originSeconds: Double = 0,
              setPCMOrigin: ((Int64) throws -> Void)? = nil,
              commit: (ADMObjectTimeline, [ADMObjectTrack]) -> Void,
              append: (Data) throws -> Void) throws {
        guard originSeconds.isFinite, originSeconds >= 0 else { throw Self.invalid("PCM 起始位置无效") }
        if cancelled() { throw CancellationError() }
        let source = try preparePlayback()
        try setPCMOrigin?(Int64((originSeconds * Double(source.sampleRate)).rounded()))
        commit(source.timeline, source.beds)
        var cursor: Int64 = 0
        while cursor < source.frameCount {
            if cancelled() { throw CancellationError() }
            let count = Int(min(4096, source.frameCount - cursor))
            let samples = try source.readFrames(startFrame: cursor, count: count)
            var record = Data(count: 16)
            record.withUnsafeMutableBytes { output in
                for (index, value) in [source.sampleRate, source.channels - (source.hasLFE ? 1 : 0),
                                       count, source.hasLFE ? 1 : 0].enumerated() {
                    output.storeBytes(of: UInt32(value).littleEndian, toByteOffset: index * 4, as: UInt32.self)
                }
            }
            samples.withUnsafeBytes { record.append(contentsOf: $0) }
            try append(record)
            cursor += Int64(count)
        }
    }

    private static func read(_ reader: FileHandle, at offset: UInt64, count: Int) throws -> Data {
        try reader.seek(toOffset: offset)
        let data = try reader.read(upToCount: count) ?? Data()
        guard data.count == count else { throw invalid("文件读取不完整") }; return data
    }
    private static func ascii(_ data: Data, _ start: Int, _ count: Int) -> String {
        String(decoding: data[start..<(start + count)].prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
    private static func u16(_ data: Data, _ offset: Int) -> UInt16 { data.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt16.self)) } }
    private static func u32(_ data: Data, _ offset: Int) -> UInt32 { data.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) } }
    private static func u64(_ data: Data, _ offset: Int) -> UInt64 { data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self)) } }
    private static func invalid(_ message: String) -> Error {
        NSError(domain: "ADMBWF", code: 1, userInfo: [NSLocalizedDescriptionKey: "ADM BWF：" + message])
    }
}

private final class ADMBWFBindings: NSObject, XMLParserDelegate {
    var objects: Set<String> = [], lfe: Set<String> = [], names: [String: String] = [:]
    private var refs: [String: [String]] = [:]
    private var owner: String?, objectName: String?, channelID: String?, text = ""
    private var capturesText = false
    func channel(for id: String) -> String? {
        var pending = [id], visited: Set<String> = []
        while let next = pending.popLast() {
            guard visited.insert(next).inserted else { continue }
            if next.hasPrefix("AC_") { return next }
            pending.append(contentsOf: refs[next] ?? [])
        }
        return nil
    }
    func parser(_ parser: XMLParser, didStartElement element: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String]) {
        text = ""
        capturesText = element.hasSuffix("IDRef") || element == "speakerLabel"
        if ["audioTrackUID", "audioTrackFormat", "audioStreamFormat", "audioObject"].contains(element) {
            owner = attributes[element == "audioTrackUID" ? "UID" : element + "ID"]
            objectName = element == "audioObject" ? attributes["audioObjectName"] : nil
        }
        if element == "audioChannelFormat" {
            channelID = attributes["audioChannelFormatID"]
            if let channelID, attributes["typeDefinition"] == "Objects" || attributes["typeLabel"] == "0003" { objects.insert(channelID) }
            if let channelID, (attributes["audioChannelFormatName"] ?? "").uppercased().contains("LFE") { lfe.insert(channelID) }
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) { if capturesText { text += string } }
    func parser(_ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?) {
        let value = capturesText ? text.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if element.hasSuffix("IDRef"), let owner { refs[owner, default: []].append(value) }
        if element == "audioTrackUIDRef", let objectName { names[value] = objectName }
        if element == "speakerLabel", let channelID, value.uppercased().contains("LFE") { lfe.insert(channelID) }
        if ["audioTrackUID", "audioTrackFormat", "audioStreamFormat", "audioObject"].contains(element) { owner = nil; objectName = nil }
        if element == "audioChannelFormat" { channelID = nil }
        text = ""; capturesText = false
    }
}
