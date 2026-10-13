import Foundation

/// A locally defined BS.2076 ADM graph. Names are generated track identities,
/// not recovered original authoring names. No Dolby profile certification is claimed.
struct SpecADMTrack {
    let identity: OAMDIdentity
    let updates: [OAMDUpdate]
}

struct SpecADMDocument {
    let sampleRate: Int
    let sampleCount: Int64
    let title: String
    let tracks: [SpecADMTrack]

    func validate() throws {
        guard [16_000,22_050,24_000,32_000,44_100,48_000,96_000].contains(sampleRate),
              sampleCount > 0, (1...128).contains(tracks.count) else { throw SpecError.invalid("ADM sample rate, duration or track count") }
        var identities: [OAMDIdentity] = []
        for track in tracks {
            guard !identities.contains(track.identity), !track.updates.isEmpty else { throw SpecError.invalid("duplicate or empty ADM track") }
            identities.append(track.identity)
            _ = try OAMDTimeline(updates: track.updates)
            var activePriority: Double?
            for update in track.updates {
                let p = update.target
                guard update.sample < sampleCount,
                      [p.gain,p.priority,p.x,p.y,p.z,p.width,p.depth,p.height,p.divergence].allSatisfy(\.isFinite),
                      p.gain >= 0, (0...1).contains(p.priority), (0...1).contains(p.x), (0...1).contains(p.y),
                      (-1...1).contains(p.z), [p.width,p.depth,p.height].allSatisfy({ (0...1).contains($0) }),
                      (0...5).contains(p.zones) else { throw SpecError.invalid("ADM property domain or sample timestamp") }
                guard !p.screen, p.distance == 1, p.divergence == 0 else {
                    throw SpecError.unsupported("ADM writer requires room coordinates, finite unit distance and zero divergence")
                }
                if p.active {
                    if let activePriority, activePriority != p.priority { throw SpecError.unsupported("time-varying ADM pack importance") }
                    activePriority = p.priority
                }
            }
            if case .intermediate = track.identity { throw SpecError.unsupported("ADM ISF track mapping") }
            if case .bed(_, let label) = track.identity, Self.bedPositions[label] == nil { throw SpecError.unsupported("ADM speaker \(label)") }
        }
    }

    fileprivate func ids(_ index: Int) -> (uid: String, channel: String, pack: String, stream: String, track: String) {
        let type = tracks[index].identity.isDynamic ? "0003" : "0001"
        let suffix = String(format: "%04X", 0x1001 + index)
        return (String(format: "ATU_%08X", index + 1), "AC_\(type)\(suffix)", "AP_\(type)\(suffix)", "AS_\(type)\(suffix)", "AT_\(type)\(suffix)_01")
    }

