import Foundation

#if !BINAURAL_SMOKE
@main
#endif
struct ADMBWFInputSmoke {
    static func word<T: FixedWidthInteger>(_ value: T) -> Data {
        var value = value.littleEndian
        return withUnsafeBytes(of: &value) { Data($0) }
    }
    static func chunk(_ id: String, _ payload: Data, extended: Bool = false) -> Data {
        Data(id.utf8) + word(extended ? UInt32.max : UInt32(payload.count)) + payload + (payload.count % 2 == 0 ? Data() : Data([0]))
    }
    static func padded(_ text: String, _ count: Int) -> Data {
        Data(text.utf8) + Data(repeating: 0, count: count - text.utf8.count)
    }
    static func fixture(bits: Int, floating: Bool, container: String, invalidBinding: Bool = false) -> Data {
        let xml = """
        <audioFormatExtended>
          <audioObject audioObjectID="AO_1" audioObjectName="Original Moving Object"><audioTrackUIDRef>ATU_00000002</audioTrackUIDRef></audioObject>
          <audioChannelFormat audioChannelFormatID="AC_00031001" typeDefinition="Objects" audioChannelFormatName="Moving">
            <audioBlockFormat><position coordinate="X">-1</position><position coordinate="Y">1</position><width>1</width><depth>0.5</depth><height>0.25</height></audioBlockFormat>
            <audioBlockFormat rtime="00:00:00.0000416666666667"><position coordinate="X">1</position><position coordinate="Y">-1</position></audioBlockFormat>
          </audioChannelFormat>
          <audioChannelFormat audioChannelFormatID="AC_00011001" typeDefinition="DirectSpeakers" audioChannelFormatName="LFE">
            <audioBlockFormat><position coordinate="X">0</position><position coordinate="Y">0</position></audioBlockFormat>
          </audioChannelFormat>
        </audioFormatExtended>
        """
        var assignments = word(UInt16(2)) + word(UInt16(2))
        for (index, id, channel) in [(1, "ATU_00000001", "AC_00011001"), (2, "ATU_00000002", invalidBinding ? "AC_00039999" : "AC_00031001")] {
            assignments += word(UInt16(index)) + padded(id, 12) + padded(channel, 14) + padded("AP_00031001", 11) + Data([0])
        }
        // Source order is LFE then object, with independently known values.
        var pcm = Data()
        for sample in [Float(0.25), -1, 0.25, -0.5, 0.25, 0, 0.25, 0.5] {
            if floating {
                var value = sample
                pcm += withUnsafeBytes(of: &value) { Data($0) }
            } else if bits == 16 { pcm += word(Int16(sample * 32768)) }
            else if bits == 24 {
                let value = UInt32(bitPattern: Int32(sample * 8_388_608))
                pcm += Data([UInt8(truncatingIfNeeded: value), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value >> 16)])
            } else { pcm += word(Int32(Double(sample) * 2_147_483_648)) }
        }
        let block = UInt16(2 * bits / 8)
        var format = word(UInt16(floating ? 3 : 1)) + word(UInt16(2)) + word(UInt32(48_000))
        format += word(UInt32(48_000 * Int(block))) + word(block) + word(UInt16(bits))
        var body = chunk("JUNK", Data([7])) + chunk("JUNK", Data([8, 9])) + chunk("fmt ", format)
        body += chunk("data", pcm, extended: container != "RIFF") + chunk("axml", Data(xml.utf8)) + chunk("chna", assignments)
        if container != "RIFF" {
            let ds64 = word(UInt64(body.count + 40)) + word(UInt64(pcm.count)) + word(UInt64(4)) + word(UInt32(0))
            body = chunk("ds64", ds64) + body
        }
        return Data(container.utf8) + word(container == "RIFF" ? UInt32(body.count + 4) : UInt32.max) + Data("WAVE".utf8) + body
    }
    static func main() throws {
        let bedNames = ["RoomCentricLeft", "RoomCentricRight", "RoomCentricCenter", "LFE",
                        "RoomCentricLeftSideSurround", "RoomCentricRightSideSurround",
                        "RoomCentricLeftRearSurround", "RoomCentricRightRearSurround",
                        "RoomCentricLeftTopSurround", "RoomCentricRightTopSurround"]
        let abbreviations = ["L", "R", "C", "LFE", "Ls", "Rs", "Lrs", "Rrs", "Ltm", "Rtm"]
        precondition(bedNames.map(ADMObjectPosition.speakerAbbreviation) == abbreviations)
        precondition(bedNames.map { ADMObjectPosition.speakerAbbreviation("RC_" + $0) } == abbreviations)
        let shuffled = bedNames.enumerated().reversed().map { index, name in
            ADMObjectPosition(id: name, name: ADMObjectPosition.speakerAbbreviation(name),
                              x: 0, y: 0, z: 0, ordinal: index + 1)
        }
        let ordered = ADMObjectPosition.orderedBedChannels(shuffled)
        precondition(ordered.map(\.name) == abbreviations && ordered.map(\.ordinal) == Array(1...10),
                     "7.1.2 labels and ordering must retain exact source-channel bindings")
        print("PASS RoomCentric 7.1.2 bed aliases, order and source-channel bindings")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ADMBWFInputSmoke-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for (bits, floating, container) in [(16, false, "RIFF"), (24, false, "RF64"), (32, false, "BW64"), (32, true, "RIFF")] {
            let url = directory.appendingPathComponent("fixture.wav")
            try fixture(bits: bits, floating: floating, container: container).write(to: url)
            let input = try ADMBWFInput(url: url)!
            let prepared = try input.preparePlayback()
            precondition(prepared.sampleRate == 48_000 && prepared.channels == 2 && prepared.frameCount == 4 && prepared.hasLFE)
            let randomFrame = try prepared.readFrames(startFrame: 2, count: 1)
            precondition(randomFrame == [0, 0.25],
                         "ADM PCM random access must preserve CHNA channel order")
            var record = Data(), timeline: ADMObjectTimeline?
            try input.load(cancelled: { false }, commit: { value, beds in
                timeline = value; precondition(beds.isEmpty)
            }, append: { record.append($0) })
            precondition(timeline?.tracks.first?.name == "Original Moving Object")
            precondition(timeline?.tracks.first?.position(at: 0)?.x == -1)
            precondition(timeline?.tracks.first?.position(at: 0)?.extent == SIMD3(1, 0.5, 0.25),
                         "BWF duration repair and object naming must preserve ADM size")
            precondition(timeline?.tracks.first?.position(at: 3.0 / 48_000)?.x == 1)
            precondition(timeline?.tracks.first?.position(at: 3.0 / 48_000)?.extent == .zero,
                         "Omitted extent defaults to a point instead of leaking the previous block's size")
            let actual = record.withUnsafeBytes { raw in
                stride(from: 16, to: record.count, by: 4).map { raw.loadUnaligned(fromByteOffset: $0, as: Float.self) }
            }
            precondition(actual == [-1, 0.25, -0.5, 0.25, 0, 0.25, 0.5, 0.25], "PCM normalization and CHNA remapping")
            print("PASS \(container) \(bits)-bit \(floating ? "float" : "integer"): exact PCM, odd/repeated JUNK, metadata after audio, omitted durations and object names")
        }
        let broken = directory.appendingPathComponent("broken.wav")
        try fixture(bits: 24, floating: false, container: "RIFF", invalidBinding: true).write(to: broken)
        do {
            try ADMBWFInput(url: broken)!.load(cancelled: { false }, commit: { _, _ in }, append: { _ in })
            preconditionFailure("Unresolved CHNA must not play the wrong track")
        } catch { print("PASS unresolved track binding rejected: \(error.localizedDescription)") }
        try fixture(bits: 24, floating: false, container: "RIFF").dropLast(10).write(to: broken)
        do { _ = try ADMBWFInput(url: broken); preconditionFailure("Truncated metadata must fail") }
        catch { print("PASS truncated ADM rejected") }
        let sizedXML = """
        <audioFormatExtended><audioChannelFormat audioChannelFormatID="sized" typeDefinition="Objects">
          <audioBlockFormat duration="1"><position coordinate="X">0</position><position coordinate="Y">0</position></audioBlockFormat>
          <audioBlockFormat rtime="1" duration="1"><position coordinate="X">1</position><position coordinate="Y">0</position>
            <width>1</width><depth>1</depth><height>1</height><jumpPosition interpolationLength="0.5">1</jumpPosition>
          </audioBlockFormat>
        </audioChannelFormat></audioFormatExtended>
        """
        let sized = try ADMObjectTimeline.read(data: Data(sizedXML.utf8)).tracks[0]
        precondition(sized.position(at: 1.25)?.extent == SIMD3(repeating: 0.5))
        precondition(sized.position(at: 1.5)?.extent == SIMD3(repeating: 1))
        precondition(sized.position(at: 0.5)?.extent == .zero, "Reverse seeking must restore point size")
        for invalid in ["-1", "nan", "inf", "bad"] {
            do {
                _ = try ADMObjectTimeline.read(data: Data(sizedXML.replacingOccurrences(of: "<width>1</width>", with: "<width>\(invalid)</width>").utf8))
                preconditionFailure("Invalid size must fail")
            } catch { }
        }
        let spherical = sizedXML.replacingOccurrences(of: "coordinate=\"X\"", with: "coordinate=\"azimuth\"")
            .replacingOccurrences(of: "coordinate=\"Y\"", with: "coordinate=\"elevation\"")
            .replacingOccurrences(of: "<width>1</width>", with: "<width>360</width>")
            .replacingOccurrences(of: "<height>1</height>", with: "<height>180</height>")
        let sphericalTrack = try ADMObjectTimeline.read(data: Data(spherical.utf8)).tracks[0]
        precondition(sphericalTrack.position(at: 1.5)?.extent == SIMD3(repeating: 1))
        print("PASS ADM size: Cartesian and spherical extents, interpolation, reverse seeking, block defaults and malformed values")
    }
}
