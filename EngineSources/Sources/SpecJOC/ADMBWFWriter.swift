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
        guard tracks.filter({ $0.identity.isDynamic }).count <= 118 else {
            throw SpecError.invalid("Dolby ADM object count exceeds its supported ID range")
        }
        let bedInstances = Set(tracks.compactMap { track -> Int? in
            if case .bed(let instance, _) = track.identity { return instance }; return nil
        })
        guard bedInstances.count <= 1 else { throw SpecError.unsupported("Dolby ADM export supports one DirectSpeakers bed") }
        var identities: [OAMDIdentity] = []
        for track in tracks {
            guard !identities.contains(track.identity), !track.updates.isEmpty else { throw SpecError.invalid("duplicate or empty ADM track") }
            identities.append(track.identity)
            _ = try OAMDTimeline(updates: track.updates)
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
            }
            if case .intermediate = track.identity { throw SpecError.unsupported("ADM ISF track mapping") }
            if case .bed(_, let label) = track.identity, speaker(identities.count - 1) == nil {
                throw SpecError.unsupported("Dolby ADM speaker mapping for \(label)")
            }
        }
    }

    /// Each transmitted bed instance is one multichannel pack and audioObject.
    private func group(_ index: Int) -> [Int] {
        guard case .bed(let instance, _) = tracks[index].identity else { return [index] }
        return tracks.indices.filter {
            if case .bed(let other, _) = tracks[$0].identity { return other == instance }
            return false
        }
    }

    fileprivate func ids(_ index: Int) -> (uid: String, channel: String, pack: String, stream: String, track: String) {
        let type = tracks[index].identity.isDynamic ? "0003" : "0001"
        let suffix = String(format: "%04X", 0x1001 + index)
        let packSuffix: Int
        if case .bed = tracks[index].identity {
            packSuffix = 0x1001
        } else {
            let objectOrdinal = tracks[..<index].filter { $0.identity.isDynamic }.count
            let bedPackCount = tracks.contains { if case .bed = $0.identity { true } else { false } } ? 1 : 0
            packSuffix = 0x1001 + bedPackCount + objectOrdinal
        }
        return (String(format: "ATU_%08X", index + 1), "AC_\(type)\(suffix)", "AP_\(type)\(String(format: "%04X", packSuffix))", "AS_\(type)\(suffix)", "AT_\(type)\(suffix)_01")
    }

    /// Dolby reserves AO_1001... for DirectSpeakers beds. Object IDs start at
    /// AO_100B independently of PCM track position.
    fileprivate func audioObjectID(_ index: Int) -> String {
        if case .bed = tracks[index].identity { return "AO_1001" }
        let ordinal = tracks[..<index].reduce(into: 0) { count, track in
            if track.identity.isDynamic { count += 1 }
        }
        return String(format: "AO_%04X", 0x100B + ordinal)
    }

    private struct Speaker {
        let label: String
        let name: String
        let position: [Double]
    }

    private func speaker(_ index: Int) -> Speaker? {
        guard case .bed(let instance, let label) = tracks[index].identity else { return nil }
        let bedLabels = Set(tracks.compactMap { track -> String? in
            guard case .bed(let otherInstance, let otherLabel) = track.identity, otherInstance == instance else { return nil }
            return otherLabel
        })
        switch label {
        case "RC_L": return Speaker(label: "RC_L", name: "RoomCentricLeft", position: [-1, 1, 0])
        case "RC_R": return Speaker(label: "RC_R", name: "RoomCentricRight", position: [1, 1, 0])
        case "RC_C": return Speaker(label: "RC_C", name: "RoomCentricCenter", position: [0, 1, 0])
        case "RC_LFE": return Speaker(label: "RC_LFE", name: "RoomCentricLFE", position: [-1, 1, -1])
        case "RC_LS":
            if bedLabels.contains("RC_LB") {
                return Speaker(label: "RC_Lss", name: "RoomCentricLeftSideSurround", position: [-1, 0, 0])
            }
            return Speaker(label: "RC_Ls", name: "RoomCentricLeftSurround", position: [-1, -1, 0])
        case "RC_RS":
            if bedLabels.contains("RC_RB") {
                return Speaker(label: "RC_Rss", name: "RoomCentricRightSideSurround", position: [1, 0, 0])
            }
            return Speaker(label: "RC_Rs", name: "RoomCentricRightSurround", position: [1, -1, 0])
        case "RC_LB": return Speaker(label: "RC_Lrs", name: "RoomCentricLeftRearSurround", position: [-1, -1, 0])
        case "RC_RB": return Speaker(label: "RC_Rrs", name: "RoomCentricRightRearSurround", position: [1, -1, 0])
        case "RC_TSL": return Speaker(label: "RC_Lts", name: "RoomCentricLeftTopSurround", position: [-1, 0, 1])
        case "RC_TSR": return Speaker(label: "RC_Rts", name: "RoomCentricRightTopSurround", position: [1, 0, 1])
        default: return nil
        }
    }

    static func time(_ samples: Int64, rate: Int) -> String {
        let whole = samples / Int64(rate)
        let fraction = ((samples % Int64(rate)) * 100_000 + Int64(rate / 2)) / Int64(rate)
        let carry = fraction / 100_000, seconds = whole + carry
        return String(format: "%02lld:%02lld:%02lld.%05lld", seconds / 3600, (seconds / 60) % 60, seconds % 60, fraction % 100_000)
    }
    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
    private static func number(_ value: Double) -> String { String(format: "%.9f", locale: Locale(identifier: "en_US_POSIX"), value) }

    func xml(includeInitialState: Bool = true, standardBWF: Bool = false) throws -> Data {
        try validate()
        let version = standardBWF ? " version=\"ITU-R_BS.2076-3\"" : ""
        var xml = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<ebuCoreMain xmlns=\"urn:ebu:metadata-schema:ebuCore_2016\" xmlns:xsi=\"http://www.w3.org/2001/XMLSchema-instance\" xsi:schemaLocation=\"urn:ebu:metadata-schema:ebuCore_2016 ebucore.xsd\" xml:lang=\"en\"><coreMetadata><format><audioFormatExtended\(version)>\n"
        xml += "<audioProgramme audioProgrammeID=\"APR_1001\" audioProgrammeName=\"\(Self.escape(title))\" start=\"00:00:00.00000\" end=\"\(Self.time(sampleCount, rate: sampleRate))\"><audioContentIDRef>ACO_1001</audioContentIDRef></audioProgramme>\n"
        xml += "<audioContent audioContentID=\"ACO_1001\" audioContentName=\"Reconstructed audio\">"
        for index in tracks.indices where group(index)[0] == index { xml += "<audioObjectIDRef>\(audioObjectID(index))</audioObjectIDRef>" }
        xml += "<dialogue mixedContentKind=\"0\">2</dialogue></audioContent>\n"
        for (index, track) in tracks.enumerated() {
            let ids = ids(index), name = Self.escape(speaker(index)?.name ?? track.identity.name), dynamic = track.identity.isDynamic
            let label = dynamic ? "0003" : "0001", definition = dynamic ? "Objects" : "DirectSpeakers"
            let members = group(index)
            if members[0] == index {
                let groupName = dynamic ? name : "Bed \(members.count) channels"
                let escapedGroupName = Self.escape(groupName)
                xml += "<audioObject audioObjectID=\"\(audioObjectID(index))\" audioObjectName=\"\(escapedGroupName)\" start=\"00:00:00.00000\" duration=\"\(Self.time(sampleCount, rate: sampleRate))\"><audioPackFormatIDRef>\(ids.pack)</audioPackFormatIDRef>"
                for member in members { xml += "<audioTrackUIDRef>\(self.ids(member).uid)</audioTrackUIDRef>" }
                xml += "</audioObject>\n"
                xml += "<audioPackFormat audioPackFormatID=\"\(ids.pack)\" audioPackFormatName=\"\(escapedGroupName)\" typeLabel=\"\(label)\" typeDefinition=\"\(definition)\">"
                for member in members { xml += "<audioChannelFormatIDRef>\(self.ids(member).channel)</audioChannelFormatIDRef>" }
                xml += "</audioPackFormat>\n"
            }
            xml += "<audioChannelFormat audioChannelFormatID=\"\(ids.channel)\" audioChannelFormatName=\"\(name)\" typeLabel=\"\(label)\" typeDefinition=\"\(definition)\">\n"
            if dynamic {
                var updates = track.updates
                if includeInitialState && updates[0].sample > 0 { updates.insert(OAMDUpdate(sample: 0, rampSamples: 0, target: OAMDProperties()), at: 0) }
                let timeline = standardBWF ? try OAMDTimeline(updates: updates) : nil
                for (block, update) in updates.enumerated() {
                    let end = block + 1 < updates.count ? updates[block + 1].sample : sampleCount
                    let ramp = min(Int64(update.rampSamples), end - update.sample)
                    let p: OAMDProperties
                    if let timeline, ramp < update.rampSamples {
                        let segment = timeline.segments[block]
                        p = update.target.interpolated(from: segment.from, fraction: Double(ramp) / Double(update.rampSamples))
                    } else {
                        p = update.target
                    }
                    if standardBWF, p.zones != 0 {
                        throw SpecError.unsupported("ADM zone mapping for OAMD zone \(p.zones)")
                    }
                    xml += "<audioBlockFormat audioBlockFormatID=\"AB_\(ids.channel.dropFirst(3))_\(String(format: "%08X", block + 1))\" rtime=\"\(Self.time(update.sample, rate: sampleRate))\" duration=\"\(Self.time(end - update.sample, rate: sampleRate))\">"
                    xml += "<cartesian>1</cartesian><position coordinate=\"X\">\(Self.number(2 * (p.x - 0.5)))</position><position coordinate=\"Y\">\(Self.number(2 * (0.5 - p.y)))</position><position coordinate=\"Z\">\(Self.number(p.z))</position>"
                    if standardBWF {
                        let interpolation = Self.number(Double(ramp) / Double(sampleRate))
                        xml += "<width>\(Self.number(p.width))</width><height>\(Self.number(p.height))</height><depth>\(Self.number(p.depth))</depth>"
                        xml += "<channelLock>\(p.snap ? 1 : 0)</channelLock><jumpPosition interpolationLength=\"\(interpolation)\">1</jumpPosition>"
                        xml += "<importance>\(Int((p.priority * 10).rounded()))</importance>"
                    } else {
                        xml += "<jumpPosition interpolationLength=\"\(block == 0 ? 0 : 250)\">1</jumpPosition>"
                    }
                    // Gain is already applied sample by sample to the essence (Annex B.2.4).
                    // Do not also write p.gain as an ADM gain and apply it twice.
                    xml += "</audioBlockFormat>\n"
                }
            } else if let speaker = speaker(index) {
                xml += "<audioBlockFormat audioBlockFormatID=\"AB_\(ids.channel.dropFirst(3))_00000001\"><speakerLabel>\(speaker.label)</speakerLabel><cartesian>1</cartesian>"
                for (axis, value) in zip(["X","Y","Z"], speaker.position) { xml += "<position coordinate=\"\(axis)\">\(Self.number(value))</position>" }
                xml += "</audioBlockFormat>\n"
            }
            xml += "</audioChannelFormat>\n"
            let pcmName = "PCM_\(name)"
            xml += "<audioStreamFormat audioStreamFormatID=\"\(ids.stream)\" audioStreamFormatName=\"\(pcmName)\" formatLabel=\"0001\" formatDefinition=\"PCM\"><audioChannelFormatIDRef>\(ids.channel)</audioChannelFormatIDRef><audioPackFormatIDRef>\(ids.pack)</audioPackFormatIDRef><audioTrackFormatIDRef>\(ids.track)</audioTrackFormatIDRef></audioStreamFormat>\n"
            xml += "<audioTrackFormat audioTrackFormatID=\"\(ids.track)\" audioTrackFormatName=\"\(pcmName)\" formatLabel=\"0001\" formatDefinition=\"PCM\"><audioStreamFormatIDRef>\(ids.stream)</audioStreamFormatIDRef></audioTrackFormat>\n"
            xml += "<audioTrackUID UID=\"\(ids.uid)\" sampleRate=\"\(sampleRate)\" bitDepth=\"24\"><audioTrackFormatIDRef>\(ids.track)</audioTrackFormatIDRef><audioPackFormatIDRef>\(ids.pack)</audioPackFormatIDRef></audioTrackUID>\n"
        }
        xml += "</audioFormatExtended></format></coreMetadata></ebuCoreMain>\n"
        return Data(xml.utf8)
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
    private let standardBWF: Bool
    private let onPCM24: ((Data) throws -> Void)?
    private(set) var writtenSamples: Int64 = 0

    init(destination: URL, document: SpecADMDocument, standardBWF: Bool = false, onPCM24: ((Data) throws -> Void)? = nil) throws {
        try document.validate()
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw SpecError.invalid("output already exists") }
        self.document = document; self.destination = destination
        self.standardBWF = standardBWF
        self.onPCM24 = onPCM24
        timelines = try document.tracks.map { try OAMDTimeline(updates: $0.updates) }
        temporary = destination.deletingLastPathComponent().appendingPathComponent(".specjoc-\(UUID().uuidString).partial")
        guard FileManager.default.createFile(atPath: temporary.path, contents: nil) else { throw SpecError.invalid("cannot create temporary BWF") }
        file = try FileHandle(forWritingTo: temporary)
        do {
            var header = Data("RIFF".utf8); header.le32(0); header.append(Data("WAVE".utf8))
            header.chunk("JUNK", Data(repeating: 0, count: 28)) // reserved RF64 ds64
            // Use the 16-byte integer PCM header accepted by OpenJOC's ADM
            // interchange validator. This header alone does not establish
            // BS.2076 conformance or Dolby Atmos Master ADM profile compliance.
            var format = Data()
            format.le16(1)
            format.le16(document.tracks.count)
            format.le32(UInt64(document.sampleRate)); format.le32(UInt64(document.sampleRate * document.tracks.count * 3))
            format.le16(document.tracks.count * 3); format.le16(24)
            header.chunk("fmt ", format)
            var bext = Data(repeating: 0, count: 602)
            let text = standardBWF ? "ADM BWF: \(document.title)" : "Independent public-spec reconstruction: \(document.title)"
            let description = Array(text.utf8.prefix(255))
            bext.replaceSubrange(0..<description.count, with: description)
            let originator = Array((standardBWF ? "admbwfoutput" : "SpecJOC Swift").utf8); bext.replaceSubrange(256..<256 + originator.count, with: originator)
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
        let bytes = try SpecPCM24.encode(channels, timelines: timelines, sample: writtenSamples)
        try file.write(contentsOf: bytes)
        try onPCM24?(bytes)
        writtenSamples += Int64(count)
    }

    func finish(forceRF64: Bool = false) throws {
        guard !finished, writtenSamples == document.sampleCount else { throw SpecError.invalid("BWF PCM is incomplete") }
        let dataBytes = UInt64(writtenSamples) * UInt64(document.tracks.count * 3)
        if dataBytes & 1 != 0 { try file.write(contentsOf: Data([0])) }
        var metadata = Data()
        metadata.chunk("axml", try document.xml(standardBWF: standardBWF))
        var chna = Data(); chna.le16(document.tracks.count); chna.le16(document.tracks.count)
        for index in document.tracks.indices {
            let ids = document.ids(index)
            chna.le16(index + 1); chna.append(Data(ids.uid.utf8)); chna.append(Data(ids.track.utf8)); chna.append(Data(ids.pack.utf8)); chna.append(0)
        }
        metadata.chunk("chna", chna)
        // Public EBU Tech 3285 DBMD envelope. Private Dolby authoring and
        // provenance segments are intentionally not synthesized.
        if !standardBWF { metadata.chunk("dbmd", Data([0, 0, 0, 1, 0, 0])) }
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