    static func time(_ samples: Int64, rate: Int) -> String {
        let whole = samples / Int64(rate)
        let nanos = ((samples % Int64(rate)) * 1_000_000_000 + Int64(rate / 2)) / Int64(rate)
        let carry = nanos / 1_000_000_000, seconds = whole + carry
        return String(format: "%02lld:%02lld:%02lld.%09lld", seconds / 3600, (seconds / 60) % 60, seconds % 60, nanos % 1_000_000_000)
    }
    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
    private static func number(_ value: Double) -> String { String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), value) }

    func xml() throws -> Data {
        try validate()
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ebuCoreMain xmlns=\"urn:ebu:metadata-schema:ebuCore_2017\"><coreMetadata><format><audioFormatExtended version=\"ITU-R_BS.2076-2\">\n"
        xml += "<audioProgramme audioProgrammeID=\"APR_1001\" audioProgrammeName=\"\(Self.escape(title))\" start=\"00:00:00.000000000\" end=\"\(Self.time(sampleCount, rate: sampleRate))\"><audioContentIDRef>ACO_1001</audioContentIDRef></audioProgramme>\n"
        xml += "<audioContent audioContentID=\"ACO_1001\" audioContentName=\"Reconstructed audio\">"
        for index in tracks.indices { xml += String(format: "<audioObjectIDRef>AO_%04X</audioObjectIDRef>", 0x1001 + index) }
        xml += "</audioContent>\n"
        for (index, track) in tracks.enumerated() {
            let ids = ids(index), name = Self.escape(track.identity.name), dynamic = track.identity.isDynamic
            let label = dynamic ? "0003" : "0001", definition = dynamic ? "Objects" : "DirectSpeakers"
            let importance = Int(((track.updates.first { $0.target.active }?.target.priority ?? 0) * 10).rounded())
            xml += String(format: "<audioObject audioObjectID=\"AO_%04X\" audioObjectName=\"%@\"><audioPackFormatIDRef>%@</audioPackFormatIDRef><audioTrackUIDRef>%@</audioTrackUIDRef></audioObject>\n", 0x1001 + index, name, ids.pack, ids.uid)
            xml += "<audioPackFormat audioPackFormatID=\"\(ids.pack)\" audioPackFormatName=\"\(name)\" typeLabel=\"\(label)\" typeDefinition=\"\(definition)\" importance=\"\(importance)\"><audioChannelFormatIDRef>\(ids.channel)</audioChannelFormatIDRef></audioPackFormat>\n"
            xml += "<audioChannelFormat audioChannelFormatID=\"\(ids.channel)\" audioChannelFormatName=\"\(name)\" typeLabel=\"\(label)\" typeDefinition=\"\(definition)\">\n"
            if dynamic {
                var updates = track.updates
                if updates[0].sample > 0 { updates.insert(OAMDUpdate(sample: 0, rampSamples: 0, target: OAMDProperties()), at: 0) }
                for (block, update) in updates.enumerated() {
                    let p = update.target, end = block + 1 < updates.count ? updates[block + 1].sample : sampleCount
                    xml += "<audioBlockFormat audioBlockFormatID=\"AB_\(ids.channel.dropFirst(3))_\(String(format: "%08X", block + 1))\" rtime=\"\(Self.time(update.sample, rate: sampleRate))\" duration=\"\(Self.time(end - update.sample, rate: sampleRate))\">"
                    xml += "<cartesian>1</cartesian><position coordinate=\"X\">\(Self.number(2 * (p.x - 0.5)))</position><position coordinate=\"Y\">\(Self.number(2 * (0.5 - p.y)))</position><position coordinate=\"Z\">\(Self.number(p.z))</position>"
                    xml += "<width>\(Self.number(p.width))</width><depth>\(Self.number(p.depth))</depth><height>\(Self.number(p.height))</height><channelLock maxDistance=\"0.4\">\(p.snap ? 1 : 0)</channelLock>"
                    xml += "<jumpPosition interpolationLength=\"\(Self.time(Int64(update.rampSamples), rate: sampleRate))\">1</jumpPosition>"
                    // Gain is already applied sample by sample to the essence (Annex B.2.4).
                    // Do not also write p.gain as an ADM gain and apply it twice.
                    xml += Self.zoneXML(p)
                    xml += "</audioBlockFormat>\n"
                }
            } else if case .bed(_, let label) = track.identity, let position = Self.bedPositions[label] {
                xml += "<audioBlockFormat audioBlockFormatID=\"AB_\(ids.channel.dropFirst(3))_00000001\" rtime=\"00:00:00.000000000\" duration=\"\(Self.time(sampleCount, rate: sampleRate))\"><cartesian>1</cartesian><speakerLabel>\(label)</speakerLabel>"
                for (axis, value) in zip(["X","Y","Z"], position) { xml += "<position coordinate=\"\(axis)\">\(Self.number(value))</position>" }
                xml += "</audioBlockFormat>\n"
                if label == "RC_LFE" || label == "RC_LFE2" { xml += "<frequency typeDefinition=\"lowPass\">120</frequency>" }
            }
            xml += "</audioChannelFormat>\n"
            xml += "<audioStreamFormat audioStreamFormatID=\"\(ids.stream)\" audioStreamFormatName=\"\(name)\" formatLabel=\"0001\" formatDefinition=\"PCM\"><audioChannelFormatIDRef>\(ids.channel)</audioChannelFormatIDRef><audioTrackFormatIDRef>\(ids.track)</audioTrackFormatIDRef></audioStreamFormat>\n"
            xml += "<audioTrackFormat audioTrackFormatID=\"\(ids.track)\" audioTrackFormatName=\"\(name)\" formatLabel=\"0001\" formatDefinition=\"PCM\"><audioStreamFormatIDRef>\(ids.stream)</audioStreamFormatIDRef></audioTrackFormat>\n"
            xml += "<audioTrackUID UID=\"\(ids.uid)\" sampleRate=\"\(sampleRate)\" bitDepth=\"24\"><audioTrackFormatIDRef>\(ids.track)</audioTrackFormatIDRef><audioPackFormatIDRef>\(ids.pack)</audioPackFormatIDRef></audioTrackUID>\n"
        }
        xml += "</audioFormatExtended></format></coreMetadata></ebuCoreMain>\n"
        return Data(xml.utf8)
    }

    private static let bedPositions: [String: [Double]] = [
        "RC_L": [-1,1,0], "RC_R": [1,1,0], "RC_C": [0,1,0], "RC_LFE": [-1,1,-1],
        "RC_LS": [-1,0,0], "RC_RS": [1,0,0], "RC_LB": [-1,-1,0], "RC_RB": [1,-1,0],
        "RC_TFL": [-1,1,1], "RC_TFR": [1,1,1], "RC_TSL": [-1,0,1], "RC_TSR": [1,0,1],
        "RC_TBL": [-1,-1,1], "RC_TBR": [1,-1,1], "RC_LW": [-1,0.677419,0], "RC_RW": [1,0.677419,0], "RC_LFE2": [1,1,-1]
    ]
    private static let zones: [(String, [Double])] = [
        ("ZM1", [-1,1,-1,-0.41934,-0.499,0.499]),
        ("ZM2_Left", [-1,-0.75806,-0.41934,0.83871,-0.499,0.499]), ("ZM2_Right", [0.75806,1,-0.41934,0.83871,-0.499,0.499]),
        ("ZM3_ScreenLeft", [-1,-0.16129,0.5,1,-0.499,0.499]), ("ZM3_SideLeft", [-1,-0.51611,-0.707,0.49999,-0.499,0.499]),
        ("ZM3_ScreenRight", [0.16129,1,0.5,1,-0.499,0.499]), ("ZM3_SideRight", [0.5611,1,-0.707,0.49999,-0.499,0.499]),
        ("ZM4", [-1,1,-1,0.83871,-0.499,0.499]), ("ZM5", [-1,1,0.5,1,-0.499,0.499]),
        ("ZU", [-1,1,-1,1,0.4995,1]), ("ZB", [-1,1,-1,1,-1,-0.4995])
    ]
    private static func zoneXML(_ p: OAMDProperties) -> String {
        var indices = [[],[0],[1,2],[3,4,5,6],[7],[8]][p.zones]
        if !p.elevation { indices += [9,10] }
        guard !indices.isEmpty else { return "" }
        var xml = "<zoneExclusion>"
        for index in indices {
            let zone = zones[index]; xml += "<zone"
            for (key, value) in zip(["minX","maxX","minY","maxY","minZ","maxZ"], zone.1) { xml += " \(key)=\"\(number(value))\"" }
            xml += ">\(zone.0)</zone>"
        }
        return xml + "</zoneExclusion>"
    }
}

/// Streaming 24-bit BWF writer. Audio and metadata use one sample timeline.
/// An incomplete/failed write leaves no destination file; existing files are never replaced.
final class SpecADMBWFWriter {
    private let document: SpecADMDocument
    private let timelines: [OAMDTimeline]
    private let destination: URL
    private let temporary: URL
    private let file: FileHandle
    private let dataSizeOffset: UInt64
    private let dataStart: UInt64
    private var finished = false
    private let onPCM24: ((Data) throws -> Void)?
    private(set) var writtenSamples: Int64 = 0

    init(destination: URL, document: SpecADMDocument, onPCM24: ((Data) throws -> Void)? = nil) throws {
        try document.validate()
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw SpecError.invalid("output already exists") }
        self.document = document; self.destination = destination
        self.onPCM24 = onPCM24
        timelines = try document.tracks.map { try OAMDTimeline(updates: $0.updates) }
        temporary = destination.deletingLastPathComponent().appendingPathComponent(".specjoc-\(UUID().uuidString).partial")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw SpecError.invalid("cannot create temporary BWF") }
        file = try FileHandle(forWritingTo: temporary)
        do {
            var header = Data("RIFF".utf8); header.le32(0); header.append(Data("WAVE".utf8))
            header.chunk("JUNK", Data(repeating: 0, count: 28)) // reserved RF64 ds64
            var format = Data(); format.le16(0xfffe); format.le16(document.tracks.count)
            format.le32(UInt64(document.sampleRate)); format.le32(UInt64(document.sampleRate * document.tracks.count * 3))
            format.le16(document.tracks.count * 3); format.le16(24); format.le16(22); format.le16(24); format.le32(0)
            format.append(contentsOf: [1,0,0,0,0,0,0x10,0,0x80,0,0,0xaa,0,0x38,0x9b,0x71])
            header.chunk("fmt ", format)
            var bext = Data(repeating: 0, count: 602)
            let description = Array("Independent public-spec reconstruction: \(document.title)".utf8.prefix(255))
            bext.replaceSubrange(0..<description.count, with: description)
            let originator = Array("SpecJOC Swift".utf8); bext.replaceSubrange(256..<256 + originator.count, with: originator)
            bext[346] = 1 // BWF version 1, time reference = zero
            header.chunk("bext", bext)
            header.append(Data("data".utf8)); dataSizeOffset = UInt64(header.count); header.le32(0)
            dataStart = UInt64(header.count)
            try file.write(contentsOf: header)
        } catch { try? file.close(); try? FileManager.default.removeItem(at: temporary); throw error }
    }

    deinit { if !finished { try? file.close(); try? FileManager.default.removeItem(at: temporary) } }

    /// Planar normalized PCM in exactly the OAMD track order. OAMD gain is
    /// applied once here with the same ramp evaluator as the monitor timeline.
    func append(_ channels: [[Double]]) throws {
        guard !finished, channels.count == document.tracks.count, let count = channels.first?.count,
              count > 0, channels.allSatisfy({ $0.count == count }),
              Int64(count) <= document.sampleCount - writtenSamples else { throw SpecError.invalid("BWF PCM block shape or duration") }
        var bytes = Data(); bytes.reserveCapacity(count * channels.count * 3)
        for sample in 0..<count {
            for channel in channels.indices {
                let value = channels[channel][sample] * timelines[channel].properties(at: writtenSamples + Int64(sample)).gain
                guard channels[channel][sample].isFinite, value.isFinite, value >= -1, value <= 1 else { throw SpecError.invalid("nonfinite or overflowing BWF PCM; refusing silent clipping") }
                let integer = Int32(max(-8_388_608, min(8_388_607, (value * 8_388_608).rounded())))
                let raw = UInt32(bitPattern: integer)
                bytes.append(UInt8(truncatingIfNeeded: raw)); bytes.append(UInt8(truncatingIfNeeded: raw >> 8)); bytes.append(UInt8(truncatingIfNeeded: raw >> 16))
            }
        }
        try file.write(contentsOf: bytes)
        try onPCM24?(bytes)
        writtenSamples += Int64(count)
    }

    func finish(forceRF64: Bool = false) throws {
        guard !finished, writtenSamples == document.sampleCount else { throw SpecError.invalid("BWF PCM is incomplete") }
        let dataBytes = UInt64(writtenSamples) * UInt64(document.tracks.count * 3)
        if dataBytes & 1 != 0 { try file.write(contentsOf: Data([0])) }
        var metadata = Data()
        metadata.chunk("axml", try document.xml())
        var chna = Data(); chna.le16(document.tracks.count); chna.le16(document.tracks.count)
        for index in document.tracks.indices {
            let ids = document.ids(index)
            chna.le16(index + 1); chna.append(Data(ids.uid.utf8)); chna.append(Data(ids.track.utf8)); chna.append(Data(ids.pack.utf8)); chna.append(0)
        }
        metadata.chunk("chna", chna)
        try file.write(contentsOf: metadata)
        let fileSize = try file.offset(), rf64 = forceRF64 || fileSize - 8 > UInt64(UInt32.max) || dataBytes > UInt64(UInt32.max)
        guard fileSize == dataStart + dataBytes + (dataBytes & 1) + UInt64(metadata.count) else { throw SpecError.invalid("BWF final offset") }
        try file.seek(toOffset: 0)
        var prefix = Data((rf64 ? "RF64" : "RIFF").utf8); prefix.le32(rf64 ? UInt64(UInt32.max) : fileSize - 8)
        try file.write(contentsOf: prefix)
        if rf64 {
            try file.seek(toOffset: 12)
            var ds64 = Data(); ds64.le64(fileSize - 8); ds64.le64(dataBytes); ds64.le64(UInt64(writtenSamples)); ds64.le32(0)
            var chunk = Data(); chunk.chunk("ds64", ds64); try file.write(contentsOf: chunk)
        }
        try file.seek(toOffset: dataSizeOffset)
        var size = Data(); size.le32(rf64 ? UInt64(UInt32.max) : dataBytes); try file.write(contentsOf: size)
        try file.synchronize(); try file.close()
        try FileManager.default.moveItem(at: temporary, to: destination)
        finished = true
    }
}

private extension Data {
    mutating func le16(_ value: Int) { append(UInt8(truncatingIfNeeded: value)); append(UInt8(truncatingIfNeeded: value >> 8)) }
    mutating func le32(_ value: UInt64) { for shift in stride(from: 0, to: 32, by: 8) { append(UInt8(truncatingIfNeeded: value >> shift)) } }
    mutating func le64(_ value: UInt64) { for shift in stride(from: 0, to: 64, by: 8) { append(UInt8(truncatingIfNeeded: value >> shift)) } }
    mutating func chunk(_ name: String, _ body: Data) {
        precondition(name.utf8.count == 4 && body.count <= Int(UInt32.max))
        append(Data(name.utf8)); le32(UInt64(body.count)); append(body)
        if body.count & 1 != 0 { append(0) }
    }
}
